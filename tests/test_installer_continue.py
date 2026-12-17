"""Installer continuation regression. Never execute production commands or write outside temp."""
import pathlib,subprocess,tempfile,unittest
ROOT=pathlib.Path(__file__).resolve().parents[1]
SOURCE=(ROOT/'v5.sh').read_text()
HEAD=SOURCE[SOURCE.index('declare -A INSTALL_STATUS'):SOURCE.index('if [[ $EUID -ne 0 ]]; then fatal_install')]
left=HEAD.index('if [[ $EUID == 0 ]]');right=HEAD.index('install_note()',left)
HEAD=HEAD[:left]+HEAD[right:]
XRAY_FLOW=SOURCE[SOURCE.index('start_xray_install() {'):SOURCE.index('check_menu_archive() {')]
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
        f=XRAY_FLOW+FLOW.replace('/usr/local/sbin/xray-log-maintenance','stub_log').replace('/usr/local/sbin/autoscript-check-os','stub_check')
        names='prepare_xray_dirs first_setup make_folder_xray pasang_domain nginx_install base_package install_xray install_proxy ssh ins_SSHD ins_dropbear ins_vnstat ins_backup install_firewall_rules ins_swab ins_Fail2ban install_geo ins_epro menu profile start_unit core_limit verify_core_quota repair_xray_install stub_log stub_check tune_sysctl set_server_hostname systemctl'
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
    def xray_case(self,core,start,repair,menu=0,notif=0):
        f=XRAY_FLOW+FLOW.replace('/usr/local/sbin/xray-log-maintenance','stub_log').replace('/usr/local/sbin/autoscript-check-os','stub_check')
        names='prepare_xray_dirs first_setup make_folder_xray pasang_domain nginx_install base_package pasang_ssl install_proxy ssh ins_SSHD ins_dropbear ins_vnstat ins_backup install_firewall_rules ins_swab ins_Fail2ban install_geo ins_epro profile core_limit verify_core_quota stub_log stub_check tune_sysctl set_server_hostname systemctl schedule_reboot restart_system'
        stubs='\n'.join(n+'(){ echo "MOCK '+n+'"; }' for n in names.split())
        return self.run_mock(stubs+f"""
        install_xray(){{ return {core}; }}
        menu(){{ return {menu}; }}
        start_unit(){{ if [[ $1 == xray ]]; then return {start}; fi; }}
        repair_xray_install(){{ echo REPAIR_RAN; return {repair}; }}
        restart_system(){{ return {notif}; }}
        """+f+'\ninstal\nexit $?')
    def test_xray_core_failure_recovers_and_installs_limits(self):
        p,log=self.xray_case(1,0,0)
        self.assertEqual(p.returncode,0)
        self.assertIn('DIPULIHKAN | Xray core',log)
        self.assertIn('OK | Service Xray | aktif dan enabled',log)
        self.assertIn('OK | Limit kuota inti',log)
        self.assertIn('OK | Pemeriksaan limit kuota',log)
        self.assertIn('OK | Rotasi log Xray',log)
        self.assertIn('Dipulihkan: 1 | Gagal: 0',log)
    def test_xray_service_failure_recovers(self):
        p,log=self.xray_case(0,1,0)
        self.assertEqual(p.returncode,0);self.assertIn('DIPULIHKAN | Service Xray',log)
        self.assertIn('OK | Limit kuota inti',log)
    def test_xray_repair_fails_still_continues(self):
        p,log=self.xray_case(1,0,1)
        self.assertEqual(p.returncode,1)
        self.assertIn('GAGAL | Pemulihan Xray otomatis',log)
        self.assertIn('DILEWATI | Limit kuota inti',log)
        self.assertIn('DILEWATI | Rotasi log Xray',log)
        self.assertIn('OK | Service Nginx',log)
        self.assertNotIn('MOCK schedule_reboot',p.stdout)
    def test_healthy_xray_no_repair(self):
        p,log=self.xray_case(0,0,0)
        self.assertEqual(p.returncode,0);self.assertNotIn('REPAIR_RAN',p.stdout)
    def test_repair_requires_real_postconditions_and_no_reset(self):
        fn=SOURCE[SOURCE.index('repair_xray_install() {'):SOURCE.index('start_xray_install() {')]
        for mode,expect in [('ok',0),('bad_version',1),('bad_config',1),('inactive',1),('disabled',1),('repair_failed',1)]:
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as d:
                root=pathlib.Path(d)
                conf=root/'config.json';conf.write_text('{"inbounds":[]}')
                repair=root/'fixxray.sh'
                repair.write_text('#!/bin/bash\n[[ ! -t 0 ]] && [[ $MODE != repair_failed ]]\n');repair.chmod(0o755)
                binary=root/'xray'
                binary.write_text('#!/bin/bash\nif [[ $MODE == bad_version ]]; then echo "Xray 99.0 x"; else echo "Xray 1.8.24 x"; fi\n');binary.chmod(0o755)
                script=fn.replace('/usr/local/sbin/fixxray.sh',str(repair)).replace('/usr/local/bin/xray',str(binary)).replace('/etc/xray/config.json',str(conf)).replace('/etc/systemd/system/runn.service',str(root/'runn.service'))
                script+="""
                export MODE="$1"
                repo_get(){ [[ $1 == Fls/runn.service ]] && printf unit >"$2"; }
                runuser(){ [[ $MODE != bad_config ]]; }
                systemctl(){ case $1 in is-active) [[ $MODE != inactive ]];; is-enabled) [[ $MODE != disabled ]];; *) return 1;; esac; }
                repair_xray_install
                """
                p=subprocess.run(['bash','-c',script,'_',mode],capture_output=True,text=True)
                self.assertEqual(p.returncode,expect,p.stderr)
                self.assertEqual(conf.read_text(),'{"inbounds":[]}')
    def test_php_fallback_keeps_no_recommends(self):
        p,log=self.run_mock("""
        apt-get(){
            [[ $1 == install && $2 == -y && $3 == --no-install-recommends ]] || exit 99
            [[ $# == 4 ]]
        }
        run_step PHP install_packages --no-install-recommends php-fpm php-cli php-mysql
        INSTALL_FINISHED=1
        exit 0
        """)
        self.assertEqual(p.returncode,0);self.assertIn('OK | PHP',log)
        base=SOURCE[SOURCE.index('function base_package()'):SOURCE.index('valid_domain()')]
        self.assertNotRegex(base,r'(?m)^\s+.*\sphp(?:\s|$)')
        self.assertIn('install_packages --no-install-recommends php-fpm php-cli php-mysql',base)
    def test_notification_outcomes(self):
        fn=SOURCE[SOURCE.index('restart_system() {'):SOURCE.index('function pasang_ssl()')]
        for mode,expect in [('empty',2),('load_fail',1),('ok',0),('api_error',1),('invalid_json',1),('network',1)]:
            with self.subTest(mode=mode):
                script=fn+"""
                MODE="$1"
                KEY=mock; CHATID=-1001; BOTKEY_LOAD_OK=1
                URL=https://example.invalid/telegram
                ipsaya=192.0.2.10; domain=test.example; TIME=17-Dec
                Password=SHOULD_NOT_SEND; Username=SHOULD_NOT_SEND
                [[ $MODE != empty ]] || KEY=
                [[ $MODE != load_fail ]] || BOTKEY_LOAD_OK=0
                wget(){ echo '192.0.2.10 testuser 2030-01-01'; }
                curl(){
                    [[ $MODE != empty && $MODE != load_fail ]] || exit 99
                    [[ "$*" == *--data-urlencode* && "$*" != *SHOULD_NOT_SEND* ]] || exit 99
                    case $MODE in
                        ok) echo '{"ok":true}';;
                        api_error) echo '{"ok":false,"error_code":400}';;
                        invalid_json) echo bad;;
                        network) return 28;;
                    esac
                }
                restart_system
                """
                p=subprocess.run(['bash','-c',script,'_',mode],capture_output=True,text=True)
                self.assertEqual(p.returncode,expect,p.stderr)
    def test_unconfigured_notification_is_not_install_error(self):
        p,log=self.xray_case(0,0,0,notif=2)
        self.assertEqual(p.returncode,0)
        self.assertIn('INFO | Notifikasi instalasi',log)
        self.assertIn('Peringatan: 0',log)
    def test_notification_failure_only_warning(self):
        p,log=self.xray_case(0,0,0,notif=1)
        self.assertEqual(p.returncode,0)
        self.assertIn('PERINGATAN | Notifikasi instalasi',log)
    def test_missing_menu_no_repair(self):
        p,log=self.xray_case(1,0,0,1)
        self.assertEqual(p.returncode,1);self.assertNotIn('REPAIR_RAN',p.stdout)
        self.assertIn('DILEWATI | Service Xray',log)
if __name__=='__main__':unittest.main()
