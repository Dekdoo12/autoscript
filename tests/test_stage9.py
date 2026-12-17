"""Health monitor regression tests: no live services, accounts, or Telegram calls."""
import pathlib,tempfile,unittest,subprocess,sys
from unittest import mock
from test_stage1 import load,monitor
from test_stage7 import ROOT,inner
h=load('health-monitor')

def unit_info(u,active='failed',enabled='enabled',job=''):
    return dict(Id=u,LoadState='loaded',ActiveState=active,UnitFileState=enabled,Job=job)

class HealthTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        root=pathlib.Path(self.tmp.name)
        for k,v in dict(ROOT=root/'state',CONFIG=root/'config',LOCK_ROOT=root,XRAY_LOCK=root/'xray'/'lock',HISTORY=root/'state'/'history.jsonl').items():
            p=mock.patch.object(h,k,v);p.start();self.addCleanup(p.stop)
        self.c=dict(h.DEFAULT,monitor=True,recovery=True)
        self.s=h.new_state()
    def patch(self,key,**kw):
        p=mock.patch.object(h,key,**kw);m=p.start();self.addCleanup(p.stop);return m
    def setup_units(self,which=('xray.service',)):
        h.private_dir(h.ROOT)
        self.show=self.patch('show_unit',side_effect=lambda u:unit_info(u) if u in which else unit_info(u,'active'))
        self.rec=self.patch('record');self.cmd=self.patch('command',return_value=None)
    def test_default_off_no_io(self):
        with mock.patch.object(h,'command') as cmd:
            self.assertEqual(h.tick(),0);cmd.assert_not_called()
        self.assertFalse(h.ROOT.exists());self.assertFalse(h.CONFIG.exists())
    def test_recovery_requires_monitor(self):
        h.configure(monitor=True,recovery=True);self.assertTrue(h.settings()['recovery'])
        h.configure(monitor=False,recovery=False);self.assertFalse(h.settings()['monitor'])
    def test_only_allowlisted_failed_enabled_idle(self):
        for state,enabled,job in [('inactive','enabled',''),('active','enabled',''),('failed','disabled',''),('failed','masked',''),('activating','enabled',''),('failed','enabled','123')]:
            self.assertFalse(h.recoverable(unit_info('xray.service',state,enabled,job),'xray.service'))
        for u in ('ssh.service','openvpn.service','noobzvpn.service'):
            self.assertFalse(h.recoverable(unit_info(u),u))
        self.assertTrue(h.recoverable(unit_info('xray.service'),'xray.service'))
    def test_budget_cooldown_and_persistence(self):
        self.setup_units()
        def start(args,timeout):
            self.assertEqual(args,['systemctl','start','xray.service'])
            self.assertTrue(h.state()['units']['xray.service']['pending'])
        self.cmd.side_effect=start
        h.update_units(self.c,self.s,1000);self.cmd.assert_not_called()
        for t in (1060,1100,1660,2260,2900):h.update_units(self.c,self.s,t)
        self.assertEqual(self.cmd.call_count,3)
        self.assertEqual(h.state()['units']['xray.service']['attempts'],3)
        self.assertEqual(sum(a.args[1]=='health-recovery-limit' for a in self.rec.call_args_list),1)
    def test_monitor_only(self):
        self.setup_units()
        for i in range(3):h.update_units(dict(self.c,recovery=False),self.s,1000+i*600)
        self.cmd.assert_not_called()
        self.assertEqual(sum(a.args[1]=='health-service-failed' for a in self.rec.call_args_list),1)
    def test_one_action_per_tick(self):
        self.setup_units(('xray.service','nginx.service'))
        h.update_units(self.c,self.s,1000);h.update_units(self.c,self.s,1060)
        self.assertEqual(self.cmd.call_count,1)
        h.update_units(self.c,self.s,1120);self.assertEqual(self.cmd.call_count,2)
    def test_recheck_refuses_changed_status(self):
        self.setup_units()
        h.update_units(self.c,self.s,1000)
        seq=iter([unit_info('xray.service'),unit_info('xray.service','inactive')])
        self.show.side_effect=lambda u:next(seq) if u=='xray.service' else unit_info(u,'active')
        h.update_units(self.c,self.s,1060);self.cmd.assert_not_called()
    def test_pending_third_attempt_resolved(self):
        self.setup_units()
        self.s['units']['xray.service']=dict(h.incident(),failed=2,attempts=3,pending=True,alerted=True)
        h.update_units(self.c,self.s,1000)
        self.assertFalse(self.s['units']['xray.service']['pending'])
        self.assertTrue(any(a.args[1]=='health-recovery-limit' for a in self.rec.call_args_list))
        self.cmd.assert_not_called()
    def test_two_healthy_observations_reset_budget(self):
        self.setup_units(())
        self.s['units']['xray.service']=dict(h.incident(),attempts=3,alerted=True)
        h.update_units(self.c,self.s,1000);self.assertEqual(self.s['units']['xray.service']['attempts'],3)
        h.update_units(self.c,self.s,1060);self.assertEqual(self.s['units']['xray.service']['attempts'],0)
    def test_resource_hysteresis(self):
        h.private_dir(h.ROOT)
        rec=self.patch('record')
        values=self.patch('resources')
        for pct in (95,96,92,94,88,85,84,80):
            values.return_value={'cpu':pct,'ram':0,'disk':0};h.update_resources(self.c,self.s)
        self.assertEqual([a.args[1] for a in rec.call_args_list],['health-high','health-normal'])
    def test_ssl_only_transitions(self):
        h.private_dir(h.ROOT)
        rec=self.patch('record')
        days=self.patch('certificate_days')
        for d in (30,14,13,3,0,-1,-2,None,None,90):
            days.return_value=d;h.update_ssl(self.c,self.s)
        self.assertEqual([a.args[1] for a in rec.call_args_list],['health-ssl-warning','health-ssl-critical','health-ssl-expired','health-ssl-error','health-ssl-normal'])
    def test_reboot_and_interval(self):
        h.configure(monitor=True)
        bid=self.patch('boot_id',return_value='boot1')
        rec=self.patch('record');res=self.patch('update_resources');ssl=self.patch('update_ssl',return_value=True);self.patch('update_units');self.patch('scheduled_resources',return_value={});self.patch('show_units',return_value={});self.patch('certificate_signature',return_value=[1,2,3,4,5])
        with mock.patch.object(h.time,'monotonic',side_effect=[1000,1060,1180,100]):
            h.tick();h.tick();h.tick()
            self.assertEqual(res.call_count,2);self.assertEqual(ssl.call_count,1);rec.assert_not_called()
            bid.return_value='boot2';h.tick()
        self.assertEqual(res.call_count,3);self.assertEqual(ssl.call_count,2);rec.assert_called_once_with(h.settings(),'health-reboot','server')
    def test_lock_contention_skips_tick(self):
        h.configure(monitor=True)
        with h.lock(h.ROOT/'tick.lock'),mock.patch.object(h,'resources') as r:
            self.assertEqual(h.tick(),0);r.assert_not_called()
    def test_readonly_check(self):
        with mock.patch.object(h,'show_units',return_value={}),mock.patch.object(h,'resources',return_value={'cpu':None}),mock.patch.object(h,'certificate_days',return_value=None),mock.patch.object(h,'local_ports',return_value={443}),mock.patch.object(h,'record') as rec:
            h.check();rec.assert_not_called()
        self.assertFalse(h.ROOT.exists())
    def test_telegram_event_format_validation(self):
        with mock.patch.object(monitor.os,'geteuid',return_value=0),mock.patch.object(monitor,'emit',return_value=True) as emit,mock.patch.object(sys,'argv',['ssh-monitor','health-event','health-high','cpu','95','90']):
            self.assertEqual(monitor.main(),0)
        e=emit.call_args.args[0];self.assertTrue(monitor.valid_event(e));self.assertIn('95%',monitor.message(e))
        for args in (['health-event','health-high','cpu','101','90'],['health-event','health-recovery-ok','ssh.service','1','3'],['health-event','health-reboot','server','1','0']):
            with mock.patch.object(monitor.os,'geteuid',return_value=0),mock.patch.object(monitor,'emit') as emit,mock.patch.object(sys,'argv',['ssh-monitor']+args):
                self.assertEqual(monitor.main(),1);emit.assert_not_called()
    def test_archives_and_scheduler(self):
        self.assertIn(b'/usr/local/sbin/health-monitor tick',inner('auto-unlock'))
        self.assertIn(b'25.) Server Health Monitor',inner('m-ftr'))
        for file in ('v5.sh','update.sh'):
            self.assertIn('menu/health-monitor',(ROOT/file).read_text())

if __name__=='__main__':unittest.main()
