"""Interoperation tests (fixtures; no real reboot, accounts, services or network)."""
import pathlib
import subprocess
import tempfile
import unittest
from unittest import mock
from test_stage1 import load, x, s, monitor, autoscript_unlock as policy, ROOT
from test_boot_recovery import b
from test_stage9 import h

auto=load('auto-unlock')
UPDATE=(ROOT/'update.sh').read_text()

class Maintenance(unittest.TestCase):
    def setUp(self):
        t=tempfile.TemporaryDirectory();self.addCleanup(t.cleanup)
        self.path=pathlib.Path(t.name)
        for k,v in {'UPDATE_ROOT':self.path/'update','REBOOT_REQUEST':self.path/'reboot'}.items():
            patch=mock.patch.object(policy,k,v);patch.start();self.addCleanup(patch.stop)
        policy.UPDATE_ROOT.mkdir(mode=0o700)
    def make_pending(self):
        txn=policy.UPDATE_ROOT/'txn-test';txn.mkdir()
        marker=txn/'IN_PROGRESS';marker.touch()
        return marker
    def test_only_unfinished_and_reboot_pause(self):
        self.assertFalse(policy.maintenance_blocked())
        pending=self.make_pending()
        self.assertTrue(policy.maintenance_blocked())
        pending.unlink()
        self.assertFalse(policy.maintenance_blocked())
        policy.REBOOT_REQUEST.touch()
        self.assertTrue(policy.maintenance_blocked())
    def test_unsafe_update_dir_blocks(self):
        policy.UPDATE_ROOT.chmod(0o755)
        self.assertTrue(policy.maintenance_blocked())
    def test_no_account_scheduler_during_partial_update(self):
        pending=self.make_pending()
        with mock.patch.object(auto,'run') as run:
            self.assertEqual(auto.tick(),0)
            run.assert_not_called()
        with mock.patch.object(x,'RUNTIME',self.path/'x'):
            with self.assertRaises(x.Failure):
                with x.guard(): self.fail('should not enter transaction')
        with mock.patch.object(s,'RUNTIME',self.path/'ssh'):
            with self.assertRaises(s.Failure):
                with s.guard(): self.fail('should not enter transaction')
        pending.unlink()
        with mock.patch.object(x,'RUNTIME',self.path/'x'):
            with x.guard(): pass
    def test_health_monitor_off_or_pending_has_no_commands(self):
        self.make_pending()
        c=dict(h.DEFAULT,monitor=True,recovery=True)
        with mock.patch.object(h,'settings',return_value=c),mock.patch.object(h,'command') as cmd:
            self.assertEqual(h.tick(),0)
            cmd.assert_not_called()
    def test_scheduled_reboot_does_not_start_during_pending(self):
        self.make_pending()
        from contextlib import nullcontext
        with mock.patch.multiple(b,REQUESTED=self.path/'requested'),mock.patch.object(b,'reboot_guard',return_value=nullcontext()),mock.patch.object(b,'ok') as cmd,mock.patch.object(b,'log'):
            self.assertEqual(b.scheduled(),0)
            cmd.assert_not_called()
    def test_boot_late_api_three_probes_max(self):
        ready={'Id':'xray.service','LoadState':'loaded','ActiveState':'active','UnitFileState':'enabled','Job':''}
        with mock.patch.object(b,'api_ready',side_effect=[False,False,True]) as api,mock.patch.object(b,'unit_info',return_value=ready),mock.patch.object(b.time,'sleep') as sleep:
            self.assertTrue(b.await_api())
            self.assertEqual(api.call_count,3)
            self.assertEqual(sleep.call_count,2)
        with mock.patch.object(b,'api_ready',return_value=False) as api,mock.patch.object(b,'unit_info',return_value=ready),mock.patch.object(b.time,'sleep'):
            self.assertFalse(b.await_api())
            self.assertEqual(api.call_count,3)
    def test_boot_no_retry_if_xray_not_active(self):
        with mock.patch.object(b,'api_ready',return_value=False) as api,mock.patch.object(b,'unit_info',return_value={'ActiveState':'failed'}),mock.patch.object(b.time,'sleep') as sleep:
            self.assertFalse(b.await_api())
            api.assert_called_once()
            sleep.assert_not_called()
    def test_show_all_retains_empty_job(self):
        for job in ('','0'):
            info='Id=xray.service\nLoadState=loaded\nActiveState=failed\nUnitFileState=enabled\nJob='+job+'\n'
            result=subprocess.CompletedProcess([],0,stdout=info)
            with mock.patch.object(b,'command',return_value=result) as cmd:
                self.assertTrue(b.recoverable(b.unit_info('xray.service')))
                self.assertIn('--all',cmd.call_args.args[0])
    def test_auto_unlock_cron_noop(self):
        p=self.path/'cron'
        p.write_text(auto.ENTRY);p.chmod(0o644)
        with mock.patch.object(auto,'CRON',p),mock.patch.object(auto.tempfile,'mkstemp') as temp:
            self.assertEqual(auto.install(),0)
            temp.assert_not_called()

class UpdateIntegration(unittest.TestCase):
    def run_shell(self,script):
        with tempfile.TemporaryDirectory() as d:
            r=subprocess.run(['bash','-c',script,'_',d],capture_output=True,text=True)
            self.assertEqual(r.returncode,0,r.stdout+'\n'+r.stderr)
    def test_pre_mutation_rollback_does_not_rewrite_or_stop(self):
        fn=UPDATE[UPDATE.index('rollback() {'):UPDATE.index('cleanup() {')]
        self.run_shell(fn+'''
declare -a units targets
declare -A present was_active paused
MUTATED=0; WORK="$1"; units=(limitvmess limitvless); paused[limitvmess]=1
targets=("$1/unchanged"); present[$1/unchanged]=1
printf original >"$1/unchanged"; LOG="$1/log"
systemctl() { echo "$*" >>"$LOG"; return 0; }
rollback || exit 1
[[ $(cat "$1/unchanged") == original ]] && grep -qx 'start limitvmess' "$LOG" && ! grep -E 'stop |limitvless|daemon-reload' "$LOG"
''')
    def test_legacy_reboot_denied_smart_allowed(self):
        start=UPDATE.index('check_legacy_reboot() {')
        end=UPDATE.index('unduh_menu() {')
        fn=UPDATE[start:end].replace('/etc/cron.d/daily_reboot','"$ROOT/daily_reboot"').replace('/etc/cron.d/reboot_otomatis','"$ROOT/reboot_otomatis"')
        self.run_shell(fn+'''
ROOT="$1"; check_legacy_reboot || exit 1
printf '0 0 * * * root /sbin/reboot\\n' >"$ROOT/daily_reboot"
if check_legacy_reboot; then exit 1; fi
printf '0 0 * * * root /usr/local/sbin/autoreboot-run\\n' >"$ROOT/daily_reboot"
check_legacy_reboot || exit 1
printf '10 0 * * * root /usr/local/bin/reboot_otomatis\\n' >"$ROOT/reboot_otomatis"
! check_legacy_reboot
''')
    def test_lock_order_reboot_before_accounts(self):
        for a,b in [('autoscript-install.lock','autoscript-auto-unlock.lock'),('autoscript-auto-unlock.lock','autoscript-optional.lock'),('autoscript-optional.lock','autoscript-ssh-enforcement.lock'),('autoscript-ssh-enforcement.lock','autoscript-reboot.lock'),('autoscript-reboot.lock','exec 5<>')]:
            self.assertLess(UPDATE.index(a),UPDATE.index(b))
        self.assertIn('Reboot sudah dijadwalkan; update dibatalkan',UPDATE)
if __name__=='__main__':unittest.main()
