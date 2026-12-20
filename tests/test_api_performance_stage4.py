import datetime as dt, fcntl, json, pathlib, time, unittest
from unittest import mock
from test_stage1 import x, add, BASE
import test_stage3
from test_ssh_compat import s as sessions

class Performance(unittest.TestCase):
    def setUp(self):
        self.case=test_stage3.Stage3();self.case.setUp();self.addCleanup(self.case.doCleanups)
        self.case.patch(x,'checkpoint_before_restart',mock.Mock())
    def test_batch_counter_parse_exact_no_reset(self):
        rows=[{'name':'user>>>alice>>>traffic>>>downlink','value':'9223372036854775807'},
              {'name':'user>>>bob>>>traffic>>>downlink'},
              {'name':'user>>>alice>>>traffic>>>uplink','value':8},
              {'name':'inbound>>>test>>>traffic>>>downlink','value':100}]
        with mock.patch.object(x.subprocess,'run',return_value=mock.Mock(returncode=0,stdout=json.dumps({'stat':rows}))) as run:
            self.assertEqual(x.stats_batch(),{'alice':9223372036854775807,'bob':0})
            self.assertEqual(run.call_count,1);self.assertNotIn('-reset',run.call_args.args[0])
        rows.append(rows[0])
        with mock.patch.object(x.subprocess,'run',return_value=mock.Mock(returncode=0,stdout=json.dumps({'stat':rows}))):
            self.assertIsNone(x.stats_batch())
    def test_294_account_fixture_one_batch_no_per_user_process(self):
        cfg=BASE;values={}
        for i in range(294):
            u='account'+str(i);p=list(x.PROTOS)[i%3];cfg=add(cfg,p,u);values[u]=1
        x.CONF.write_text(cfg)
        with mock.patch.object(x,'stats_batch',return_value=values) as batch, mock.patch.object(x,'stats_delta') as single, mock.patch.object(x,'service_epoch',return_value='epoch'),mock.patch.object(x,'apply_quota_sample',return_value=True) as sample:
            self.assertEqual(x.quota_collect_many(set(x.PROTOS)),0)
            batch.assert_called_once();single.assert_not_called();self.assertEqual(sample.call_count,294)
    def test_quota_over_three_protocols_one_restart(self):
        for p,u in zip(x.PROTOS,['alice','bob','carl']):self.case.create(p,u)
        with mock.patch.object(x,'stats_batch',return_value={u:3*1073741824 for u in ['alice','bob','carl']}),mock.patch.object(x,'service_epoch',return_value='epoch'):
            x.restart.reset_mock()
            self.assertEqual(x.quota_check_many(tuple(x.PROTOS)),0)
            self.assertEqual(x.restart.call_count,1)
            self.assertEqual(len(json.loads(x.STATE.read_text())),3)
            self.assertTrue(all(r['lock_reason']=='quota' and 'auto_unlock' not in r for r in json.loads(x.STATE.read_text()).values()))
    def test_missing_stat_preserves_usage_and_checkpoint(self):
        self.case.create('vmess','alice')
        x.account_sample('vmess','alice','epoch',17)
        path=x.counter_path('vmess','alice');old=path.read_text()
        with mock.patch.object(x,'stats_batch',return_value={}),mock.patch.object(x,'service_epoch',return_value='epoch'):
            self.assertEqual(x.quota_collect_many(('vmess',)),1)
        self.assertEqual(path.read_text(),old)
        self.assertEqual(x.intval(x.USAGES/'vmess'/'alice'),17)
    def test_epoch_change_rejects_bulk(self):
        self.case.create('vmess','alice')
        with mock.patch.object(x,'stats_batch',return_value={'alice':100}),mock.patch.object(x,'service_epoch',side_effect=['old','new']),mock.patch.object(x,'account_sample') as sample:
            self.assertEqual(x.quota_check_many(('vmess',)),1);sample.assert_not_called()
    def test_enabled_cycle_no_overlap_and_respects_service_switch(self):
        with mock.patch.object(x,'enabled_quota_protocols',return_value=('vmess','trojan')),mock.patch.object(x,'quota_check_many',return_value=0) as check:
            self.assertEqual(x.quota_check_enabled(),0);self.assertEqual(x.quota_check_enabled(),0)
            check.assert_called_once_with(('vmess','trojan'),recheck=True)
        with open(x.RUNTIME/'quota-cycle.lock','r+') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            with mock.patch.object(x,'quota_check_many') as check:
                self.assertEqual(x.quota_check_enabled(),0);check.assert_not_called()
    def test_service_off_after_collection_never_locks(self):
        self.case.create('vmess','alice')
        (x.USAGES/'vmess'/'alice').write_text(str(3*1073741824))
        with mock.patch.object(x,'quota_collect_many',return_value=0),mock.patch.object(x,'enabled_quota_protocols',return_value=('vless',)):
            x.restart.reset_mock()
            self.assertEqual(x.quota_check_many(('vmess',),recheck=True),0)
            x.restart.assert_not_called()
    def test_due_trials_cross_protocol_single_restart(self):
        for p,u in [('vmess','Trial-VM123'),('vless','Trial-VL123'),('trojan','Trial-TR123')]:
            x.create_account(p,u,'2','1','1','5adf1d55-1532-440e-b57b-9cf3d89cbe06','1')
            j=x.trial_path(p,u);r=json.loads(j.read_text());r['due']=0;j.write_text(json.dumps(r))
        self.case.create('vmess','customer')
        x.restart.reset_mock();self.assertEqual(x.expire_due_trials(),0)
        self.assertEqual(x.restart.call_count,1)
        self.assertEqual({e['user'] for e in x.parse_config(x.CONF.read_text())[2]},{'customer'})
    def test_due_trial_identity_changed_not_removed(self):
        p,u='vmess','Trial-VM123'
        x.create_account(p,u,'2','1','1','5adf1d55-1532-440e-b57b-9cf3d89cbe06','1')
        j=x.trial_path(p,u);r=json.loads(j.read_text());r['due']=0;r['hash']='0'*64;j.write_text(json.dumps(r))
        x.restart.reset_mock();self.assertEqual(x.expire_due_trials(),0);x.restart.assert_not_called()
        self.assertTrue(any(e['user']==u for e in x.parse_config(x.CONF.read_text())[2]))
    def test_ip_enforcement_skips_log_without_limited_accounts(self):
        self.case.create('vmess','alice');(x.IP_LIMITS/'vmess'/'ip'/'alice').write_text('0')
        with mock.patch.object(x,'log_data') as read:
            _,rows=x.activity_rows_many(('vmess',),enforcement=True)
            self.assertEqual(rows,{'vmess':[]});read.assert_not_called()
if __name__=='__main__':unittest.main()
