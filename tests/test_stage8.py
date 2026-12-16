"""Final audit regression: temporary files and mocks only; no live VPS operations."""
import os, pathlib, stat, subprocess, tempfile, unittest, zipfile
from unittest import mock
from test_stage1 import x,s,load
import test_stage3
from test_stage7 import inner,ROOT

class FinalAudit(unittest.TestCase):
    def setUp(self):
        self.case=test_stage3.Stage3(); self.case.setUp()
        self.addCleanup(self.case.doCleanups)
        self.case.patch(x,'checkpoint_before_restart',mock.Mock())
    def test_limit_edit_exact_name_preserves_usage_and_expiry(self):
        self.case.create('vmess','alice'); self.case.create('vmess','alice2')
        q,l,u=x.limit_paths('vmess','alice'); u.write_text('12345\n')
        before=x.CONF.read_text(); other=x.account_db('vmess').read_text().splitlines()[1]
        x.restart.reset_mock()
        self.assertEqual(x.edit_limit('vmess','alice','ip','0'),0)
        self.assertEqual(x.edit_limit('vmess','alice','quota','4'),0)
        self.assertEqual(int(l.read_text()),0)
        self.assertEqual(int(q.read_text()),4*1073741824)
        self.assertEqual(u.read_text(),'12345\n')
        self.assertIn(other,x.account_db('vmess').read_text())
        self.assertEqual(before,x.CONF.read_text());x.restart.assert_not_called()
    def test_quota_edit_locked_not_unlock_or_reset(self):
        self.case.create('trojan','alice')
        q,l,u=x.limit_paths('trojan','alice');u.write_text(str(2*1073741824))
        x.change('lock','trojan','alice','quota',(2*1073741824,2*1073741824))
        before=x.DB.read_text();x.restart.reset_mock()
        x.edit_limit('trojan','alice','quota','4')
        self.assertEqual(x.DB.read_text(),before)
        self.assertEqual(int(u.read_text()),2*1073741824)
        x.restart.assert_not_called()
        self.assertEqual(x.change('unlock','trojan','alice','CLI'),0)
    def test_bad_limit_or_unknown_account_refused(self):
        self.case.create('vless','alice')
        for user,kind,value in [('alice','ip','-1'),('alice','quota','99999999999999'),('../x','ip','1'),('bob','ip','1')]:
            with self.assertRaises(x.Failure):x.edit_limit('vless',user,kind,value)
        self.assertEqual(x.intval(x.IP_LIMITS/'vless'/'ip'/'alice'),3)
    def test_xray_edit_rollback(self):
        self.case.create('vmess','alice')
        path=x.IP_LIMITS/'vmess'/'ip'/'alice'; before=x.account_db('vmess').read_text(); real=x.write_atomic
        def fail(p,value,*args):
            if p==path and value=='12\n':raise OSError('fixture')
            return real(p,value,*args)
        with mock.patch.object(x,'write_atomic',side_effect=fail):
            with self.assertRaises(x.Failure):x.edit_limit('vmess','alice','ip','12')
        self.assertEqual(path.read_text(),'3\n')
        self.assertEqual(x.account_db('vmess').read_text(),before)
    def setup_ssh(self):
        s.DB.write_text('#ssh# alice pw 0 2 Jan 01, 2099\n#ssh# alice2 pw2 0 7 Jan 01, 2099\n')
        s.LIMIT.mkdir()
        (s.LIMIT/'alice').write_text('2\n')
    def test_ssh_limit_exact_and_no_password_change(self):
        self.setup_ssh()
        with mock.patch.object(s,'identity'),mock.patch.object(s,'run') as run:
            self.assertEqual(s.edit_limit('alice','0'),0)
            run.assert_not_called()
        self.assertIn('#ssh# alice pw 0 0 Jan 01, 2099',s.DB.read_text())
        self.assertIn('#ssh# alice2 pw2 0 7 Jan 01, 2099',s.DB.read_text())
        self.assertEqual((s.LIMIT/'alice').read_text(),'0\n')
    def test_ssh_rollback_on_database_failure(self):
        self.setup_ssh();real=s.atomic
        def fail(p,value):
            if p==s.DB:raise OSError('fixture')
            return real(p,value)
        with mock.patch.object(s,'identity'),mock.patch.object(s,'atomic',side_effect=fail):
            with self.assertRaises(OSError):s.edit_limit('alice','4')
        self.assertEqual((s.LIMIT/'alice').read_text(),'2\n')
    def test_no_stats_subprocess_when_daemon_unavailable(self):
        self.case.create('vmess','alice')
        with mock.patch.object(x,'service_epoch',return_value=None),mock.patch.object(x,'stats_delta') as stats:
            self.assertEqual(x.quota_check('vmess'),1)
            stats.assert_not_called()

class ArchiveAndCron(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup)
        self.root=pathlib.Path(self.temp.name)
        text=(ROOT/'update.sh').read_text()
        self.validator=text[text.index('check_menu_archive() {'):text.index('ekstrak_menu() {')]
    def validate(self,file):
        return subprocess.run(['bash','-c',self.validator+'\ncheck_menu_archive "$1"','_',str(file)],capture_output=True).returncode
    def test_release_archive_passes(self):
        self.assertEqual(self.validate(ROOT/'Cdy/menu.zip'),0)
    def test_archive_bad_path_and_symlink(self):
        for number,name in enumerate(('../../etc/passwd','menu/../oops','/menu/ssh-sessions','menu/optional-lib/../x','menu\\evil','menu/evil')):
            p=self.root/('a%d.zip'%number)
            with zipfile.ZipFile(p,'w') as z:
                z.writestr('menu/optional-lib/common.sh','x')
                z.writestr('menu/ssh-sessions','x')
                i=zipfile.ZipInfo(name)
                if name=='menu/evil':i.create_system=3;i.external_attr=(stat.S_IFLNK|0o777)<<16
                z.writestr(i,'x')
            self.assertNotEqual(self.validate(p),0)
    def test_unknown_or_duplicate_entries_refused(self):
        p=self.root/'a.zip'
        with zipfile.ZipFile(p,'w') as z:
            z.writestr('menu/ssh-sessions','x')
            z.writestr('menu/optional-lib/common.sh','x')
            z.writestr('menu/unknown/nested','x')
        self.assertNotEqual(self.validate(p),0)
    def test_remote_update_not_stale_local(self):
        script=(ROOT/'update.sh').read_text()
        self.assertIn('AUTOSCRIPT_UPDATE_LOCAL:-0',script)
        self.assertNotIn('SOURCE=$(cat /etc/autoscript-optional/source',script)
        self.assertIn('rm -f /etc/autoscript-optional/source',script)
        self.assertNotIn('/etc/autoscript-optional/source',inner('optional-update').decode())
    def test_reboot_replaces_both_legacy_jobs_and_off(self):
        mod=load('autoreboot')
        with mock.patch.object(mod,'CRON',self.root),mock.patch.object(mod,'LOCK',self.root/'lock'):
            daily=self.root/'daily_reboot'; custom=self.root/'reboot_otomatis'
            daily.write_text('0 3 * * * root /sbin/reboot\n')
            custom.write_text('10 0 */7 * * root /usr/local/bin/reboot_otomatis\n')
            mod.change(5)
            self.assertFalse(daily.exists());self.assertEqual(custom.read_text(),'10 0 * * 0 root /usr/local/sbin/autoreboot-run\n')
            mod.change(7);self.assertFalse(custom.exists())
    def test_custom_reboot_job_not_overwritten(self):
        mod=load('autoreboot')
        with mock.patch.object(mod,'CRON',self.root),mock.patch.object(mod,'LOCK',self.root/'lock'):
            p=self.root/'daily_reboot';p.write_text('0 3 * * * root /custom/job\n')
            with self.assertRaises(ValueError):mod.change(7)
            self.assertEqual(p.read_text(),'0 3 * * * root /custom/job\n')
    def test_main_menu_widths_and_number13(self):
        import re
        script=inner('menu').decode()
        funcs=script[script.index('ui_init() {'):script.index('function Select_Display()')]
        for width in (30,38,49,51):
            result=subprocess.run(['bash','-c',funcs+'\nui_init; Acces_Use_Command'],env=dict(os.environ,COLUMNS=str(width)),text=True,capture_output=True,check=True)
            lines=re.sub(r'\x1b\[[0-9;]*m','',result.stdout).splitlines()
            self.assertTrue(any('13.) OPTIONAL FEATURES' in line for line in lines))
            self.assertTrue(all(len(line)==min(width,51) for line in lines),lines)
    def test_menu_handlers_and_no_broad_log_deletion(self):
        self.assertIn('  del-ssr',inner('m-ssr').decode())
        self.assertNotIn('delet-ssr',inner('m-ssr').decode())
        self.assertLess(inner('m-tro').decode().index('x) exit'),inner('m-tro').decode().index('*) exec'))
        self.assertNotIn('find /var/log',inner('clearlog').decode())
        self.assertNotIn('rm -rf',inner('delet-cache-file').decode())
        for name in ('ganti-ip-ssh','ganti-ip-vmess','ganti-ip-vless','ganti-ip-trojan','change-vmess-qouta','change-vless-qouta','trojan-qouta'):
            self.assertIn('edit-limit',inner(name).decode())
            self.assertNotIn('sed -i',inner(name).decode())

if __name__=='__main__':unittest.main()
