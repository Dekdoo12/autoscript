"""Stage 1 reboot safety: all reboot/service commands mocked; no live VPS."""
import contextlib
import pathlib
import tempfile
import unittest
from unittest import mock
from test_stage1 import load
from test_stage7 import inner, ROOT

b = load('boot-recovery')

class BootRecovery(unittest.TestCase):
    def setUp(self):
        d=tempfile.TemporaryDirectory(); self.addCleanup(d.cleanup)
        self.root=pathlib.Path(d.name)
        for name,value in [('LOCKROOT',self.root),('PRIVATE',(self.root/'xray',self.root/'ssh')),('CRON',self.root),
                           ('LOG',self.root/'history'),('UNITDIR',self.root),('REQUESTED',self.root/'requested'),('BOOT_DONE',self.root/'done')]:
            p=mock.patch.object(b,name,value);p.start();self.addCleanup(p.stop)
    def schedule(self):
        (b.CRON/'reboot_otomatis').write_text('0 0 * * * root /usr/local/sbin/autoreboot-run\n')
    def test_busy_install_blocks(self):
        self.schedule()
        with b.lock(b.LOCKROOT/'autoscript-install.lock'), mock.patch.object(b,'ok') as cmd:
            self.assertEqual(b.scheduled(),0);cmd.assert_not_called()
    def test_backup_blocks(self):
        self.schedule()
        with mock.patch.object(b,'backup_busy',return_value=True),mock.patch.object(b,'ok') as cmd:
            self.assertEqual(b.scheduled(),0);cmd.assert_not_called()
    def test_no_schedule_or_duplicate(self):
        with mock.patch.object(b,'ok') as cmd:
            self.assertEqual(b.scheduled(),0)
            self.schedule()
            (b.CRON/'daily_reboot').write_text('0 3 * * * root /sbin/reboot\n')
            self.assertEqual(b.scheduled(),0);cmd.assert_not_called()
    def test_schedule_only_one_reboot_request(self):
        self.schedule()
        with mock.patch.object(b,'backup_busy',return_value=False),mock.patch.object(b,'ok',return_value=True) as cmd:
            self.assertEqual(b.scheduled(),0);self.assertEqual(b.scheduled(),0)
            self.assertEqual(sum(c.args[0]==['systemctl','--no-block','reboot'] for c in cmd.call_args_list),1)
    def test_rejected_reboot_not_marked(self):
        self.schedule()
        with mock.patch.object(b,'backup_busy',return_value=False),mock.patch.object(b,'ok',side_effect=[True,False]):
            self.assertEqual(b.scheduled(),1);self.assertFalse(b.REQUESTED.exists())
    def test_disabled_timer_blocks(self):
        self.schedule()
        with mock.patch.object(b,'backup_busy',return_value=False),mock.patch.object(b,'ok',return_value=False) as cmd:
            self.assertEqual(b.scheduled(),1);cmd.assert_called_once_with(['systemctl','is-enabled','--quiet',b.TIMER])
    def test_install_only_enables_future_boot(self):
        with mock.patch.object(b,'ok',return_value=True) as cmd:
            self.assertEqual(b.install(),0)
            self.assertIn('OnBootSec=90s',(b.UNITDIR/b.TIMER).read_text())
            self.assertIn('Type=oneshot',(b.UNITDIR/b.SERVICE).read_text())
            self.assertEqual([c.args[0] for c in cmd.call_args_list],[['systemctl','daemon-reload'],['systemctl','enable',b.TIMER]])
    def test_custom_unit_preserved(self):
        (b.UNITDIR/b.SERVICE).write_text('custom')
        with mock.patch.object(b,'ok') as cmd:
            with self.assertRaises(OSError):b.install()
            cmd.assert_not_called()
        self.assertEqual((b.UNITDIR/b.SERVICE).read_text(),'custom')
    def info(self,state='active',enabled='enabled'):
        return dict(LoadState='loaded',ActiveState=state,UnitFileState=enabled,Job='0')
    def test_recover_only_failed_enabled(self):
        for info in (self.info(),self.info('inactive'),self.info('failed','disabled')):
            with mock.patch.object(b,'unit_info',return_value=info),mock.patch.object(b,'ok') as cmd:
                b.recover('xray.service',True);cmd.assert_not_called()
        with mock.patch.object(b,'unit_info',side_effect=[self.info('failed'),self.info('failed'),self.info()]),mock.patch.object(b,'ok',return_value=True) as cmd,mock.patch.object(b,'backup_busy',return_value=False):
            self.assertTrue(b.recover('xray.service',True));cmd.assert_called_once_with(['systemctl','start','xray.service'],20)
    def test_api_unready_no_quota_start(self):
        def info(unit):
            return self.info('failed') if unit in b.QUOTA else self.info()
        with mock.patch.object(b,'unit_info',side_effect=info),mock.patch.object(b,'api_ready',return_value=False),mock.patch.object(b.time,'sleep'),mock.patch.object(b,'port_check',return_value=[]),mock.patch.object(b,'ok') as cmd:
            self.assertEqual(b.boot(),1);cmd.assert_not_called()
            self.assertEqual(b.boot(),0);cmd.assert_not_called()
    def test_healthy_boot_no_start_and_off_quota_kept(self):
        def info(unit):
            return self.info('inactive','disabled') if unit in b.QUOTA else self.info()
        with mock.patch.object(b,'unit_info',side_effect=info),mock.patch.object(b,'api_ready',return_value=True),mock.patch.object(b,'port_check',return_value=[]),mock.patch.object(b,'ok') as cmd:
            self.assertEqual(b.boot(),0);cmd.assert_not_called()
            self.assertEqual(b.boot(),0)
    def test_fresh_default_off_and_order(self):
        src=(ROOT/'v5.sh').read_text()
        f=src[src.index('schedule_reboot() {'):src.index('tune_sysctl()')]
        self.assertIn('boot-recovery install',f)
        self.assertNotIn('/sbin/reboot',f)
        for p in ('vmess','vless','trojan'):
            self.assertIn('After=syslog.target network-online.target xray.service',(ROOT/'Fls'/('limit'+p+'.service')).read_text())
        self.assertIn(b'boot-recovery scheduled',inner('autoreboot-run'))
if __name__=='__main__':unittest.main()
