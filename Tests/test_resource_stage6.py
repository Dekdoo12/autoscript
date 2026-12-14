"""Stage6 tests: temporary files, mocks; real logrotate isolated from live logs."""
import datetime as dt
import importlib.util
import io
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch
import zipfile
R=Path(__file__).resolve().parents[1]
BASE=Path('/mnt/data/autoscript-stage1-refined-stage2-stage3-refined-stage4-stage5-github.zip')
STAGE6=Path('/mnt/data/autoscript-stage1-refined-stage2-stage3-refined-stage4-stage5-stage6-github.zip')
def load(name,path):
    spec=importlib.util.spec_from_file_location(name,R/path); mod=importlib.util.module_from_spec(spec); spec.loader.exec_module(mod); return mod
m=load('resource6','Modules/resource.py'); x=load('xraylog6','Fls/xray-backend.py')

class ResourceTests(unittest.TestCase):
    def test_fresh_no_default_reboot_or_truncate(self):
        changes,notes=m.plan_cron({},True)
        self.assertEqual(set(changes),{'daily_backup','xp_sc','xp_all'})
        self.assertIn('0 23 * * * root '+m.HELPER+' backup-run',changes['daily_backup'])
        self.assertFalse(any('truncate' in s or 'reboot' in s for s in changes.values()))
    def test_migrate_stock_and_keep_selected_schedules(self):
        old={k:next(iter(v))+'\n' for k,v in m.LEGACY.items()}
        old['backup_otomatis']='10 */6 * * * root /usr/local/bin/backup_otomatis\n'
        old['reboot_otomatis']='10 0 1 * * root /usr/local/bin/reboot_otomatis\n'
        changes,notes=m.plan_cron(old)
        for n in ('daily_backup','daily_reboot','logclean','log.nginx','log.xray'):self.assertIsNone(changes[n])
        self.assertIn('10 */6 * * * root '+m.HELPER+' backup-run',changes['backup_otomatis'])
        self.assertIn('10 0 1 * * root '+m.HELPER+' reboot-run',changes['reboot_otomatis'])
        after={**old,**changes}; again,_=m.plan_cron(after);self.assertEqual({**after,**again},after)
    def test_disabled_backup_and_expiry_not_recreated_on_update(self):
        self.assertEqual(m.plan_cron({},False)[0],{})
    def test_custom_cron_and_custom_shell_preserved(self):
        old={'daily_reboot':'0 4 * * * root /sbin/reboot\n','daily_backup':'0 23 * * * root /usr/bin/custom\n','logclean':'SHELL=/bin/bash\n'+next(iter(m.LEGACY['logclean']))+'\n','xp_all':'0 5 * * * root /usr/local/sbin/xp\n'}
        changes,notes=m.plan_cron(old);self.assertEqual(changes,{});self.assertEqual(len(notes),4)
    def test_menu_schedule_off_disables_both_jobs(self):
        with patch.object(m,'read',return_value=None),patch.object(m,'apply_files') as apply:
            m.schedule('reboot',0); self.assertEqual(apply.call_args.args[0],{m.CRON/'daily_reboot':None,m.CRON/'reboot_otomatis':None})
            m.schedule('backup',4); c=apply.call_args.args[0];self.assertIsNone(c[m.CRON/'daily_backup']);self.assertIn('0 0 * * *',c[m.CRON/'backup_otomatis'])
    def test_no_force_rewrite_custom_schedule(self):
        with patch.object(m,'read',return_value='0 5 * * * root /custom'),patch.object(m,'apply_files') as apply:
            with self.assertRaises(ValueError):m.schedule('backup',1)
            apply.assert_not_called()
    def test_swap_size_based_on_ram_and_disk(self):
        self.assertEqual([m.swap_size(r,10000,20000) for r in (512,1024,2048,3072,4096,8192)],[512,1024,1024,512,0,0])
        self.assertEqual(m.swap_size(512,1200,20000),0)
        self.assertEqual(m.swap_size(1024,2200,30000),0)
    def test_existing_swap_skip_before_fstab(self):
        with patch.object(m,'memory_info',return_value={'MemTotal':512,'SwapTotal':1024}),patch.object(m,'read') as read:
            self.assertEqual(m.swap_plan()[0],0);read.assert_not_called()
    @unittest.skipUnless(os.geteuid()==0,'root-owned temporary fixture')
    def test_swap_success_and_failure_keep_fstab(self):
        for fail in (False,True):
            with tempfile.TemporaryDirectory() as d:
                d=Path(d); f=d/'fstab'; f.write_text('# original\n');p=d/'swapfile'
                def runner(*args,**kw):
                    if fail and args[0]=='swapon':raise subprocess.CalledProcessError(1,args)
                    return Mock(returncode=0)
                with patch.object(m,'swap_plan',return_value=(512,'fixture')),patch.object(m,'backup_paths'),patch.object(m,'low_priority'),patch.object(m,'run',side_effect=runner):
                    if fail:
                        with self.assertRaises(subprocess.CalledProcessError):m.swap_ensure(f,p)
                        self.assertFalse(p.exists());self.assertEqual(f.read_text(),'# original\n')
                    else:
                        m.swap_ensure(f,p);self.assertTrue(p.exists());self.assertEqual(p.stat().st_mode&0o777,0o600);self.assertIn(str(p)+' none swap sw 0 0',f.read_text())
    @unittest.skipUnless(os.geteuid()==0,'root-owned temporary fixture')
    def test_never_overwrite_existing_swapfile(self):
        with tempfile.TemporaryDirectory() as d:
            d=Path(d); f=d/'fstab';f.write_text('# original\n');p=d/'swapfile';p.write_text('keep')
            with patch.object(m,'swap_plan',return_value=(512,'fixture')),patch.object(m,'backup_paths'),patch.object(m,'low_priority') as low:
                with self.assertRaises(FileExistsError):m.swap_ensure(f,p)
                self.assertEqual(p.read_text(),'keep');low.assert_not_called()
    def test_memory_cleanup_only_legacy(self):
        s='net.core.rmem_default = 67108864\n# KIZARU stage5 retired: net.core.wmem_default = 67108864\nvm.swappiness = 1\nvm.overcommit_memory = 1\nvm.nr_hugepages = 20\n'
        out=m.memory_cleanup(s);self.assertIn('# KIZARU stage6 retired: vm.swappiness = 1',out);self.assertIn('# KIZARU stage6 retired: vm.overcommit_memory = 1',out);self.assertIn('vm.nr_hugepages = 20',out);self.assertEqual(m.memory_cleanup(out),out)
        for custom in ('vm.swappiness = 1\nvm.overcommit_memory = 1\n',s+'vm.swappiness = 10\n',s.replace('vm.overcommit_memory = 1','vm.overcommit_memory = 2')):self.assertEqual(m.memory_cleanup(custom),custom)
    @unittest.skipUnless(os.geteuid()==0,'root-owned temporary fixture')
    def test_file_transaction_rolls_back_and_backup_failure(self):
        with tempfile.TemporaryDirectory() as d:
            d=Path(d); a=d/'a';b=d/'b';a.write_text('old');a.chmod(0o600); real=m.atomic
            def atomic(p,value,mode):
                if p==b: raise OSError('fixture failure')
                real(p,value,mode)
            with patch.object(m,'backup_paths'),patch.object(m,'atomic',side_effect=atomic):
                with self.assertRaises(OSError):m.apply_files({a:'new',b:'new'})
            self.assertEqual(a.read_text(),'old');self.assertEqual(a.stat().st_mode&0o777,0o600);self.assertFalse(b.exists())
            with patch.object(m,'backup_paths',side_effect=OSError('backup failed')):
                with self.assertRaises(OSError):m.apply_files({a:'new'})
            self.assertEqual(a.read_text(),'old')
    @unittest.skipUnless(os.geteuid()==0,'root-owned temporary fixture')
    def test_retention_only_completed_scheduled(self):
        with tempfile.TemporaryDirectory() as d:
            d=Path(d)
            for day in range(1,11):
                p=d/f'202612{day:02}T010000Z-scheduled-abcd';p.mkdir(mode=0o700)
                for n in ('COMPLETE','SHA256SUMS','files.tar.gz'):(p/n).touch()
            manual=d/'20261201T010000Z-manual-abcd';manual.mkdir(mode=0o700)
            incomplete=d/'20261201T010001Z-scheduled-abcd';incomplete.mkdir(mode=0o700)
            link=d/'20261201T010002Z-scheduled-abcd';link.symlink_to(manual,target_is_directory=True)
            m.retain_automatic(d);self.assertEqual(len(m.completed_automatic(d)),7);self.assertTrue(manual.is_dir());self.assertTrue(incomplete.is_dir());self.assertTrue(link.is_symlink());self.assertFalse((d/'20261201T010000Z-scheduled-abcd').exists())
    def test_backup_not_pruned_when_verification_fails(self):
        with patch.object(m,'free_enough',return_value=True),patch.object(m,'lock',return_value=__import__('contextlib').nullcontext()),patch.object(m,'read',return_value=None),patch.object(m,'low_priority',return_value=Mock(stdout='fixture\n')),patch.object(m,'run',side_effect=subprocess.CalledProcessError(1,['verify'])),patch.object(m,'append_status'),patch.object(m,'retain_automatic') as retain:
            with self.assertRaises(subprocess.CalledProcessError):m.backup_run()
            retain.assert_not_called()
    def test_backup_disk_guard_skips(self):
        with patch.object(m,'free_enough',return_value=False),patch.object(m,'low_priority') as low:
            with self.assertRaises(ValueError):m.backup_run()
            low.assert_not_called()
    def test_distro_rotation_duplicate_protection(self):
        result=Mock(returncode=0,stdout='',stderr='rotating pattern: /var/log/nginx/*.log\nconsidering log /var/log/xray/access.log\n')
        with patch.object(m.shutil,'which',return_value='/usr/sbin/logrotate'),patch.object(m,'run',return_value=result),patch.object(m,'read',return_value=None):self.assertEqual(m.rotation_plan(),{})
        with patch.object(m.shutil,'which',return_value='/usr/sbin/logrotate'),patch.object(m,'run',return_value=result),patch.object(m,'read',return_value='existing'):
            with self.assertRaises(ValueError):m.rotation_plan()
    @unittest.skipUnless(shutil.which('logrotate') and os.geteuid()==0,'real logrotate root fixture')
    def test_real_logrotate_copytruncate_preserves_open_fd(self):
        with tempfile.TemporaryDirectory() as d:
            d=Path(d);a=d/'access.log';e=d/'error.log';c=d/'cfg';a.write_text('before\n');e.write_text('error\n')
            c.write_text(m.logrotate_conf('root','root').replace('/var/log/xray/',str(d)+'/'))
            with a.open('a') as f:
                subprocess.run(['logrotate','-f','-s',str(d/'state'),str(c)],check=True,capture_output=True,text=True)
                self.assertEqual(a.read_text(),'');self.assertEqual((d/'access.log.1').read_text(),'before\n');f.write('after\n');f.flush()
            self.assertEqual(a.read_text(),'after\n');self.assertEqual((d/'error.log.1').read_text(),'error\n')
    def test_limit_ip_across_rotation_and_stale_log(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'access.log';q=p.with_name('access.log.1');now=dt.datetime.now();since=now-dt.timedelta(seconds=60);stamp=now.strftime('%Y/%m/%d %H:%M:%S')
            p.write_text(stamp+' from tcp:203.0.113.1:443 accepted tcp:example.org:80 email: alice\n');q.write_text(stamp+' from tcp:203.0.113.2:443 accepted tcp:example.org:80 email: alice\n')
            found=x.log_ips(x.recent_log_lines(p,since),since);self.assertEqual(len(found['alice']),2)
            old=(now-dt.timedelta(minutes=5)).timestamp();os.utime(q,(old,old));found=x.log_ips(x.recent_log_lines(p,since),since);self.assertEqual(len(found['alice']),1)
    def test_bounded_log_reader_and_symlinks(self):
        with tempfile.TemporaryDirectory() as d:
            d=Path(d); p=d/'access.log';q=d/'access.log.1';p.write_text('A'*200+'\nlast\n');q.write_text('previous\n');since=dt.datetime.now()-dt.timedelta(seconds=60)
            self.assertEqual(list(x.recent_log_lines(p,since,limit=10)),['last'])
            p.unlink();p.symlink_to(q);self.assertEqual(list(x.recent_log_lines(p,since)),['previous'])
    def test_installer_and_update_integration(self):
        install=(R/'v5.sh').read_text(); update=(R/'update.sh').read_text()
        self.assertNotIn('0 3 * * * root /sbin/reboot',install);self.assertNotIn('truncate -s 0 /var/log',install);self.assertIn('kizaru-resource fresh',install);self.assertIn('resource.py" swap-ensure',install);self.assertIn('vnstat --add -i',install);self.assertNotIn('chronyd -q',install)
        self.assertIn('usr/local/sbin/kizaru-resource',update);self.assertNotIn('kizaru-resource fresh',update);self.assertNotIn('systemctl restart xray',update)
    def test_quota_service_priority_and_no_hard_limit(self):
        s=(R/'Fls/xray-quota.service').read_text();self.assertIn('RestartSec=15s',s);self.assertIn('CPUWeight=50',s);self.assertIn('IOWeight=50',s);self.assertNotIn('MemoryMax=',s);self.assertNotIn('CPUQuota=',s)
    @unittest.skipUnless(BASE.exists() and STAGE6.exists(),'stage5/stage6 baselines not mounted')
    def test_scope_menu_and_unchanged_network_accounts(self):
        with zipfile.ZipFile(BASE) as z,zipfile.ZipFile(STAGE6) as stage6:
            for n in ('Cfg/config.json','Cfg/nginx.conf','Cfg/xray.conf','Cfg/haproxy.cfg','Fls/sshd','Fls/ws','Fls/ssh-sessions.py','Fls/bbr.sh','Modules/network.py','Modules/firewall.sh','Modules/config.py'):
                self.assertEqual((R/n).read_bytes(),z.read('v5-main/'+n),n)
            oldx=z.read('v5-main/Fls/xray-backend.py').decode(); newx=stage6.read('v5-main/Fls/xray-backend.py').decode()
            # All dynamic API, quota transactions and account CRUD untouched apart from log scan.
            start=oldx.index('            path=self.path(\'var/log/xray/access.log\')');end=oldx.index('            counts=defaultdict(int)',start)
            nstart=newx.index('            path=self.path(\'var/log/xray/access.log\')');nend=newx.index('            counts=defaultdict(int)',nstart)
            stripped=newx[:nstart]+oldx[start:end]+newx[nend:];a=stripped.index('def recent_log_lines(');b=stripped.index('def log_ips(',a);stripped=(stripped[:a]+stripped[b:]).replace('import stat\n','',1);self.assertEqual(stripped,oldx)
            with zipfile.ZipFile(io.BytesIO(z.read('v5-main/Cdy/menu.zip'))) as old,zipfile.ZipFile(io.BytesIO(stage6.read('v5-main/Cdy/menu.zip'))) as new:
                self.assertEqual(set(old.namelist()),set(new.namelist()));pw=b'HeyHeyMauDecryptYaAwokawok'
                diff={f for f in old.namelist() if not f.endswith('/') and old.read(f,pwd=pw)!=new.read(f,pwd=pw)};self.assertEqual(diff,{'menu/autoreboot','menu/autobackup','menu/clearlog','menu/clearcache','menu/backup'})
                for f in diff:
                    self.assertEqual(subprocess.run(['bash','-n'],input=new.read(f,pwd=pw),capture_output=True).returncode,0,f)

if __name__=='__main__':unittest.main(verbosity=2)
