"""Mock-only monitoring tests: no actual account changes or Telegram requests."""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import pathlib
import tempfile
import unittest
from unittest import mock
import zipfile

ROOT=pathlib.Path(__file__).resolve().parents[1]
T=tempfile.TemporaryDirectory()
# Load the shared helper from the same release archive; isolate its storage per fixture.
import sys
with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as _z:
    (pathlib.Path(T.name)/'autoscript_unlock.py').write_bytes(_z.read('menu/autoscript_unlock.py',pwd=b'HeyHeyMauDecryptYaAwokawok'))
sys.path.insert(0,T.name)
import autoscript_unlock
module_path=pathlib.Path(T.name)/'ssh_monitor.py'
with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as z:
    module_path.write_bytes(z.read('menu/ssh-monitor',pwd=b'HeyHeyMauDecryptYaAwokawok'))
spec=importlib.util.spec_from_loader('ssh_monitor',importlib.machinery.SourceFileLoader('ssh_monitor',str(module_path)))
m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
FAKE_TOKEN='123456789:'+'a'*25
TARGET={'enabled':True,'token':FAKE_TOKEN,'chat_id':'-1001234567890'}

class MonitorTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        root=pathlib.Path(self.temp.name)
        patch=mock.patch.object(autoscript_unlock,"ROOT",root/"unlock"); patch.start(); self.addCleanup(patch.stop)
        for n,p in [('CONFIG',root/'etc'),('RUNTIME',root/'run'),('LOG',root/'log'),('LIMIT',root/'limits'),('SPOOL',root/'spool')]:
            patch=mock.patch.object(m,n,p)
            patch.start(); self.addCleanup(patch.stop)
    def records(self):
        return [json.loads(x) for x in (m.LOG/'events.jsonl').read_text().splitlines()]
    def test_default_off_and_local_audit(self):
        self.assertFalse(m.settings()['enabled'])
        with mock.patch.object(m.subprocess,'Popen') as popen:
            m.emit(m.event('manual-lock','alice',origin='CLI'))
            popen.assert_not_called()
        self.assertEqual(self.records()[0]['event'],'manual-lock')
        self.assertFalse((m.SPOOL/'queue').exists())
    def test_config_mode_and_off_retains(self):
        m.save_settings(TARGET.copy())
        self.assertEqual(m.settings(),TARGET)
        self.assertEqual((m.CONFIG/'settings.json').stat().st_mode&0o777,0o600)
        self.assertEqual(m.CONFIG.stat().st_mode&0o777,0o700)
        c=m.settings(); c['enabled']=False; m.save_settings(c)
        self.assertEqual(m.settings()['chat_id'],TARGET['chat_id'])
        self.assertEqual(m.settings()['token'],FAKE_TOKEN)
        self.assertFalse(m.settings()['enabled'])
    def test_target_and_post_validation(self):
        self.assertTrue(m.valid_target(TARGET))
        self.assertFalse(m.valid_target({**TARGET,'chat_id':'-1001\nurl=evil'}))
        with mock.patch.object(m.subprocess,'run',return_value=mock.Mock(returncode=0,stdout='{"ok":true}')) as run:
            self.assertTrue(m.telegram(TARGET,'Uji 🔒'))
            args=run.call_args.args[0]; kwargs=run.call_args.kwargs
            self.assertNotIn(FAKE_TOKEN,' '.join(args))
            self.assertIn(FAKE_TOKEN,kwargs['input'])
            self.assertIn('chat_id=-1001234567890',kwargs['input'])
        with mock.patch.object(m.subprocess,'run',return_value=mock.Mock(returncode=0,stdout='{"ok":false}')):
            self.assertFalse(m.telegram(TARGET,'Uji'))
    def test_queue_and_worker_group(self):
        m.save_settings(TARGET)
        with mock.patch.object(m.subprocess,'Popen') as popen:
            m.emit(m.event('manual-lock','alice',origin='CLI'))
            m.emit(m.event('manual-unlock','alice',origin='CLI'))
            self.assertEqual(popen.call_count,2)
        self.assertEqual(len(list((m.SPOOL/'queue').glob('*.json'))),2)
        with mock.patch.object(m,'telegram_result',return_value={'status':'sent','reason':'accepted'}) as send,mock.patch.object(m.time,'sleep'):
            self.assertEqual(m.flush(),0)
            self.assertEqual(send.call_count,1)
            self.assertIn('LOCK SSH',send.call_args.args[1])
            self.assertIn('UNLOCK SSH',send.call_args.args[1])
        self.assertEqual([r['status'] for r in self.records() if r['type']=='delivery'],['sent','sent'])
        self.assertFalse(list((m.SPOOL/'queue').glob('*.json')))
    def test_destination_change_drops_old_queue(self):
        m.save_settings(TARGET)
        with mock.patch.object(m.subprocess,'Popen'):
            m.emit(m.event('manual-lock','alice',origin='CLI'))
        m.save_settings({**TARGET,'chat_id':'-1009999999999'})
        with mock.patch.object(m,'telegram_result') as send:
            m.flush(); send.assert_not_called()
        self.assertEqual(self.records()[-1]['status'],'destination-changed-or-disabled')
    def test_permanent_failed_delivery_logs_without_retry(self):
        m.save_settings(TARGET)
        with mock.patch.object(m.subprocess,'Popen'):
            m.emit(m.event('auto-kill','alice',4,2,2,origin='Auto Kill SSH'))
        with mock.patch.object(m,'telegram_result',return_value={'status':'failed','reason':'invalid-token'}) as send,mock.patch.object(m.time,'sleep'):
            m.flush(); m.flush(); self.assertEqual(send.call_count,1)
        self.assertEqual(self.records()[-1]['status'],'failed')
        self.assertNotIn(FAKE_TOKEN,(m.LOG/'events.jsonl').read_text())
    def test_success_only_lock_and_unlock(self):
        with mock.patch.object(m,'vpn_user',return_value=True),mock.patch.object(m,'account_not_expired',return_value=True),mock.patch.object(m,'password_status',side_effect=['P','L','L','L','P']),mock.patch.object(m.subprocess,'run',return_value=mock.Mock(returncode=0)) as call,mock.patch.object(m,'emit') as emit:
            self.assertEqual(m.account_change('lock','alice','CLI'),0)
            self.assertEqual(m.account_change('lock','alice','CLI'),3)
            self.assertEqual(m.account_change('unlock','alice','Bot panel'),0)
            self.assertEqual([x.args[0]['event'] for x in emit.call_args_list],['manual-lock','manual-unlock'])
            self.assertEqual(call.call_count,2)
    def test_failure_no_event(self):
        with mock.patch.object(m,'vpn_user',return_value=True),mock.patch.object(m,'password_status',return_value='P'),mock.patch.object(m.subprocess,'run',return_value=mock.Mock(returncode=1)),mock.patch.object(m,'emit') as emit,contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(m.account_change('lock','alice','CLI'),1)
            emit.assert_not_called()
    def test_admin_excluded(self):
        self.assertFalse(m.vpn_user('root'))
        self.assertFalse(m.vpn_user('../root'))
        with mock.patch.object(m.pwd,'getpwnam',return_value=mock.Mock(pw_uid=1000,pw_shell='/bin/bash')):
            self.assertFalse(m.vpn_user('admin'))
    def test_auto_lock_rechecks_limit(self):
        m.LIMIT.mkdir()
        (m.LIMIT/'alice').write_text('2')
        with mock.patch.object(m,'vpn_user',return_value=True),mock.patch.object(m,'account_not_expired',return_value=True),mock.patch.object(m,'password_status',side_effect=['P','L']),mock.patch.object(m.subprocess,'run',return_value=mock.Mock(returncode=0)),mock.patch.object(m,'emit') as emit:
            self.assertEqual(m.account_change('lock','alice','auto',2,1),3)
            self.assertEqual(m.account_change('lock','alice','auto',4,1),0)
            e=emit.call_args.args[0]
            self.assertEqual((e['event'],e['count'],e['limit']),('auto-lock',4,2))
    def test_archive_integration(self):
        with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as z:
            read=lambda n:z.read('menu/'+n,pwd=b'HeyHeyMauDecryptYaAwokawok').decode()
            self.assertIn('ssh-monitor menu',read('m-bot'))
            self.assertIn('ssh-monitor account lock',read('lock'))
            self.assertIn('ssh-monitor account unlock',read('unlock'))
            self.assertIn('ssh-monitor account lock',read('limitssh-ip'))
            self.assertIn("'/usr/local/sbin/ssh-monitor','autokill'",read('ssh-sessions'))
            self.assertIn('exec /usr/local/sbin/limitssh-ip',read('mullog'))
            self.assertNotIn('/etc/bot/.bot.db',read('ssh-monitor'))
        with zipfile.ZipFile(ROOT/'Bot/bot.zip') as z:
            self.assertIn(b'ssh-monitor account lock',z.read('bot/bot-lock'))
            self.assertIn(b'ssh-monitor account unlock',z.read('bot/bot-unlock'))
        self.assertIn('bot-lock bot-unlock',(ROOT/'update.sh').read_text())

if __name__=='__main__':
    unittest.main()
