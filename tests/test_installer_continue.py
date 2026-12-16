"""Installer continuation regression. Never execute production commands or write outside temp."""
import pathlib,subprocess,tempfile,unittest
ROOT=pathlib.Path(__file__).resolve().parents[1]
SOURCE=(ROOT/'v5.sh').read_text()
HEAD=SOURCE[SOURCE.index('declare -A INSTALL_STATUS'):SOURCE.index('if [[ $EUID -ne 0 ]]; then fatal_install')]
left=HEAD.index('if [[ $EUID == 0 ]]');right=HEAD.index('install_note()',left)
HEAD=HEAD[:left]+HEAD[right:]
FLOW=SOURCE[SOURCE.index('function instal(){'):SOURCE.index('\ninstal\nexit $?')]
class InstallContinue(unittest.TestCase):
    def run_mock(self,body):
        with tempfile.TemporaryDirectory() as d:
            log=pathlib.Path(d)/'report'
            p=subprocess.run(['bash','-c',HEAD+'\nINSTALL_REPORT="$1"\n'+body,'_',str(log)],capture_output=True,text=True)
            return p,log.read_text() if log.exists() else ''
    def test_failure_later_steps_continue(self):
        p,log=self.run_mock('''
        bad(){ return 17; }
        good(){ echo LATER_RAN; }
        run_step A bad
        run_after B A good
        run_step C good
        INSTALL_FINISHED=1
        exit 1
        ''')
        self.assertEqual(p.returncode,1);self.assertIn('GAGAL | A',log);self.assertIn('DILEWATI | B',log);self.assertIn('OK | C',log);self.assertIn('LATER_RAN',p.stdout)
        self.assertIn('tidak reboot otomatis',log)
    def test_unchecked_internal_failure(self):
        p,log=self.run_mock('''
        fail_inside(){ false; echo CONTINUED; }
        run_step A fail_inside
        INSTALL_FINISHED=1
        exit 1
        ''')
        self.assertIn('CONTINUED',p.stdout);self.assertIn('GAGAL | A',log)
    def test_package_fallback(self):
        p,log=self.run_mock('''
        apt-get(){ [[ "$*" == "install -y good" || "$*" == "install -y later" ]]; }
        run_step Packages install_packages good missing later
        run_step Next true
        INSTALL_FINISHED=1
        exit 1
        ''')
        self.assertIn('Paket gagal: missing',log);self.assertIn('GAGAL | Packages',log);self.assertIn('OK | Next',log)
    def test_preflight_reason_persisted(self):
        p,log=self.run_mock('fatal_install "Instalasi lama terdeteksi"')
        self.assertEqual(p.returncode,1);self.assertIn('Instalasi lama terdeteksi',log);self.assertIn('RINGKASAN',log)
    def test_success_exit(self):
        p,log=self.run_mock('run_step A true; INSTALL_FINISHED=1; exit 0')
        self.assertEqual(p.returncode,0);self.assertIn('INSTALASI SELESAI',log)
    def test_mock_full_flow_ssl_failure_no_reboot(self):
        # Redirect absolute helper names to pure mock commands; no systemctl, firewall, account changes.
        f=FLOW.replace('/usr/local/sbin/xray-log-maintenance','stub_log').replace('/usr/local/sbin/autoscript-check-os','stub_check')
        names='prepare_xray_dirs first_setup make_folder_xray pasang_domain nginx_install base_package install_xray install_proxy ssh ins_SSHD ins_dropbear ins_vnstat ins_backup install_firewall_rules ins_swab ins_Fail2ban install_geo ins_epro menu profile start_unit core_limit stub_log stub_check tune_sysctl set_server_hostname systemctl'
        stubs='\n'.join(n+'(){ echo "MOCK '+n+'"; }' for n in names.split())
        p,log=self.run_mock(stubs+'''
        pasang_ssl(){ return 7; }
        schedule_reboot(){ echo BAD_REBOOT; }
        restart_system(){ echo BAD_NOTIF; }
        '''+f+'\ninstal\nexit $?')
        self.assertEqual(p.returncode,1);self.assertIn('GAGAL | SSL',log)
        self.assertIn('DILEWATI | Konfigurasi proxy',log);self.assertIn('OK | Menu autoscript',log)
        self.assertIn('OK | OpenSSH',log);self.assertIn('OK | Service Xray',log)
        self.assertNotIn('BAD_REBOOT',p.stdout);self.assertNotIn('BAD_NOTIF',p.stdout)
        self.assertIn('DILEWATI | Jadwal reboot bawaan',log)
if __name__=='__main__':unittest.main()
