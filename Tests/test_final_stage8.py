"""Final audit tests: isolated source/archives, no live VPS, no real API transactions."""
import hashlib, importlib.util, io, json, os, re, shutil, subprocess, tempfile, unittest, zipfile
from pathlib import Path
R=Path(__file__).resolve().parents[1]
BASE=Path('/mnt/data/autoscript-stage1-refined-stage2-stage3-refined-stage4-stage5-stage6-stage7-refined-drive-update.zip')
API=Path(os.environ.get('SELLVPN_ZIP','/mnt/data/api-serversellvpn-refined.zip'))
BOT=Path(os.environ.get('SELLVPN_BOT_REFERENCE','/mnt/data/botvpnv4.zip'))
PASS=b'HeyHeyMauDecryptYaAwokawok'
def load(name, path):
    spec=importlib.util.spec_from_file_location(name,R/path);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m
x=load('x8','Fls/xray-backend.py'); c=load('c8','Modules/config.py'); z8=load('legacy_zip8','Security/legacy-zip.py')
T=(R/'Cfg/config.json').read_text()
class FinalAudit(unittest.TestCase):
    def test_anchor_rotation_unique_and_preserves_customer_rows(self):
        s=x.add_client(T,'vmess','customer','2099-01-01','b1bf7cc7-eae2-41e6-99e0-fd07d424d605')
        a=x.rotate_stock_anchors(s); b=x.rotate_stock_anchors(s)
        self.assertNotEqual(a,b);self.assertEqual(x.accounts(a),x.accounts(s));self.assertNotIn(x.STOCK_DUMMY,a)
        self.assertEqual(x.rotate_stock_anchors(a),a)
    def test_rotated_anchor_shadow_toggle_dynamic(self):
        a=x.prepare_dynamic(x.rotate_stock_anchors(c.shadow(T,T,False)))
        b=c.shadow(a,T,True);self.assertNotIn(x.STOCK_DUMMY,b);x.api_safe(x.parse_config(b))
        self.assertEqual(x.parse_config(c.shadow(b,T,False)),x.parse_config(a))
    def test_new_install_only_rotation_and_private_config(self):
        s=(R/'v5.sh').read_text();self.assertLess(s.index('Modules/info.py" authorize'),s.index('create preinstall'))
        self.assertIn('chown root:www-data /etc/xray/config.json && chmod 640',s)
        self.assertNotIn('bash /etc/ipserver',s);self.assertNotIn('enc menu/*',s)
        self.assertNotIn('api.telegram.org/bot$KEY/sendMessage',s)
        self.assertNotIn('kizaru_asset Cfg/rclone.conf',s)
        self.assertNotIn('secure-template',(R/'update.sh').read_text())
    def test_nginx_no_directory_listing(self):
        self.assertIn('autoindex off;', (R/'Cfg/nginx.conf').read_text())
        self.assertNotIn('autoindex on;', (R/'Cfg/nginx.conf').read_text())
    def test_openvpn_archive_no_private_keys_or_logs(self):
        with zipfile.ZipFile(R/'Vpn/vpn.zip') as z:
            self.assertEqual(set(z.namelist()),{'server/server-tcp.conf','server/server-udp.conf','server/dh2048.pem'})
            self.assertIsNone(z.testzip())
            for n in z.namelist():self.assertNotIn(b'PRIVATE KEY-----',z.read(n))
    @unittest.skipUnless(shutil.which('openssl'),'openssl unavailable')
    def test_real_openssl_per_vps_pki(self):
        s=(R/'Vpn/openvpn').read_text();fn=s[s.index('generate_pki() ('):s.index('function ovpn_install()')]
        dig=[]
        with tempfile.TemporaryDirectory() as d:
            for n in ('a','b'):
                p=Path(d)/n;p.mkdir();r=subprocess.run(['bash','-c',fn+'\ngenerate_pki "$1"','test',str(p)],capture_output=True,timeout=30)
                self.assertEqual(r.returncode,0,r.stderr.decode());dig.append(hashlib.sha256((p/'ca.crt').read_bytes()).hexdigest())
                for f in ('ca.key','server.key'):self.assertEqual((p/f).stat().st_mode&0o777,0o600)
                r=subprocess.run(['openssl','verify','-purpose','sslserver','-CAfile',str(p/'ca.crt'),str(p/'server.crt')],capture_output=True);self.assertEqual(r.returncode,0)
        self.assertNotEqual(*dig)
    def test_legacy_zip_good_extract_only(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d);a=p/'good.zip';out=p/'out';out.mkdir()
            with zipfile.ZipFile(a,'w') as z:z.writestr('backup/xray/config.json','fixture');z.writestr('backup/passwd','fixture')
            z8.extract(a,out);self.assertEqual((out/'backup/passwd').read_text(),'fixture');self.assertEqual((out/'backup/passwd').stat().st_mode&0o777,0o600)
    def test_legacy_zip_rejects_unsafe_entries_before_extraction(self):
        for name in ('backup/../escape','/backup/absolute','unrelated/file','backup/evil\\name','backup/link','backup/duplicate'):
            with self.subTest(name=name),tempfile.TemporaryDirectory() as d:
                p=Path(d);a=p/'bad.zip';out=p/'out';out.mkdir()
                with zipfile.ZipFile(a,'w') as z:
                    z.writestr('backup/good','fixture')
                    i=zipfile.ZipInfo(name)
                    if name.endswith('/link'):i.create_system=3;i.external_attr=0o120777<<16
                    z.writestr(i,'fixture')
                    if name.endswith('/duplicate'):
                        import warnings
                        with warnings.catch_warnings():warnings.simplefilter('ignore');z.writestr(i,'duplicate')
                with self.assertRaises(ValueError):z8.extract(a,out)
                self.assertFalse(list(out.iterdir()))
    def test_restore_and_repairs_are_guarded(self):
        with zipfile.ZipFile(R/'Cdy/menu.zip') as z:
            get=lambda n:z.read('menu/'+n,pwd=PASS).decode()
            self.assertNotIn('restart xray',get('del-tro'));self.assertNotIn('replace_accounts',get('restore'));self.assertIn('legacy-zip.py',get('restore'));self.assertIn('Konfigurasi Telegram lokal',get('backup'))
            self.assertNotIn('raw=$(curl',get('backup'));self.assertNotIn('raw=$(curl',get('restore'))
            self.assertIn('kizaru_fetch xray-release',get('fixxray.sh'));self.assertNotIn('restore_default_config',get('fixxray.sh'))
            self.assertNotIn('rm -rf /etc/systemd/system/xray.service.d',get('fixxray.sh'))
            self.assertNotIn('acme-install.netlify.app',get('fixcert'));self.assertNotIn('acme-install.netlify.app',get('change-domain'))
    @unittest.skipUnless(BASE.is_file(),'Stage7 baseline unavailable')
    def test_menu_main_and_unaffected_features(self):
        with zipfile.ZipFile(BASE) as base,zipfile.ZipFile(io.BytesIO(base.read('v5-main/Cdy/menu.zip'))) as old,zipfile.ZipFile(R/'Cdy/menu.zip') as new:
            self.assertEqual(set(old.namelist()),set(new.namelist()))
            changed={n for n in old.namelist() if not n.endswith('/') and old.read(n,pwd=PASS)!=new.read(n,pwd=PASS)}
            self.assertEqual(changed,{'menu/del-tro','menu/backup','menu/restore','menu/change-domain','menu/fixcert','menu/fixxray.sh','menu/m-panel'})
            for n in ('Cfg/config.json','Cfg/xray.conf','Cfg/haproxy.cfg','Fls/sshd','Fls/bbr.sh','Fls/xray-quota.service','Modules/account-api.py','Modules/resource.py','Security/sellvpn-drive.conf','Security/upstream.sha256','Bot/kyt.zip','Modules/sellvpn-install.py'):
                self.assertEqual((R/n).read_bytes(),base.read('v5-main/'+n),n)
    def test_api_pair_and_bot_unchanged(self):
        self.assertTrue(API.is_file());self.assertTrue(BOT.is_file());self.assertEqual(hashlib.sha256(API.read_bytes()).hexdigest(),'d385743580782d0b9025803363e9b2d6879d5e70cf28a1d0b70950bd7b5b6024');self.assertEqual(hashlib.sha256(BOT.read_bytes()).hexdigest(),'ef58f768b86e6f1a22ad4ad47ecf88eb39e5f1f1640ee9f4fb6de2721ce84295')
        self.assertIn('12JM5LGJi7vC_IV2lNK2aB1JIWrHzMPBy',(R/'Security/sellvpn-drive.conf').read_text())
    def test_all_menu_bot_source_syntax(self):
        for path in ('Cdy/menu.zip','Bot/bot.zip','Bot/kyt.zip'):
            with zipfile.ZipFile(R/path) as z:
                for n in z.namelist():
                    if n.endswith('/'):continue
                    b=z.read(n,pwd=PASS if path.startswith('Cdy') else None)
                    if b.startswith((b'#!/bin/bash',b'#!/bin/sh',b'#!/usr/bin/bash',b'#!/usr/bin/env bash')):
                        self.assertEqual(subprocess.run(['bash','-n'],input=b,capture_output=True).returncode,0,n)
                    if n.endswith('.py'):compile(b,n,'exec')
    def test_public_configs_no_embedded_backup_credentials(self):
        self.assertEqual([s for s in (R/'Cfg/backupbot.conf').read_text().splitlines() if not s.startswith('#')],['BOT_TOKEN=','CHAT_ID='])
        self.assertNotIn('refresh_token',(R/'Cfg/rclone.conf').read_text())
        for n in ('v5.sh','Fls/cf.sh','Bot/bot/bot/bot-cf'):
            self.assertNotRegex((R/n).read_text(),r'\b\d{8,12}:[A-Za-z0-9_-]{25,}\b')
if __name__=='__main__':unittest.main()
