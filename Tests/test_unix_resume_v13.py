"""Regression for missing Unix worker in Xray 1.8.24; no host service writes."""
import importlib.util, pathlib, subprocess, tempfile, unittest, os, re
R=pathlib.Path(__file__).resolve().parents[1]
def load(name, file):
    spec=importlib.util.spec_from_file_location(name,R/file); m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m
x=load('v13_backend','Fls/xray-backend.py'); c=load('v13_config','Modules/config.py'); rec=load('v13_rec','Modules/install-recovery.py')
T=(R/'Cfg/config.json').read_text(); S=(R/'v5.sh').read_text()
class UnixResume(unittest.TestCase):
    def test_dokodemo_network_explicit(self):
        d=x.prepare_dynamic(T); i=x.parse_config(d)['inbounds'][0]
        self.assertEqual(i['settings'],{'address':'127.0.0.1','network':'unix'})
        self.assertEqual(i['listen'],x.SOCKET_LISTEN);self.assertNotIn('port',i)
        self.assertEqual(x.prepare_dynamic(d),d)
    def test_migrate_previous_missing_network_preserving_accounts(self):
        d=x.add_client(x.prepare_dynamic(T),'vmess','alice','2099-01-01','4b913b4e-2e72-48e9-b413-2c51f124a2cc')
        old=d.replace(', "network": "unix"','',1)
        with self.assertRaises(ValueError): x.api_safe(x.parse_config(old))
        self.assertEqual(x.prepare_dynamic(old),d)
        self.assertEqual(x.accounts(old),x.accounts(d))
    def test_refuse_arbitrary_network(self):
        d=x.prepare_dynamic(T)
        for n in ('tcp','udp','tcp,unix'):
            with self.assertRaises(ValueError):x.prepare_dynamic(d.replace('"network": "unix"','"network": "'+n+'"',1))
    def test_recovery_accepts_exact_previous_partial(self):
        d=x.prepare_dynamic(x.rotate_stock_anchors(c.shadow(T,T,False)))
        with tempfile.TemporaryDirectory() as root:
            p=pathlib.Path(root)/'config.json'
            p.write_text(d.replace(', "network": "unix"','',1)); self.assertTrue(rec.matches(p))
            p.write_text(d.replace('"network": "unix"','"network": "tcp"',1));self.assertRaises(ValueError,rec.matches,p)
    def test_resume_skips_early_steps_and_propagates_failure(self):
        body='function instal(){'+S.split('function instal(){',1)[1].split('\ninstal\n',1)[0]
        body=body.replace('/usr/local/sbin/kizaru-xray','mock_xray').replace('install -m 600 /dev/null "$INSTALL_STATE/complete"','mock_complete').replace('rm -f "$INSTALL_STATE/in-progress"','true')
        skipped=['first_setup','pasang_domain','base_package','nginx_install','fetch_core_assets','pasang_ssl','make_folder_xray','install_xray']
        steps=['resume_xray','ssh','ins_SSHD','ins_dropbear','ins_vnstat','ins_backup','ins_swab','ins_Fail2ban','ins_epro','install_quota','ins_restart','menu','profile','enable_services','mock_xray','mock_complete','restart_system']
        pre='RESUME_XRAY=1\nprint_error(){ :; };\n'+''.join(f'{n}(){{ echo STEP:{n}; [[ $FAIL != {n} ]]; }}\n' for n in skipped+steps)
        for fail in ['resume_xray','ins_SSHD','']:
            r=subprocess.run(['bash','-c',pre+body+'\ninstal'],env={**os.environ,'FAIL':fail},text=True,capture_output=True)
            self.assertEqual([l[5:] for l in r.stdout.splitlines() if l.startswith('STEP:')],steps[:steps.index(fail)+1] if fail else steps,r.stderr)
            self.assertEqual(r.returncode,1 if fail else 0)
    def test_resume_guard(self):
        h=S.split('source "$V5_ROOT/Security/upstream-auto.sh"',1)[0]; self.assertIn('"$INSTALL_STATE/in-progress"',h); self.assertIn('cmp -s "$INSTALL_STATE/config.sha256"',h);self.assertIn('Modules/install-recovery.py',h)
        f=S.split('function resume_xray()',1)[1].split('function install_xray()',1)[0]
        self.assertIn('kizaru_ssl_valid',f);self.assertIn('nginx -t && haproxy -c',f);self.assertIn('kizaru_repair_private_api && kizaru_xray_start',f)
if __name__=='__main__':unittest.main()
