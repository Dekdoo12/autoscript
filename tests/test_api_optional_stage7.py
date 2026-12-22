import hashlib, json, pathlib, subprocess, unittest, zipfile
ROOT=pathlib.Path(__file__).resolve().parents[1]
class ApiOptionalStage7(unittest.TestCase):
    def test_bundle_and_checksum(self):
        p=ROOT/'Optional/api-source.zip'
        text=(ROOT/'Optional/api.sh').read_text()
        self.assertIn('API_SOURCE_SHA='+hashlib.sha256(p.read_bytes()).hexdigest(),text)
        self.assertNotIn('drive.google.com',text)
        with zipfile.ZipFile(p) as z:
            self.assertIsNone(z.testzip())
            self.assertEqual(z.read('VERSION'),b'1.6.1\n')
            self.assertIn('express',json.loads(z.read('package.json'))['dependencies'])
            self.assertIn(b'Idempotency-Key',z.read('api.js'))
            for f in ('account_bridge.py','transaction_bridge.py','account_maintenance.py','reseller_ctl.py'):
                compile(z.read(f),f,'exec')
    def test_menu_exact_and_optional_only(self):
        with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as z:
            for a,b in [('api.sh','optional-lib/api.sh'),('common.sh','optional-lib/common.sh'),('optional-features','optional-features')]:
                self.assertEqual((ROOT/'Optional'/a).read_bytes(),z.read('menu/'+b,pwd=b'HeyHeyMauDecryptYaAwokawok'))
        for f in ('v5.sh','update.sh'):
            text=(ROOT/f).read_text()
            self.assertNotIn('api-source.zip',text)
            self.assertNotIn('install_api',text)
        self.assertIn('5.) Update API',(ROOT/'Optional/optional-features').read_text())
    def test_deploy_mock(self):
        subprocess.run(['bash',str(ROOT/'tests/test_api_optional_stage7.sh')],check=True,capture_output=True)
if __name__=='__main__': unittest.main()
