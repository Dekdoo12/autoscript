"""Installer functions and failure paths tested in temporary directories; no real VPS writes."""
import os, subprocess, tempfile, pathlib, unittest, zipfile, io, socket, shutil
R=pathlib.Path(__file__).resolve().parents[1]
S=(R/'v5.sh').read_text()
H=(R/'Modules/xray-start.sh').read_text()
class RecoveryTests(unittest.TestCase):
    def shell(self, code, **env):
        return subprocess.run(['bash','-c',code],text=True,capture_output=True,timeout=15,env={**os.environ,**env})
    def test_guard_allows_header_only_and_refuses_accounts(self):
        with tempfile.TemporaryDirectory() as d:
            d=pathlib.Path(d); (d/'etc/ssh').mkdir(parents=True); (d/'etc/xray').mkdir(); (d/'usr/local/sbin').mkdir(parents=True); (d/'var/lib').mkdir(parents=True)
            guard=S.split('# Never reinitialize existing accounts',1)[1].split('source "$V5_ROOT/Security/upstream-auto.sh"',1)[0]
            guard=guard[guard.index('INSTALL_STATE='):].replace('/var/lib/kizaru-install',str(d/'var/lib/kizaru-install')).replace('/usr/local/sbin/menu',str(d/'usr/local/sbin/menu')).replace('/etc/',str(d/'etc')+'/')
            f=d/'etc/ssh/.ssh.db'; f.write_text('& plughin Account\n')
            prefix='systemctl(){ return 1; }\n'
            self.assertEqual(self.shell(prefix+guard).returncode,0)
            f.write_text('& plughin Account\nalice 2030-01-01\n')
            self.assertNotEqual(self.shell(prefix+guard).returncode,0)
            self.assertIn('alice',f.read_text())
            f.write_text('& plughin Account\n')
            c=d/'etc/xray/config.json';c.write_text('{}')
            self.assertNotEqual(self.shell(prefix+guard).returncode,0)
            state=d/'var/lib/kizaru-install/config.sha256';state.write_bytes(subprocess.check_output(['sha256sum',str(c)]))
            self.assertEqual(self.shell(prefix+guard).returncode,0)
            c.write_text('{"different":true}')
            self.assertNotEqual(self.shell(prefix+guard).returncode,0)
            c.write_text('{}');(d/'var/lib/kizaru-install/complete').touch()
            self.assertNotEqual(self.shell(prefix+guard).returncode,0)
    def test_no_destructive_db_initialization(self):
        f=S.split('function make_folder_xray()',1)[1].split('function fetch_core_assets()',1)[0]
        self.assertNotIn('rm -',f);self.assertIn('cmp -s',f)
    def test_package_simulation_is_gate(self):
        f='function base_package()'+S.split('function base_package()',1)[1].split('function pasang_domain()',1)[0]
        f=f.replace('/usr/bin/python3','mockpython')
        pre='print_install(){ :; }; print_success(){ :; }; mockpython(){ :; }; apt-get(){ echo "APT:$*"; [[ $1 != -s ]]; };\n'
        r=self.shell(pre+f+'\nbase_package')
        self.assertNotEqual(r.returncode,0);self.assertIn('APT:-s install',r.stdout);self.assertNotIn('APT:install -y',r.stdout)
    def test_optional_package_failure_does_not_abort(self):
        f='function base_package()'+S.split('function base_package()',1)[1].split('function pasang_domain()',1)[0]
        f=f.replace('/usr/bin/python3','mockpython')
        pre='print_install(){ :; }; print_success(){ :; }; mockpython(){ :; }; apt-get(){ [[ $* != *neofetch* ]]; }; bash(){ return 0; }; systemctl(){ [[ $* != *apache2* ]]; }; chronyc(){ :; };\n'
        r=self.shell(pre+f+'\nbase_package')
        self.assertEqual(r.returncode,0,r.stderr);self.assertIn('Opsional dilewati: neofetch',r.stderr)
    @unittest.skipUnless(shutil.which('openssl'),'openssl tidak tersedia')
    def test_certificate_match_expiry_and_key(self):
        with tempfile.TemporaryDirectory() as d:
            p=pathlib.Path(d);cert=p/'cert';key=p/'key';wrong=p/'wrong'
            subprocess.run(['openssl','req','-x509','-newkey','rsa:2048','-nodes','-days','3','-subj','/CN=test.example','-addext','subjectAltName=DNS:test.example','-keyout',str(key),'-out',str(cert)],check=True,capture_output=True)
            subprocess.run(['openssl','genpkey','-algorithm','RSA','-pkeyopt','rsa_keygen_bits:2048','-out',str(wrong)],check=True,capture_output=True)
            f='kizaru_ssl_valid()'+S.split('kizaru_ssl_valid()',1)[1].split('function pasang_ssl()',1)[0]
            for k,host,expect in [(key,'test.example',0),(key,'wrong.example',1),(wrong,'test.example',1),(p/'missing','test.example',1)]:
                r=self.shell(f+f'\nkizaru_ssl_valid "{cert}" "{k}" "{host}"')
                self.assertEqual(r.returncode,expect,r.stderr)
    def test_service_start_fails_before_restart_if_config_invalid(self):
        r=self.shell(H+'\nkizaru_xray_paths(){ echo paths; }; kizaru_xray_test(){ echo test; return 1; }; systemctl(){ echo "BAD $*"; }; kizaru_xray_start')
        self.assertNotEqual(r.returncode,0);self.assertNotIn('BAD',r.stdout)
    def test_service_start_waits_for_readiness(self):
        r=self.shell(H+'\nkizaru_xray_paths(){ echo paths; }; kizaru_xray_test(){ echo test; }; systemctl(){ echo "svc $*"; [[ $1 != reset-failed ]]; }; kizaru_xray_ready(){ echo ready; return 1; }; kizaru_xray_start')
        self.assertNotEqual(r.returncode,0);self.assertIn('svc restart xray',r.stdout);self.assertTrue(r.stdout.rstrip().endswith('ready'))
    def test_readiness_checks_each_listener_and_stats(self):
        with tempfile.TemporaryDirectory() as d:
            p=pathlib.Path(d);conf=p/'config.json';sock=p/'api.sock'
            conf.write_text('{"inbounds":[{"port":10001},{"port":10005},{"listen":"/run/kizaru-xray-api/api.sock,0600"}]}')
            with socket.socket(socket.AF_UNIX) as server:
                server.bind(str(sock))
                # Only shell test target is relocated; production paths remain fixed.
                f=H.replace('/etc/xray/config.json',str(conf)).replace('[[ -S /run/kizaru-xray-api/api.sock ]]',f'[[ -S {sock} ]]').replace('/usr/local/bin/xray','fake_xray')
                pre='systemctl(){ :; }; sleep(){ :; }; journalctl(){ :; }; ss(){ [[ $* != *"$MISS" ]] || return 0; echo listener; }; fake_xray(){ echo stats >&2; return "$RPC"; };\n'
                ok=self.shell(pre+f+'\nkizaru_xray_ready',MISS='9999',RPC='0');self.assertEqual(ok.returncode,0,ok.stderr);self.assertIn('stats',ok.stderr)
                fail=self.shell(pre+f+'\nkizaru_xray_ready',MISS='10005',RPC='0');self.assertNotEqual(fail.returncode,0);self.assertNotIn('stats',fail.stderr)
                fail=self.shell(pre+f+'\nkizaru_xray_ready',MISS='9999',RPC='1');self.assertNotEqual(fail.returncode,0);self.assertIn('stats',fail.stderr)
    def test_fresh_and_fixxray_share_startup_helper(self):
        self.assertIn('kizaru_xray_start || return 1',S)
        self.assertIn('ExecStartPre=/usr/local/bin/xray run -test',S)
        with zipfile.ZipFile(R/'Cdy/menu.zip') as z:
            f=z.read('menu/fixxray.sh',pwd=b'HeyHeyMauDecryptYaAwokawok').decode()
        self.assertIn('Modules/xray-start.sh',f);self.assertIn('if kizaru_xray_start;',f);self.assertIn('checkpoint --locked',f)
        self.assertLess(S.index('install_xray ||'),S.index('install_quota ||'))
    def test_rsyslog_does_not_reject_ubuntu_22(self):
        f=(R/'Fls/setrsyslog.sh').read_text();self.assertNotIn('VERSION_ID',f);self.assertIn('rsyslogd -N1',f);self.assertNotIn('sudo ',f);self.assertIn('10-kizaru-dropbear.conf',f)
    def test_success_after_core_and_api_checks(self):
        body=S.split('function instal(){',1)[1]
        self.assertLess(body.index('enable_services ||'),body.index('dynamic-check ||'));self.assertLess(body.index('dynamic-check ||'),body.index('"$INSTALL_STATE/complete"'));self.assertLess(body.index('"$INSTALL_STATE/complete"'),body.index('INSTALL SUCCESS'))
        self.assertIn('tahap: $INSTALL_STEP',S)
        self.assertIn('Instalasi gagal. Tekan Enter',S)
    def test_ordered_installer_stops_after_failed_step(self):
        body='function instal(){'+S.split('function instal(){',1)[1].split('\ninstal\n',1)[0]
        body=body.replace('/usr/local/sbin/kizaru-xray','mock_xray').replace('install -m 600 /dev/null "$INSTALL_STATE/complete"','mock_complete').replace('rm -f "$INSTALL_STATE/in-progress"','true')
        steps=['first_setup','pasang_domain','base_package','nginx_install','fetch_core_assets','pasang_ssl','make_folder_xray','install_xray','ssh','ins_SSHD','ins_dropbear','ins_vnstat','ins_backup','ins_swab','ins_Fail2ban','ins_epro','install_quota','ins_restart','menu','profile','enable_services','mock_xray','mock_complete','restart_system']
        pre='print_error(){ echo "ERROR:$*"; };\n'+''.join(f'{n}(){{ echo STEP:{n}; [[ $FAIL != {n} ]]; }}\n' for n in steps)
        for step in ['base_package','pasang_ssl','install_xray','ins_Fail2ban','enable_services','mock_xray','']:
            r=self.shell(pre+body+'\ninstal',FAIL=step)
            out=[line[5:] for line in r.stdout.splitlines() if line.startswith('STEP:')]
            expected=steps[:steps.index(step)+1] if step else steps
            self.assertEqual(out,expected,r.stdout+r.stderr)
            self.assertEqual(r.returncode,1 if step else 0)
    def test_recover_only_known_previous_empty_config(self):
        import importlib.util
        spec=importlib.util.spec_from_file_location('rec',R/'Modules/install-recovery.py'); rec=importlib.util.module_from_spec(spec);spec.loader.exec_module(rec)
        x=rec.load('test_x','Fls/xray-backend.py');c=rec.load('test_c','Modules/config.py')
        t=(R/'Cfg/config.json').read_text();d=x.prepare_dynamic(x.rotate_stock_anchors(c.shadow(t,t,False)))
        with tempfile.TemporaryDirectory() as tmp:
            p=pathlib.Path(tmp)/'config.json';p.write_text(d);self.assertTrue(rec.matches(p))
            p.write_text(x.add_client(d,'vmess','alice','2099-01-01','4b913b4e-2e72-48e9-b413-2c51f124a2cc'));self.assertFalse(rec.matches(p))
            p.write_text(d.replace('"bittorrent"','"http"'));self.assertFalse(rec.matches(p))
    def test_geodata_fallback_only_after_verified_bundle(self):
        with tempfile.TemporaryDirectory() as tmp:
            p=pathlib.Path(tmp);z=p/'bundle.zip'
            with zipfile.ZipFile(z,'w') as f:f.writestr('geoip.dat',b'ip');f.writestr('geosite.dat',b'site')
            f='function fetch_core_assets(){'+S.split('function fetch_core_assets(){',1)[1].split('function install_xray()',1)[0]
            mock='kizaru_geo_tag(){ return 1; }; kizaru_fetch(){ [[ $1 == xray-release && $VERIFY == yes ]] && cp "$BUNDLE" "$3"; };\n'
            r=self.shell(mock+f+'\nfetch_core_assets',V5_PREFETCH=str(p),BUNDLE=str(z),VERIFY='yes');self.assertEqual(r.returncode,0,r.stderr);self.assertEqual((p/'geoip').read_bytes(),b'ip');self.assertEqual((p/'geosite').read_bytes(),b'site')
            r=self.shell(mock+f+'\nfetch_core_assets',V5_PREFETCH=str(p),BUNDLE=str(z),VERIFY='no');self.assertNotEqual(r.returncode,0)
    def test_no_previous_stage7_or_port_changes(self):
        prior=pathlib.Path('/mnt/data/autoscript-v5-rollback-stage1-stage7-stage2-6-testing.zip')
        if not prior.is_file(): self.skipTest('baseline not mounted')
        with zipfile.ZipFile(prior) as z:
            for name in ['Cfg/config.json','Cfg/xray.conf','Cfg/haproxy.cfg','Cfg/nginx.conf','Cfg/tun.conf','Cfg/dropbear.conf','Fls/sshd','Fls/xray-backend.py','Bot/kyt.zip','Bot/bot.zip','Modules/service-manager']:
                self.assertEqual((R/name).read_bytes(),z.read('v5-main/'+name),name)
            with zipfile.ZipFile(io.BytesIO(z.read('v5-main/Cdy/menu.zip'))) as old,zipfile.ZipFile(R/'Cdy/menu.zip') as new:
                self.assertEqual(set(old.namelist()),set(new.namelist()));pw=b'HeyHeyMauDecryptYaAwokawok'
                self.assertEqual({n for n in old.namelist() if not n.endswith('/') and old.read(n,pwd=pw)!=new.read(n,pwd=pw)},{'menu/fixxray.sh'})
if __name__=='__main__': unittest.main()
