"""Stage 3 regression cases; no real useradd/passwd, service restart, or network."""
import contextlib, datetime as dt, io, json, pathlib, subprocess, tempfile, time, unittest
from unittest import mock
from test_stage1 import x,s,add,BASE,FUTURE,PAST,CRED
import test_stage2 as timer_fixture
m=timer_fixture.m; t=timer_fixture.t
from test_ssh_compat import s as sessions

class Stage3(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup); self.root=pathlib.Path(self.tmp.name)
        for n in ('CONF','DB','STATE','RUNTIME','QUOTAS','USAGES','IP_LIMITS','WEB','HISTORY'):
            self.patch(x,n,self.root/('x-'+n))
        for n in ('DB','SHADOW','LIMIT','USAGE','QUOTA','WEB','HISTORY','RUNTIME'):
            self.patch(s,n,self.root/('s-'+n))
        self.patch(t,'ROOT',self.root/'timer')
        self.patch(x,'verify_config',mock.Mock(return_value=True)); self.patch(x,'active',mock.Mock(return_value=True))
        self.patch(x,'restart',mock.Mock(return_value=True));self.patch(x,'notify',mock.Mock())
        x.WEB.mkdir(); s.WEB.mkdir();s.QUOTA.mkdir()
        x.CONF.write_text(BASE)
    def patch(self,obj,key,value):
        p=mock.patch.object(obj,key,value);p.start();self.addCleanup(p.stop)
    def create(self,p,u):
        return x.create_account(p,u,'30','2','3','5adf1d55-1532-440e-b57b-9cf3d89cbe06')
    def test_ssh_duplicate_or_admin_never_calls_useradd(self):
        with mock.patch.object(s,'exists',return_value=True),mock.patch.object(s,'run') as run,mock.patch.object(s.subprocess,'run') as passwd:
            for user in ('root','alice'):
                with self.assertRaises(s.Failure):s.create(user,'30','2','pw')
            run.assert_not_called();passwd.assert_not_called()
    def test_ssh_useradd_failure_never_sets_password(self):
        with mock.patch.object(s,'exists',return_value=False),mock.patch.object(s,'run',return_value=1) as run,mock.patch.object(s.subprocess,'run') as pwd:
            with self.assertRaises(s.Failure):s.create('alice','30','2','pw')
            self.assertEqual(run.call_count,1);pwd.assert_not_called()
        self.assertFalse(s.DB.exists())
    def test_ssh_create_success(self):
        user=mock.Mock(pw_uid=1001,pw_shell='/bin/false')
        days=(dt.date.today()+dt.timedelta(days=30)-dt.date(1970,1,1)).days
        with mock.patch.object(s,'exists',return_value=False),mock.patch.object(s,'run',return_value=0),mock.patch.object(s.pwd,'getpwnam',return_value=user),mock.patch.object(s.pwd,'getpwall',return_value=[user]),mock.patch.object(s,'expiry',return_value=days),mock.patch.object(s.subprocess,'run',return_value=mock.Mock(returncode=0)) as call:
            self.assertEqual(s.create('alice','30','2','pw'),0)
            self.assertEqual(call.call_args.args[0],['chpasswd'])
            self.assertEqual(call.call_args.kwargs['input'],'alice:pw\n')
        self.assertEqual((s.LIMIT/'alice').read_text().strip(),'2');self.assertIn('#ssh# alice pw 0 2',s.DB.read_text())
    def test_ssh_create_rollback_on_password_failure(self):
        user=mock.Mock(pw_uid=1001,pw_shell='/bin/false')
        with mock.patch.object(s,'exists',return_value=False),mock.patch.object(s,'run',return_value=0) as run,mock.patch.object(s.pwd,'getpwnam',return_value=user),mock.patch.object(s.pwd,'getpwall',return_value=[user]),mock.patch.object(s.subprocess,'run',return_value=mock.Mock(returncode=1)):
            with self.assertRaises(s.Failure):s.create('alice','30','2','pw')
            self.assertEqual(run.call_args.args[0],['userdel','--','alice'])
        self.assertFalse(s.DB.exists())
    def test_create_xray_all_protocols_and_duplicate(self):
        for i,p in enumerate(x.PROTOS):
            self.assertEqual(self.create(p,'u'+str(i)),0)
        entries=x.parse_config(x.CONF.read_text())[2]
        self.assertEqual(len(entries),6)
        original=x.CONF.read_text();x.restart.reset_mock()
        for proto in x.PROTOS:
            with self.assertRaises(x.Failure):self.create(proto,'u0')
        self.assertEqual(x.CONF.read_text(),original); x.restart.assert_not_called()
    def test_duplicate_locked_xray(self):
        self.create('vmess','alice')
        self.assertEqual(x.change('lock','vmess','alice','CLI'),0)
        with self.assertRaises(x.Failure):self.create('trojan','alice')
    def test_create_rollback_on_restart_failure(self):
        with mock.patch.object(x,'restart',side_effect=[False,True]):
            with self.assertRaises(x.Failure):self.create('vmess','alice')
        self.assertEqual(x.CONF.read_text(),BASE)
        self.assertFalse(x.account_db('vmess').exists())
        self.assertFalse((x.QUOTAS/'vmess'/'alice').exists())
    def test_renew_exact_name_and_no_restart(self):
        self.create('vmess','alice'); self.create('vmess','alice2')
        x.restart.reset_mock()
        before={e['user']:e['exp'] for e in x.parse_config(x.CONF.read_text())[2]}
        self.assertEqual(x.renew_account('vmess','alice','7','0','0'),0)
        after={e['user']:e['exp'] for e in x.parse_config(x.CONF.read_text())[2]}
        self.assertEqual(after['alice2'],before['alice2'])
        self.assertGreater(after['alice'],before['alice']); x.restart.assert_not_called()
        self.assertEqual(x.intval(x.QUOTAS/'vmess'/'alice'),0)
        with self.assertRaises(x.Failure):x.renew_account('vmess','absent','1','1','1')
    def test_renew_locked_stays_locked_then_unlock(self):
        self.create('vless','alice')
        self.assertEqual(x.change('lock','vless','alice','CLI'),0)
        x.restart.reset_mock()
        self.assertEqual(x.renew_account('vless','alice','7','3','1'),0)
        self.assertFalse(x.parse_config(x.CONF.read_text())[2]);x.restart.assert_not_called()
        self.assertEqual(x.change('unlock','vless','alice','CLI'),0)
        self.assertEqual(len(x.parse_config(x.CONF.read_text())[2]),2)
    def test_report_same_as_enforcement_and_zero(self):
        for user in ('alice','alice2','free'):self.create('vmess',user)
        x.renew_account('vmess','free','1','0','0')
        with mock.patch.object(x,'log_data',return_value='fixture'),mock.patch.object(x,'observed',return_value={'alice':4,'alice2':5,'free':5}):
            _,rows=x.activity_rows('vmess')
            self.assertEqual({r[0]:r[3] for r in rows},{'alice':'OVER','alice2':'OVER','free':'UNLIMITED'})
            x.restart.reset_mock()
            with mock.patch.object(x,'proxy_ready',return_value=True), mock.patch.object(x.time,'time',return_value=1000):
                self.assertEqual(x.ip_check('vmess'),0)
                x.restart.assert_not_called()
            with mock.patch.object(x,'proxy_ready',return_value=True), mock.patch.object(x.time,'time',return_value=1015):
                self.assertEqual(x.ip_check('vmess'),0)
            self.assertEqual(x.restart.call_count,1)
        self.assertEqual({e['user'] for e in x.parse_config(x.CONF.read_text())[2]},{'free'})
    def test_stats_atomic_reset_response_parsing(self):
        name='user>>>alice>>>traffic>>>downlink'
        with mock.patch.object(x.subprocess,'run',return_value=mock.Mock(returncode=0,stdout=json.dumps({'stat':{'name':name,'value':'123'}}))) as run:
            self.assertEqual(x.stats_delta('alice'),123);self.assertEqual(run.call_count,1);self.assertNotIn('-reset',run.call_args.args[0])
        with mock.patch.object(x.subprocess,'run',return_value=mock.Mock(returncode=1,stdout='bad')):
            self.assertIsNone(x.stats_delta('alice'))
    def test_quota_batch_and_failure_retains_usage(self):
        for user in ('alice','bob','free'):self.create('trojan',user)
        x.renew_account('trojan','free','1','0','0')
        with mock.patch.object(x,'stats_batch',return_value=None), mock.patch.object(x,'stats_delta',side_effect=[3*1073741824,3*1073741824,None]), mock.patch.object(x,'service_epoch',return_value='e'*32), mock.patch.object(x,'checkpoint_before_restart'):
            x.restart.reset_mock();self.assertEqual(x.quota_check('trojan'),1)
            self.assertEqual(x.restart.call_count,1)
        self.assertEqual({e['user'] for e in x.parse_config(x.CONF.read_text())[2]},{'free'})

class TimerFix(unittest.TestCase):
    def test_failed_manual_unlock_preserves_timer(self):
        case=timer_fixture.Timers();case.setUp()
        try:
            case.lock_ssh()
            with mock.patch.object(m,'password_status',return_value='L'),mock.patch.object(m.subprocess,'run',return_value=mock.Mock(returncode=1)):
                self.assertEqual(m.account_change('unlock','alice','CLI'),1)
            self.assertTrue(t.ssh_path('alice').exists())
        finally:case.doCleanups()
    def test_failed_disconnect_returns_failure(self):
        row=('openssh',100,'alice','1.1.1.1',time.time())
        info=('openssh',row[-1]-1,'sshd: alice [priv]')
        with mock.patch.object(sessions,'scan',return_value=([row],True,True)),mock.patch.object(sessions,'managed',return_value=True),mock.patch.object(sessions,'boot_time',return_value=1),mock.patch.object(sessions.sys,'argv',['ssh-sessions','disconnect-user','alice']),mock.patch.object(sessions,'process',return_value=info),mock.patch.object(sessions.os,'pidfd_open',side_effect=OSError('fixture'),create=True),mock.patch.object(sessions.signal,'pidfd_send_signal',create=True),mock.patch.object(sessions.os,'kill',side_effect=OSError('fixture')),contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(sessions.main(),2)

if __name__=='__main__':unittest.main()
