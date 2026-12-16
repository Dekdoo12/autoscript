"""Stage 6 offline Telegram queue tests. No real bot or network."""
import contextlib, io, json, pathlib, tempfile, time, unittest, zipfile
from unittest import mock
import test_ssh_monitor as fixture
m=fixture.m
TARGET=fixture.TARGET
ROOT=pathlib.Path(__file__).resolve().parents[1]
class Stage6Tests(unittest.TestCase):
    def setUp(self):
        self.case=fixture.MonitorTests();self.case.setUp(); self.addCleanup(self.case.doCleanups)
        self.root=m.CONFIG.parent
        m.save_settings(TARGET)
    def emit(self,kind='manual-lock',user='alice'):
        e=m.event(kind,user,origin='CLI')
        with mock.patch.object(m.subprocess,'Popen'):m.emit(e)
        return e
    def path(self,e):return m.SPOOL/'queue'/(e['id']+'.json')
    def receipt(self,e):return json.loads((m.SPOOL/'done'/(e['id']+'.json')).read_text())
    def send(self,outcome):
        with mock.patch.object(m,'telegram_result',return_value=outcome) as send,mock.patch.object(m.time,'sleep'):
            self.assertEqual(m.flush(),0)
            return send
    def test_persistent_queue_survives_runtime_removal(self):
        import shutil
        e=self.emit()
        self.assertTrue(self.path(e).exists())
        shutil.rmtree(m.RUNTIME)
        self.assertEqual(self.send({'status':'sent','reason':'accepted'}).call_count,1)
        self.assertEqual(self.receipt(e)['status'],'sent')
        self.assertFalse(self.path(e).exists())
    def test_transient_failure_waits_then_delivers_once(self):
        e=self.emit()
        with mock.patch.object(m,'telegram_result',return_value={'status':'retry','reason':'connection-before-send'}) as send:
            self.assertEqual(m.flush(),0);self.assertEqual(send.call_count,1)
            next_time=json.loads(self.path(e).read_text())['next']
            self.assertEqual(m.flush(),0);self.assertEqual(send.call_count,1)
        with mock.patch.object(m.time,'time',return_value=next_time+1):
            self.assertEqual(self.send({'status':'sent','reason':'accepted'}).call_count,1)
        self.assertEqual(self.receipt(e)['attempts'],2)
        self.assertEqual(self.send({'status':'sent','reason':'accepted'}).call_count,0)
    def test_retry_after_and_fifo(self):
        a=self.emit('manual-lock');b=self.emit('manual-unlock')
        with mock.patch.object(m.time,'time',return_value=time.time()+1):
            self.assertEqual(self.send({'status':'retry','reason':'rate-limit','delay':120}).call_count,1)
        na=json.loads(self.path(a).read_text())['next']
        nb=json.loads(self.path(b).read_text())['next']
        self.assertEqual(na,nb)
        c=self.emit('manual-lock','bob')
        with mock.patch.object(m.time,'time',return_value=na-1):
            self.assertEqual(self.send({'status':'sent','reason':'accepted'}).call_count,0)
        with mock.patch.object(m.time,'time',return_value=na+1):
            send=self.send({'status':'sent','reason':'accepted'})
            self.assertEqual(send.call_count,1)
            text=send.call_args.args[1]
            self.assertLess(text.index(a['id'][:12]),text.index(b['id'][:12]))
            self.assertLess(text.index(b['id'][:12]),text.index(c['id'][:12]))
    def test_nonconfirmed_post_is_not_retried(self):
        e=self.emit()
        self.assertEqual(self.send({'status':'uncertain','reason':'response-unconfirmed'}).call_count,1)
        self.assertEqual(self.receipt(e)['status'],'uncertain')
        self.assertEqual(self.send({'status':'sent','reason':'accepted'}).call_count,0)
    def test_crash_while_inflight_is_not_sent_again(self):
        e=self.emit()
        item=json.loads(self.path(e).read_text());item.update(state='inflight',attempts=1)
        m.durable_json(self.path(e),item)
        self.assertEqual(self.send({'status':'sent','reason':'accepted'}).call_count,0)
        self.assertEqual(self.receipt(e)['reason'],'interrupted-inflight')
    def test_duplicate_id_suppression_pending_and_terminal(self):
        e=self.emit()
        with mock.patch.object(m.subprocess,'Popen') as spawn:
            m.emit(e);spawn.assert_not_called()
        self.assertEqual(len(list((m.SPOOL/'queue').glob('*.json'))),1)
        self.send({'status':'sent','reason':'accepted'})
        with mock.patch.object(m.subprocess,'Popen') as spawn:
            m.emit(e);spawn.assert_not_called()
        self.assertFalse(self.path(e).exists())
    def test_receipt_before_pending_delete_recovery(self):
        e=self.emit()
        original=self.path(e).read_text()
        self.send({'status':'sent','reason':'accepted'})
        self.path(e).write_text(original) # simulate crash before unlink
        self.path(e).chmod(0o600)
        self.assertEqual(self.send({'status':'sent','reason':'accepted'}).call_count,0)
        self.assertFalse(self.path(e).exists())
    def test_disable_enable_cancels_same_destination_generation(self):
        e=self.emit()
        m.save_settings({**TARGET,'enabled':False})
        with mock.patch.object(m.subprocess,'Popen'):m.cancel_pending()
        m.save_settings(TARGET)
        new=self.emit('manual-unlock')
        send=self.send({'status':'sent','reason':'accepted'})
        self.assertEqual(send.call_count,1)
        self.assertNotIn(e['id'][:12],send.call_args.args[1])
        self.assertIn(new['id'][:12],send.call_args.args[1])
        self.assertEqual(self.receipt(e)['status'],'destination-changed-or-disabled')
    def test_settings_missing_pauses_without_dropping_queue(self):
        e=self.emit()
        (m.CONFIG/'settings.json').unlink()
        with mock.patch.object(m,'telegram_result') as send:
            self.assertEqual(m.flush(),1);send.assert_not_called()
        self.assertTrue(self.path(e).exists())
        m.save_settings(TARGET)
        self.assertEqual(self.send({'status':'sent','reason':'accepted'}).call_count,1)
    def test_settings_change_before_post_cancels(self):
        e=self.emit()
        with mock.patch.object(m,'delivery_settings',side_effect=[TARGET,{**TARGET,'chat_id':'-1005555555555'},TARGET]),mock.patch.object(m,'telegram_result') as send,mock.patch.object(m.time,'sleep'):
            self.assertEqual(m.flush(),0);send.assert_not_called()
        self.assertEqual(self.receipt(e)['status'],'destination-changed-or-disabled')
    def test_retry_exhaustion(self):
        e=self.emit()
        item=json.loads(self.path(e).read_text());item['attempts']=m.MAX_ATTEMPTS-1
        m.durable_json(self.path(e),item)
        self.send({'status':'retry','reason':'rate-limit','delay':60})
        self.assertEqual(self.receipt(e)['reason'],'retry-exhausted')
        self.assertFalse(self.path(e).exists())
    def test_expired_event_never_sent(self):
        e=self.emit()
        item=json.loads(self.path(e).read_text());item['created']=time.time()-m.MAX_AGE-1
        m.durable_json(self.path(e),item)
        self.assertEqual(self.send({'status':'sent','reason':'accepted'}).call_count,0)
        self.assertEqual(self.receipt(e)['reason'],'expired')
    def test_legacy_queue_migrated(self):
        e=m.event('manual-lock','alice',origin='CLI')
        m.private_dir(m.RUNTIME);q=m.RUNTIME/'queue';m.private_dir(q)
        m.durable_json(q/'legacy.json',{'target':m.fingerprint(TARGET),'event':e})
        self.assertEqual(self.send({'status':'sent','reason':'accepted'}).call_count,1)
        self.assertEqual(self.receipt(e)['status'],'sent')
        self.assertFalse((q/'legacy.json').exists())
    def test_worker_lock_prevents_duplicate_concurrent_send(self):
        e=self.emit()
        with m.exclusive(m.RUNTIME/'worker.lock'),mock.patch.object(m,'telegram_result') as send:
            self.assertEqual(m.flush(),0);send.assert_not_called()
        self.assertTrue(self.path(e).exists())
    def test_history_and_queue_status_hide_token(self):
        e=self.emit()
        self.send({'status':'failed','reason':'bot-forbidden'})
        buf=io.StringIO()
        with contextlib.redirect_stdout(buf):m.history();m.queue_status()
        output=buf.getvalue()
        self.assertIn('GAGAL',output);self.assertIn('Bot tidak memiliki izin',output)
        self.assertIn(e['id'][:12],output)
        self.assertNotIn(TARGET['token'],output)
        self.assertNotIn(TARGET['chat_id'],output)
    def test_quota_at_exact_limit_emits_notification(self):
        with mock.patch.object(m.sys,'argv',['ssh-monitor','xray-event','xray-quota-lock','vmess','alice','quota','1024','1024']),mock.patch.object(m.os,'geteuid',return_value=0),mock.patch.object(m,'emit') as emit:
            self.assertEqual(m.main(),0)
            text=m.message(emit.call_args.args[0])
            self.assertIn('Kuota habis',text);self.assertIn('1024 B',text)
    def test_api_classification(self):
        for rc,output,status,reason in (
          (0,'{"ok":true}\n200\t20','sent','accepted'),
          (0,'{"ok":false,"error_code":429,"parameters":{"retry_after":47}}\n429\t20','retry','rate-limit'),
          (0,'{"ok":false,"error_code":503}\n503\t20','retry','telegram-temporary'),
          (0,'{"ok":false,"error_code":403}\n403\t20','failed','bot-forbidden'),
          (6,'\n000\t0','retry','connection-before-send'),
          (28,'\n000\t0','retry','connection-before-send'),
          (28,'\n000\t20','uncertain','response-unconfirmed'),
          (0,'bad gateway\n502\t20','uncertain','response-unconfirmed')):
            with self.subTest(rc=rc,status=status,reason=reason),mock.patch.object(m.subprocess,'run',return_value=mock.Mock(returncode=rc,stdout=output)) as call:
                result=m.telegram_result(TARGET,'Test')
                self.assertEqual((result['status'],result['reason']),(status,reason))
                self.assertNotIn(TARGET['token'],' '.join(call.call_args.args[0]))
                if reason=='rate-limit':self.assertEqual(result['delay'],47)
    def test_queue_limit_does_not_overwrite_valid_event(self):
        a=self.emit()
        with mock.patch.object(m,'QUEUE_MAX',1):
            e=m.event('manual-unlock','alice',origin='CLI')
            with mock.patch.object(m.subprocess,'Popen') as spawn:
                self.assertFalse(m.emit(e));spawn.assert_not_called()
        self.assertTrue(self.path(a).exists())
        self.assertFalse(self.path(e).exists())
        self.assertEqual(self.case.records()[-1]['status'],'queue-full')
    def test_corrupt_queue_does_not_prevent_valid_event(self):
        e=self.emit()
        bad=m.SPOOL/'queue'/('a'*32+'.json');bad.write_text('broken');bad.chmod(0o600)
        self.assertEqual(self.send({'status':'sent','reason':'accepted'}).call_count,1)
        self.assertEqual(self.receipt(e)['status'],'sent')
        self.assertFalse(bad.exists())
    def test_queue_contains_no_token_or_chat_id(self):
        e=self.emit()
        raw=self.path(e).read_text()
        self.assertNotIn(TARGET['token'],raw)
        self.assertNotIn(TARGET['chat_id'],raw)
        self.assertEqual(self.path(e).stat().st_mode&0o777,0o600)
        self.assertEqual(m.SPOOL.stat().st_mode&0o777,0o700)
    def test_upgrade_prepare_moves_legacy_before_reboot(self):
        import shutil
        e=m.event('manual-lock','alice',origin='CLI')
        m.private_dir(m.RUNTIME);legacy=m.RUNTIME/'queue';m.private_dir(legacy)
        m.durable_json(legacy/'legacy.json',{'target':m.fingerprint(TARGET),'event':e})
        with mock.patch.object(m.subprocess,'Popen'):
            self.assertEqual(m.prepare(),0)
        self.assertTrue(self.path(e).exists())
        shutil.rmtree(m.RUNTIME)
        self.assertEqual(self.send({'status':'sent','reason':'accepted'}).call_count,1)
        self.assertEqual(self.receipt(e)['status'],'sent')
    def test_cron_retry_independent_from_auto_unlock(self):
        with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as z:
            source=z.read('menu/auto-unlock',pwd=b'HeyHeyMauDecryptYaAwokawok').decode()
        self.assertIn("root /usr/local/sbin/ssh-monitor flush\\n",source)
        self.assertIn('auto-unlock tick',source)
if __name__=='__main__':unittest.main()
