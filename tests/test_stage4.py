"""Stage 4 tests using only local temporary fixtures; no real services or users."""
import datetime as dt, hashlib, json, pathlib, subprocess, time, unittest, os
from unittest import mock
import test_stage3
from test_stage3 import x,s
from test_stage1 import BASE
ROOT=pathlib.Path(__file__).resolve().parents[1]
class Stage4Tests(unittest.TestCase):
    def setUp(self):
        self.case=test_stage3.Stage3(); self.case.setUp(); self.addCleanup(self.case.doCleanups)
        self.case.patch(x,'checkpoint_before_restart',mock.Mock())
    def test_quota_lock_keeps_allocation_and_requires_renew(self):
        self.case.create('vmess','alice')
        q,u=x.QUOTAS/'vmess'/'alice',x.USAGES/'vmess'/'alice'
        u.write_text(str(2*1073741824))
        self.assertEqual(x.change('lock','vmess','alice','quota',(2*1073741824,2*1073741824)),0)
        self.assertEqual(int(q.read_text()),2*1073741824)
        self.assertEqual(int(u.read_text()),2*1073741824)
        with self.assertRaises(x.Failure): x.change('unlock','vmess','alice','CLI')
        x.renew_account('vmess','alice','5','3','2')
        self.assertEqual(int(u.read_text()),0)
        self.assertEqual(int(q.read_text()),3*1073741824)
        self.assertEqual(x.change('unlock','vmess','alice','CLI'),0)
    def test_legacy_blank_quota_requires_explicit_renew(self):
        self.case.create('vless','alice')
        x.change('lock','vless','alice','CLI')
        (x.QUOTAS/'vless'/'alice').write_text('')
        (x.USAGES/'vless'/'alice').unlink()
        with self.assertRaises(x.Failure): x.change('unlock','vless','alice','CLI')
        x.renew_account('vless','alice','1','0','2')
        self.assertEqual(x.change('unlock','vless','alice','CLI'),0)
    def test_cumulative_counter_epoch_change(self):
        self.case.create('vmess','alice')
        for e,v in [('a',15),('a',15),('a',25),('b',5),('b',12)]: x.account_sample('vmess','alice',e,v)
        self.assertEqual(int((x.USAGES/'vmess'/'alice').read_text()),37)
    def test_checkpoint_recovers_after_usage_write_failure(self):
        self.case.create('vmess','alice')
        u=x.USAGES/'vmess'/'alice'; real=x.write_atomic
        def fail_usage(path,text,*args):
            if path==u: raise OSError('fixture')
            return real(path,text,*args)
        with mock.patch.object(x,'write_atomic',side_effect=fail_usage):
            with self.assertRaises(OSError): x.account_sample('vmess','alice','a',5)
        x.account_sample('vmess','alice','a',12)
        self.assertEqual(int(u.read_text()),12)
    def test_checkpoint_recovers_after_final_write_failure(self):
        self.case.create('vmess','alice')
        u=x.USAGES/'vmess'/'alice'; c=x.counter_path('vmess','alice'); real=x.write_atomic
        def fail_final(path,text,*args):
            if path==c and 'pending' not in text: raise OSError('fixture')
            return real(path,text,*args)
        with mock.patch.object(x,'write_atomic',side_effect=fail_final):
            with self.assertRaises(OSError):x.account_sample('vmess','alice','a',5)
        self.assertEqual(int(u.read_text()),5)
        x.account_sample('vmess','alice','a',12)
        self.assertEqual(int(u.read_text()),12)
    def test_stats_failure_reports_nonzero_without_usage_loss(self):
        self.case.create('vmess','alice')
        u=x.USAGES/'vmess'/'alice';u.write_text('42')
        with mock.patch.object(x,'stats_batch',return_value=None), mock.patch.object(x,'service_epoch',return_value='a'), mock.patch.object(x,'stats_delta',return_value=None):
            self.assertEqual(x.quota_check('vmess'),1)
        self.assertEqual(u.read_text(),'42')
    def test_web_expiry_updates_all_protocols(self):
        for i,proto in enumerate(x.PROTOS):
            username='user'+str(i)
            self.case.create(proto,username)
            web=x.WEB/(proto+'-'+username+'.txt')
            web.write_text('LINK: example\n'+('Berakhir Pada' if i==0 else 'Expired')+' : old\n')
            x.renew_account(proto,username,'10','1','2')
            exp=next(e['exp'] for e in x.parse_config(x.CONF.read_text())[2] if e['user']==username)
            self.assertIn(dt.date.fromisoformat(exp).strftime('%d %b, %Y'),web.read_text())
            self.assertIn('LINK: example',web.read_text())
    def test_trial_schedule_durable_and_delete_after_due(self):
        user='Trial-VM123'
        cred='5adf1d55-1532-440e-b57b-9cf3d89cbe06'
        x.create_account('vmess',user,'2','0','1',cred,'1')
        job=x.trial_path('vmess',user)
        self.assertTrue(job.exists())
        self.assertEqual(x.expire_due_trials(),0)
        self.assertTrue(job.exists())
        info=json.loads(job.read_text());info['due']=0;job.write_text(json.dumps(info))
        self.assertEqual(x.expire_due_trials(),0)
        self.assertFalse(job.exists())
        self.assertFalse(x.parse_config(x.CONF.read_text())[2])
    def test_renew_removes_trial_schedule(self):
        user='Trial-VL123'
        x.create_account('vless',user,'2','0','1','5adf1d55-1532-440e-b57b-9cf3d89cbe06','1')
        x.renew_account('vless',user,'10','1','1')
        self.assertFalse(x.trial_path('vless',user).exists())
        self.assertEqual(x.expire_due_trials(),0)
        self.assertTrue(x.parse_config(x.CONF.read_text())[2])
    def test_trial_schedule_rolls_back_if_create_fails(self):
        with mock.patch.object(x,'restart',side_effect=[False,True]):
            with self.assertRaises(x.Failure):x.create_account('trojan','Trial-TR123','2','0','1','5adf1d55-1532-440e-b57b-9cf3d89cbe06','1')
        self.assertFalse(x.trial_path('trojan','Trial-TR123').exists())
        self.assertEqual(x.CONF.read_text(),BASE)
    def test_ssh_trial_saved_before_password_enabled(self):
        user=mock.Mock(pw_uid=1001,pw_shell='/bin/false')
        days=(dt.date.today()+dt.timedelta(days=2)-dt.date(1970,1,1)).days
        def password(*a,**kw):
            self.assertTrue(s.trial_path('Trial-X123').exists())
            return mock.Mock(returncode=0)
        with mock.patch.object(s,'exists',return_value=False),mock.patch.object(s,'run',return_value=0),mock.patch.object(s.pwd,'getpwnam',return_value=user),mock.patch.object(s.pwd,'getpwall',return_value=[user]),mock.patch.object(s,'expiry',return_value=days),mock.patch.object(s.subprocess,'run',side_effect=password):
            self.assertEqual(s.create('Trial-X123','2','99','pw','1'),0)
    def test_protection_precedes_installer_mutation(self):
        source=(ROOT/'v5.sh').read_text()
        self.assertLess(source.index('Instalasi lama terdeteksi'),source.index('echo 1 > /proc/sys'))
        self.assertNotIn('rm -rf /etc/vmess/.vmess.db',source)
    def test_update_stage_and_rollback(self):
        source=(ROOT/'update.sh').read_text()
        self.assertLess(source.index('step "Unduh dan validasi daemon kuota"'),source.index('step "Pasang menu ke'))
        self.assertIn('trap cleanup EXIT',source)
        self.assertIn('if ! rollback;',source)
        self.assertIn('exit 0',source)
        subprocess.run(['bash','-n',str(ROOT/'update.sh')],check=True)
    def test_update_rollback_restores_existing_and_removes_new_file(self):
        source=(ROOT/'update.sh').read_text()
        remember=source[source.index('remember() {'):source.index('snapshot() {')]
        rollback=source[source.index('rollback() {'):source.index('cleanup() {')]
        shell='''declare -a targets units
declare -A present was_active was_enabled
WORK="$1"; mkdir -p "$WORK/previous"
systemctl() { return 0; }
'''+remember+rollback+'''
old="$WORK/old"; new="$WORK/new"
printf original > "$old"
remember "$old" && remember "$new" || exit 1
printf modified > "$old"; printf created > "$new"
rollback || exit 1
[[ $(cat "$old") == original && ! -e "$new" ]]
'''
        subprocess.run(['bash','-c',shell,'test',str(self.case.root/'updater')],check=True)

if __name__=='__main__':unittest.main()
