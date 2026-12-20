"""Offline timer regressions; use temporary state and mock system commands."""
import contextlib, datetime, io, json, pathlib, tempfile, time, unittest
from unittest import mock
from test_stage1 import x, monitor as m, add, BASE, FUTURE, PAST
import autoscript_unlock as t

class Timers(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(); self.addCleanup(self.temp.cleanup)
        self.root=pathlib.Path(self.temp.name)
        self.patch(t,'ROOT',self.root/'timer')
        for n in ('RUNTIME','LIMIT','LOG','CONFIG'): self.patch(m,n,self.root/('ssh-'+n))
        for n in ('CONF','DB','STATE','RUNTIME','IP_LIMITS','QUOTAS','USAGES'): self.patch(x,n,self.root/('xray-'+n))
        self.patch(m,'vpn_user',mock.Mock(return_value=True))
        self.patch(m,'account_not_expired',mock.Mock(return_value=True))
        self.patch(m,'shadow_identity',mock.Mock(return_value='identity'))
        self.patch(m,'emit',mock.Mock())
        self.patch(x,'verify_config',mock.Mock(return_value=True))
        self.patch(x,'active',mock.Mock(return_value=True))
        self.patch(x,'restart',mock.Mock(return_value=True))
        self.patch(x,'notify',mock.Mock())
        self.patch(m.subprocess,'run',mock.Mock(return_value=mock.Mock(returncode=0)))
        m.LIMIT.mkdir(); (m.LIMIT/'alice').write_text('1')
    def patch(self,mod,key,value):
        p=mock.patch.object(mod,key,value); p.start(); self.addCleanup(p.stop)
    def test_policy_default_off_and_generation(self):
        self.assertIsNone(t.schedule('ssh')); self.assertIsNone(t.schedule('xray'))
        t.set_duration('ssh',5)
        old=t.schedule('ssh',now=1000); self.assertEqual(old['due'],1300)
        t.set_duration('ssh',15)
        self.assertTrue(t.valid('ssh',old))
        self.assertFalse(t.valid('xray',old))
        t.set_duration('ssh',0); t.set_duration('ssh',5)
        self.assertFalse(t.valid('ssh',old))
    def lock_ssh(self,mins=1):
        t.set_duration('ssh',mins)
        with mock.patch.object(m,'password_status',side_effect=['P','L']):
            self.assertEqual(m.account_change('lock','alice','auto',2,1),0)
        rec=t.read(t.ssh_path('alice'))
        self.assertEqual(rec['minutes'],mins)
        self.assertEqual(rec['identity'],'identity')
        self.assertEqual(m.emit.call_args.args[0]['event'],'auto-lock')
        return rec
    def due_ssh(self):
        rec=t.read(t.ssh_path('alice')); rec['due']=int(time.time())-1
        t.write(t.ssh_path('alice'),rec)
    def test_ssh_before_and_after_reboot_persistent_due(self):
        self.lock_ssh()
        with mock.patch.object(m,'password_status',side_effect=AssertionError('not due')):
            self.assertEqual(m.timed_accounts(),0)
        self.due_ssh()
        # Separate scheduler call reads disk, not in-memory timer.
        with mock.patch.object(m,'password_status',side_effect=['L','P']):
            self.assertEqual(m.timed_accounts(),0)
        self.assertFalse(t.ssh_path('alice').exists())
        self.assertEqual(m.emit.call_args.args[0]['event'],'auto-unlock')
        self.assertEqual(m.timed_accounts(),0)
    def test_ssh_manual_lock_cancels(self):
        self.lock_ssh()
        with mock.patch.object(m,'password_status',return_value='L'):
            self.assertEqual(m.account_change('lock','alice','CLI'),3)
        self.assertFalse(t.ssh_path('alice').exists())
    def test_ssh_manual_unlock_cancels(self):
        self.lock_ssh()
        with mock.patch.object(m,'password_status',side_effect=['L','P']):
            self.assertEqual(m.account_change('unlock','alice','Bot panel'),0)
        self.assertFalse(t.ssh_path('alice').exists())
        self.assertEqual(m.emit.call_args.args[0]['event'],'manual-unlock')
    def test_ssh_expired_or_replaced_account_never_unlocked(self):
        for expired,same in [(True,True),(False,False)]:
            self.lock_ssh(); self.due_ssh()
            with mock.patch.object(m,'account_not_expired',return_value=not expired),mock.patch.object(m,'shadow_identity',return_value='identity' if same else 'different'),mock.patch.object(m,'password_status',side_effect=AssertionError('must not unlock')):
                self.assertEqual(m.timed_accounts(),0)
            self.assertFalse(t.ssh_path('alice').exists())
    def test_ssh_disable_then_enable_cancels_old_timer(self):
        self.lock_ssh(); self.due_ssh()
        t.set_duration('ssh',0); t.set_duration('ssh',1)
        with mock.patch.object(m,'password_status',side_effect=AssertionError('must not unlock')):
            self.assertEqual(m.timed_accounts(),0)
        self.assertFalse(t.ssh_path('alice').exists())
    def test_ssh_retry_failure(self):
        self.lock_ssh(); self.due_ssh()
        with mock.patch.object(m,'password_status',return_value='L'),mock.patch.object(m.subprocess,'run',return_value=mock.Mock(returncode=1)):
            self.assertEqual(m.timed_accounts(),1)
        self.assertTrue(t.ssh_path('alice').exists())
        self.assertEqual(m.emit.call_count,1)
    def fixture_x(self,accounts):
        cfg=BASE
        for proto,user,exp in accounts:
            cfg=add(cfg,proto,user,exp)
            path=x.IP_LIMITS/proto/'ip'/user; path.parent.mkdir(parents=True,exist_ok=True); path.write_text('1')
            q=x.QUOTAS/proto/user; q.parent.mkdir(parents=True,exist_ok=True); q.write_text('0')
        x.CONF.write_text(cfg)
    def lock_x(self,p,u):
        self.assertEqual(x.change('lock',p,u,'ip',(2,1)),0)
    def due_x(self):
        s=json.loads(x.STATE.read_text())
        for record in s.values():
            if 'auto_unlock' in record: record['auto_unlock']['due']=int(time.time())-1
        x.STATE.write_text(json.dumps(s))
    def test_xray_batch_unlock_all_protocols_and_grace(self):
        self.fixture_x([(p,'a'+str(i),FUTURE) for i,p in enumerate(x.PROTOS)])
        t.set_duration('xray',5)
        for i,p in enumerate(x.PROTOS): self.lock_x(p,'a'+str(i))
        self.assertEqual(x.notify.call_args.args[0],'xray-ip-lock')
        self.assertEqual(x.timed_accounts(),0)
        self.due_x(); x.restart.reset_mock(); x.notify.reset_mock()
        self.assertEqual(x.timed_accounts(),0)
        self.assertEqual(x.restart.call_count,1)
        self.assertEqual(x.notify.call_count,3)
        self.assertTrue(all(c.args[0]=='xray-auto-unlock' for c in x.notify.call_args_list))
        self.assertEqual(json.loads(x.STATE.read_text()),{})
        for i,p in enumerate(x.PROTOS):
            self.assertEqual(x.change('lock',p,'a'+str(i),'ip',(2,1)),3)
    def test_xray_manual_and_quota_not_unlocked(self):
        self.fixture_x([('vmess','manual',FUTURE),('vless','quota',FUTURE),('trojan','ip',FUTURE)])
        t.set_duration('xray',1)
        self.assertEqual(x.change('lock','vmess','manual','CLI'),0)
        for base,val in ((x.QUOTAS,100),(x.USAGES,120)):
            path=base/'vless'/'quota'; path.parent.mkdir(parents=True,exist_ok=True); path.write_text(str(val))
        self.assertEqual(x.change('lock','vless','quota','quota',(120,100)),0)
        self.lock_x('trojan','ip'); self.due_x()
        self.assertEqual(x.timed_accounts(),0)
        self.assertEqual(set(json.loads(x.STATE.read_text())),{'vmess/manual','vless/quota'})
    def test_xray_manual_override_and_generation(self):
        self.fixture_x([('vmess','a',FUTURE),('vless','b',FUTURE)])
        t.set_duration('xray',1); self.lock_x('vmess','a'); self.lock_x('vless','b')
        self.assertEqual(x.change('lock','vmess','a','CLI'),3)
        t.set_duration('xray',0); t.set_duration('xray',1); self.due_x()
        self.assertEqual(x.timed_accounts(),0)
        self.assertEqual(set(json.loads(x.STATE.read_text())),{'vmess/a','vless/b'})
        self.assertNotIn('auto_unlock',x.STATE.read_text())
    def test_xray_expired_is_not_reopened(self):
        self.fixture_x([('vmess','a',FUTURE)])
        t.set_duration('xray',1); self.lock_x('vmess','a'); self.due_x()
        x.DB.write_text(x.DB.read_text().replace(FUTURE,PAST))
        self.assertEqual(x.timed_accounts(),0)
        self.assertNotIn('auto_unlock',x.STATE.read_text())
        self.assertFalse(any(e['user']=='a' for e in x.parse_config(x.CONF.read_text())[2]))
    def test_xray_restart_failure_keeps_timer(self):
        self.fixture_x([('trojan','a',FUTURE)])
        t.set_duration('xray',1); self.lock_x('trojan','a'); self.due_x()
        old=x.STATE.read_text(); x.notify.reset_mock()
        with mock.patch.object(x,'restart',side_effect=[False,True]):
            with self.assertRaises(x.Failure): x.timed_accounts()
        self.assertEqual(x.STATE.read_text(),old); x.notify.assert_not_called()
        self.assertEqual(x.timed_accounts(),0)
    def test_xray_expired_before_lock(self):
        self.fixture_x([('vmess','a',PAST)])
        t.set_duration('xray',1)
        self.assertEqual(x.change('lock','vmess','a','ip',(2,1)),3)
        self.assertFalse(x.STATE.exists())
    def test_notification_format(self):
        rec={'minutes':5,'due':int(time.time())+300}
        msg=m.message(m.event('auto-lock','alice',2,1,schedule=rec))
        self.assertIn('5 menit',msg); self.assertIn('Jadwal buka',msg)
        e=m.event('xray-auto-unlock','alice',origin='Timer multilogin',schedule=rec); e['protocol']='trojan'
        msg=m.message(e)
        self.assertIn('AUTO UNLOCK XRAY',msg); self.assertIn('TROJAN',msg); self.assertIn('Akun aktif kembali',msg)

if __name__=='__main__': unittest.main()
