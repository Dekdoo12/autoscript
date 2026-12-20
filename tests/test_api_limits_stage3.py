import datetime as dt, json, unittest, time
from unittest import mock
import test_stage3
from test_stage3 import x,s
class ApiLimits(unittest.TestCase):
    def setUp(self):
        self.case=test_stage3.Stage3(); self.case.setUp(); self.addCleanup(self.case.doCleanups)
        self.case.patch(x,'checkpoint_before_restart',mock.Mock())
    def test_new_ssh_trial_recognized_after_create(self):
        user='Trial-X123'; p=mock.Mock(pw_uid=1001,pw_shell='/bin/false')
        expiry=(dt.date.today()+dt.timedelta(days=2)-dt.date(1970,1,1)).days
        with mock.patch.object(s,'exists',return_value=False),mock.patch.object(s,'run',return_value=0),mock.patch.object(s.pwd,'getpwnam',return_value=p),mock.patch.object(s.pwd,'getpwall',return_value=[p]),mock.patch.object(s,'expiry',return_value=expiry),mock.patch.object(s.subprocess,'run',return_value=mock.Mock(returncode=0)):
            s.create(user,'2','1','pw','30')
            self.assertEqual((s.LIMIT/user).read_text(),'1\n')
            self.assertTrue(s.trial_marker(user))
            self.assertGreater(json.loads(s.trial_path(user).read_text())['due'],time.time())
            with mock.patch.object(s,'expiry',return_value=expiry+1):
                self.assertFalse(s.trial_marker(user))
    def test_paid_trial_like_name_is_not_trial(self):
        user='Trial-X123'; (s.LIMIT/user).parent.mkdir(parents=True,exist_ok=True);(s.LIMIT/user).write_text('1')
        self.assertFalse(s.trial_marker(user))
    def test_explicit_zero_vs_missing_quota(self):
        self.case.create('vmess','alice'); q=x.QUOTAS/'vmess'/'alice'
        q.write_text('0');x.check_quota_unlock('vmess','alice',{})
        q.unlink()
        with self.assertRaises(x.Failure):x.check_quota_unlock('vmess','alice',{})
    def test_legacy_marker_still_recognized(self):
        user='Trial-X123'; (s.LIMIT/user).parent.mkdir(parents=True,exist_ok=True);(s.LIMIT/user).write_text('99')
        self.assertTrue(s.trial_marker(user))
    def test_trial_due_rechecks_identity_and_deletes_only_matching_record(self):
        user='Trial-X123'; p=mock.Mock(pw_uid=1001,pw_shell='/bin/false')
        exp=(dt.date.today()+dt.timedelta(days=2)-dt.date(1970,1,1)).days
        with mock.patch.object(s,'exists',return_value=False),mock.patch.object(s,'run',return_value=0),mock.patch.object(s.pwd,'getpwnam',return_value=p),mock.patch.object(s.pwd,'getpwall',return_value=[p]),mock.patch.object(s,'expiry',return_value=exp),mock.patch.object(s.subprocess,'run',return_value=mock.Mock(returncode=0)):
            s.create(user,'2','1','pw','30')
        job=s.trial_path(user); record=json.loads(job.read_text());record['due']=0;job.write_text(json.dumps(record))
        with mock.patch.object(s,'exists',side_effect=[True,False]),mock.patch.object(s,'run',return_value=0) as run,mock.patch.object(s.pwd,'getpwnam',return_value=p),mock.patch.object(s,'identity',return_value=p),mock.patch.object(s,'expiry',return_value=exp),mock.patch.object(s.timers,'remove_ssh'):
            self.assertEqual(s.expire_due_trials(),0);run.assert_called_once_with(['userdel','--',user]);self.assertFalse(job.exists())
            self.assertNotIn(user,s.DB.read_text())
if __name__=='__main__':unittest.main()
