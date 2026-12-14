"""Stage 5 isolated tests. No live services, firewall or kernel mutation."""
import importlib.util
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch, Mock
import zipfile
ROOT=Path(__file__).resolve().parents[1]
BASE=Path('/mnt/data/autoscript-stage1-refined-stage2-stage3-refined-stage4-github.zip')
def load(name):
    spec=importlib.util.spec_from_file_location(name,ROOT/'Modules'/f'{name}.py')
    module=importlib.util.module_from_spec(spec); spec.loader.exec_module(module); return module
n=load('network'); c=load('config')

class NetworkTests(unittest.TestCase):
    def test_cleanup_legacy_only(self):
        old='net.core.rmem_default = 67108864\nnet.ipv4.tcp_syncookies = 0\nnet.ipv6.conf.all.disable_ipv6 = 1\nnet.ipv4.ip_forward=1\nvm.swappiness = 1\n'
        new, removed=n.legacy_cleanup(old)
        self.assertIn('# KIZARU stage5 retired: net.core.rmem_default',new)
        self.assertIn('net.ipv4.tcp_syncookies = 1',new)
        for line in old.splitlines()[2:]: self.assertIn(line,new)
        self.assertEqual(removed,['net.core.rmem_default']); self.assertEqual(n.legacy_cleanup(new),(new,[]))
    def test_custom_override_preserved(self):
        old='net.core.rmem_max=67108864\nnet.core.rmem_max=8388608 # admin\nnet.ipv4.tcp_syncookies=2\n'
        self.assertEqual(n.legacy_cleanup(old),(old,[]))
    def test_legacy_duplicates_retired(self):
        old='net.ipv4.tcp_max_syn_backlog=30000\nnet.ipv4.tcp_max_syn_backlog = 262144\n'
        new,removed=n.legacy_cleanup(old)
        self.assertEqual(list(n.assignments(new)),[]);self.assertEqual(removed,['net.ipv4.tcp_max_syn_backlog'])
    @unittest.skipUnless(BASE.exists(),'Previous ZIP not mounted')
    def test_templates_match_transform_and_ports(self):
        with zipfile.ZipFile(BASE) as z:
            for name in ('nginx.conf','xray.conf','haproxy.cfg'):
                old=z.read('v5-main/Cfg/'+name).decode(); new=(ROOT/'Cfg'/name).read_text()
                self.assertEqual(n.proxy_transform(old,name),new)
                self.assertEqual(n.proxy_transform(new,name),new)
                # all listen/bind lines and proxy upstreams unchanged
                pat=r'(?m)^\s*(?:listen\s+\d|bind |(?:proxy|grpc)_pass )[^\n]+'
                self.assertEqual(re.findall(pat,old),re.findall(pat,new))
    @unittest.skipUnless(BASE.exists(),'Previous ZIP not mounted')
    def test_old_disabled_module_transform(self):
        with zipfile.ZipFile(BASE) as z: old=z.read('v5-main/Cfg/xray.conf').decode()
        old_off=c.nginx_optional(c.nginx_optional(old,'openvpn',False),'shadowsocks',False)
        new_off=n.proxy_transform(old_off,'xray.conf')
        new=(ROOT/'Cfg/xray.conf').read_text()
        self.assertEqual(c.nginx_optional(c.nginx_optional(new_off,'openvpn',True),'shadowsocks',True),new)
        self.assertNotIn('86400000m',new_off);self.assertEqual(new_off.count('return 503; # module-off'),2)
    def test_custom_proxy_timeout_refused(self):
        with self.assertRaises(ValueError): n.proxy_transform('client_header_timeout 86400000m;\nproxy_read_timeout 120s;\n','xray.conf')
    def test_other_custom_settings_retained(self):
        text='client_header_buffer_size 4k;\ncustom_directive yes;\n'
        self.assertEqual(n.proxy_transform(text,'nginx.conf'),text)
    @unittest.skipUnless(os.geteuid()==0,'root-owned file fixture')
    def test_transaction_success_and_noop(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'cfg';p.write_text('old');p.chmod(0o640)
            with patch.object(n,'run',return_value=Mock(stdout='fixture\n')) as run:
                n.transaction({str(p):('old','new')},lambda:None,lambda:None,lambda:None,'network-proxy')
                self.assertEqual(p.read_text(),'new'); self.assertEqual(p.stat().st_mode&0o777,0o640)
                n.transaction({},lambda:None,lambda:None,lambda:None,'network-proxy'); self.assertEqual(run.call_count,1)
    @unittest.skipUnless(os.geteuid()==0,'root-owned file fixture')
    def test_transaction_validation_failure(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'cfg';p.write_text('old'); a=Mock(); r=Mock()
            with patch.object(n,'run',return_value=Mock(stdout='fixture\n')):
                with self.assertRaises(ValueError): n.transaction({str(p):('old','new')},Mock(side_effect=ValueError('bad config')),a,r,'network-proxy')
            self.assertEqual(p.read_text(),'old'); a.assert_not_called();r.assert_not_called()
    @unittest.skipUnless(os.geteuid()==0,'root-owned file fixture')
    def test_transaction_reload_failure(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'cfg';p.write_text('old');q=Path(d)/'new.pem';r=Mock()
            with patch.object(n,'run',return_value=Mock(stdout='fixture\n')):
                with self.assertRaises(ValueError): n.transaction({str(p):('old','new'),str(q):(None,'pem')},lambda:None,Mock(side_effect=ValueError('reload')),r,'network-proxy')
            self.assertEqual(p.read_text(),'old');self.assertFalse(q.exists());r.assert_called_once()
    @unittest.skipUnless(os.geteuid()==0,'root-owned file fixture')
    def test_reject_symlink_and_concurrent_edit(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'cfg';p.write_text('actual');q=Path(d)/'symlink';q.symlink_to(p)
            with self.assertRaises(ValueError):n.read_file(q)
            with patch.object(n,'run') as run:
                with self.assertRaises(ValueError):n.transaction({str(p):('old','new')},lambda:None,lambda:None,lambda:None,'network-proxy')
                run.assert_not_called()
    def test_kernel_supported_and_fallback(self):
        for alg in ('reno cubic bbr','reno cubic'):
            def get(k): return alg if k.endswith('available_congestion_control') else '1'
            with patch.object(n,'get_sys',side_effect=get),patch.object(n.os,'access',return_value=True):
                values=n.kernel_profile(); self.assertEqual(values['net.ipv4.tcp_syncookies'],'1');self.assertEqual('net.ipv4.tcp_congestion_control' in values,'bbr' in alg)
        with patch.object(n,'get_sys',return_value='bbr'),patch.object(n.os,'access',return_value=False):self.assertEqual(n.kernel_profile(),{})
    def test_proxy_reload_active_only_and_recovery(self):
        def runner(*args,**kw): return Mock(returncode=0 if args[-1]=='nginx' else 1)
        with patch.object(n,'run',side_effect=runner) as r:
            active=n.active_units();self.assertEqual(active,['nginx']);n.apply_proxies(active);self.assertIn(('systemctl','reload','nginx'),[x.args for x in r.call_args_list]);self.assertNotIn(('systemctl','reload','haproxy'),[x.args for x in r.call_args_list])
        with patch.object(n,'run',return_value=Mock(returncode=1)) as r:
            n.apply_proxies(['nginx'],True);self.assertIn(('systemctl','start','nginx'),[x.args for x in r.call_args_list])
    def test_firewall_idempotent_and_managed(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d); db=p/'rules';trace=p/'trace';db.touch(); trace.touch()
            scripts={'systemctl':'#!/bin/bash\n[[ "$MANAGED" == 1 ]]\n','ufw':'#!/bin/bash\necho "Status: inactive"\n','iptables':'''#!/bin/bash
if [[ $3 == -C ]]; then grep -Fxq -- "${*:4}" "$RULES"; elif [[ $3 == -A ]]; then printf '%s\\n' "${*:4}" >> "$RULES"; else exit 2; fi
''','netfilter-persistent':'#!/bin/bash\necho save >> "$TRACE"\n'}
            for f,s in scripts.items(): (p/f).write_text(s);(p/f).chmod(0o755)
            env=dict(os.environ,PATH=str(p)+':'+os.environ['PATH'],RULES=str(db),TRACE=str(trace),MANAGED='0')
            for _ in range(2):subprocess.run(['bash',str(ROOT/'Modules/firewall.sh'),'legacy-filter'],env=env,check=True,capture_output=True)
            self.assertEqual(len(db.read_text().splitlines()),11)
            env['MANAGED']='1';subprocess.run(['bash',str(ROOT/'Modules/firewall.sh'),'legacy-filter'],env=env,check=True,capture_output=True)
            self.assertEqual(len(db.read_text().splitlines()),11);self.assertEqual(trace.read_text().count('save'),2)
    @unittest.skipUnless(shutil.which('nginx') and shutil.which('openssl') and os.geteuid()==0,'nginx/openssl fixture unavailable')
    def test_nginx_real_syntax_all_profiles(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)
            subprocess.run(['openssl','req','-x509','-newkey','rsa:2048','-nodes','-days','1','-subj','/CN=localhost','-keyout',str(p/'key.pem'),'-out',str(p/'cert.pem')],check=True,capture_output=True)
            base=(ROOT/'Cfg/nginx.conf').read_text().replace('/var/run/nginx.pid',str(p/'nginx.pid')).replace('/var/log/nginx/access.log',str(p/'access.log')).replace('/var/log/nginx/error.log',str(p/'error.log')).replace('/etc/nginx/conf.d/*.conf',str(p/'xray.conf'))
            (p/'nginx.conf').write_text(base)
            x=(ROOT/'Cfg/xray.conf').read_text().replace('/etc/xray/xray.crt',str(p/'cert.pem')).replace('/etc/xray/xray.key',str(p/'key.pem')).replace('server_name xxx','server_name localhost')
            for ss in (False,True):
                for ovpn in (False,True):
                    (p/'xray.conf').write_text(c.nginx_optional(c.nginx_optional(x,'shadowsocks',ss),'openvpn',ovpn))
                    r=subprocess.run(['nginx','-t','-c',str(p/'nginx.conf'),'-p',d],capture_output=True,text=True);self.assertEqual(r.returncode,0,r.stderr)
    @unittest.skipUnless(BASE.exists(),'Previous ZIP not mounted')
    def test_unchanged_account_api_and_menu(self):
        import io
        stage5=Path('/mnt/data/autoscript-stage1-refined-stage2-stage3-refined-stage4-stage5-github.zip')
        # Historical stage5 assertion applies to that archived build. Stage6 intentionally changes
        # bounded log reading, quota unit scheduling and five resource menu scripts.
        with zipfile.ZipFile(BASE) as z:
            for path in ('Cfg/config.json','Fls/ssh-sessions.py','Fls/ws','Fls/sshd'):
                self.assertEqual((ROOT/path).read_bytes(),z.read('v5-main/'+path))
            if stage5.is_file():
                with zipfile.ZipFile(stage5) as last:
                    for path in ('Fls/xray-backend.py','Fls/xray-quota.service'):
                        self.assertEqual(last.read('v5-main/'+path),z.read('v5-main/'+path))
                    with zipfile.ZipFile(io.BytesIO(z.read('v5-main/Cdy/menu.zip'))) as old,zipfile.ZipFile(io.BytesIO(last.read('v5-main/Cdy/menu.zip'))) as new:
                        self.assertEqual(set(old.namelist()),set(new.namelist()))
                        pw=b'HeyHeyMauDecryptYaAwokawok'
                        diff={f for f in old.namelist() if not f.endswith('/') and old.read(f,pwd=pw)!=new.read(f,pwd=pw)}
                        self.assertEqual(diff,{'menu/fixhap','menu/reset'})
            else:
                with zipfile.ZipFile(io.BytesIO(z.read('v5-main/Cdy/menu.zip'))) as old,zipfile.ZipFile(ROOT/'Cdy/menu.zip') as new:
                    self.assertEqual(set(old.namelist()),set(new.namelist()))
                    pw=b'HeyHeyMauDecryptYaAwokawok'
                    diff={f for f in old.namelist() if not f.endswith('/') and old.read(f,pwd=pw)!=new.read(f,pwd=pw)}
                    self.assertEqual(diff,{'menu/fixhap','menu/reset','menu/autoreboot','menu/autobackup','menu/clearlog','menu/clearcache','menu/backup'})
if __name__=='__main__': unittest.main(verbosity=2)
