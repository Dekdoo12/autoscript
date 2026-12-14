"""Selective rollback constraints; never run installer against live system."""
from pathlib import Path
import importlib.util, subprocess, tempfile, unittest, zipfile
R=Path(__file__).resolve().parents[1]
S=(R/'v5.sh').read_text()
class SelectiveRollback(unittest.TestCase):
    def test_no_stage7_runtime(self):
        for p in ('info.py','net-client.sh','account-api.py','bot-sync.py','sellvpn-install.py'):
            self.assertFalse((R/'Modules'/p).exists())
        for needle in ('kizaru-info','kizaru-account-api','kizaru-bot-sync'):
            self.assertNotIn(needle,S)
        with zipfile.ZipFile(R/'Cdy/menu.zip') as z:
            self.assertEqual(sum(not i.is_dir() for i in z.infolist()),114)
            for i in z.infolist():
                if not i.is_dir():
                    b=z.read(i,pwd=b'HeyHeyMauDecryptYaAwokawok')
                    self.assertNotIn(b'Modules/net-client.sh',b,i.filename)
    def test_backup_optional_and_no_early_prefetch(self):
        head=S.split('export DEBIAN_FRONTEND=noninteractive',1)[0]
        self.assertIn('KIZARU_PREINSTALL_BACKUP:-0',head)
        self.assertNotIn('kizaru_fetch xray-release',head)
        self.assertNotIn('kizaru_git_source wondershaper',S)
        self.assertIn('sha256sum --strict --quiet',head)
    def test_order_and_minimum_dependency(self):
        body=S.split('function instal(){',1)[1]
        self.assertLess(body.index('base_package ||'),body.index('make_folder_xray ||'))
        self.assertLess(body.index('pasang_ssl ||'),body.index('make_folder_xray ||'))
        self.assertNotIn('python3-full',S)
        self.assertIn('python3 python3-grpcio',S)
        self.assertIn('/usr/bin/python3 -c',S)
        self.assertIn('kizaru-install.XXXXXXXX.log',S)
    def test_no_legacy_service_activation(self):
        text=(R/'Modules/service-manager').read_text()
        self.assertIn('[[ $m == api || $m == telegram ]]',text)
        self.assertIn('1N6iGa4XC_yk-81oEih9ujj2lYFU2XNpL',text)
        self.assertNotIn('12JM5LGJi7vC_IV2lNK2aB1JIWrHzMPBy',text)
    def test_retain_stage8_template_rotation(self):
        spec=importlib.util.spec_from_file_location('backend_rollback',R/'Fls/xray-backend.py')
        m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
        old=(R/'Cfg/config.json').read_text();new=m.rotate_stock_anchors(old)
        self.assertNotEqual(old,new);self.assertEqual(m.accounts(old),m.accounts(new))
        m.api_safe(m.parse_config(m.prepare_dynamic(new)))
    def test_ssl_failure_restores_active_proxy_mock(self):
        f=S.split('function pasang_ssl() {',1)[1].split('function make_folder_xray()',1)[0]
        self.assertIn('systemctl start nginx',f);self.assertIn('systemctl start haproxy',f)
        self.assertIn('SSL gagal;',f)
    def test_updater_rejects_partial_and_downgrade(self):
        t=(R/'update.sh').read_text();self.assertIn('downgrade otomatis tidak didukung',t);self.assertIn('Instalasi belum lengkap',t)
