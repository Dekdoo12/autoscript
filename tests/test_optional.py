import importlib.util,json,re,subprocess,tempfile,unittest,zipfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('ss',ROOT/'Optional/ss-config.py');ss=importlib.util.module_from_spec(spec);spec.loader.exec_module(ss)
class OptionalTests(unittest.TestCase):
 def test_core_without_optional(self):
  cfg=(ROOT/'Cfg/config.json').read_text(); nginx=(ROOT/'Cfg/xray.conf').read_text(); self.assertFalse(ss.split_xray(cfg)[1]); self.assertFalse(ss.nginx_blocks(nginx)); self.assertNotIn('target_port: 1194',(ROOT/'Cfg/tun.conf').read_text()); self.assertNotIn('--to-ports 5300',(ROOT/'Fls/ipserver').read_text())
  for protocol in ['vmess','vless','trojan','dokodemo-door']: self.assertRegex(cfg,r'"protocol"\s*:\s*"'+protocol+'"')
 def test_shadowsocks_roundtrip(self):
  with tempfile.TemporaryDirectory() as d:
   x,n,store=[Path(d)/a for a in ('x','n','store')];core=(ROOT/'Cfg/config.json').read_text(); ng=(ROOT/'Cfg/xray.conf').read_text();data=json.loads((ROOT/'Optional/ss-template.json').read_text());data['inbounds'][0]=data['inbounds'][0].replace('#ssws','#ssws\n#!# testuser 2099-01-01\n,{"method":"aes-128-gcm","password":"test-pass","email":"testuser"}');x.write_text(core);n.write_text(ng);store.write_text(json.dumps(data));helper=ROOT/'Optional/ss-config.py'
   def run(a):subprocess.run(['python3',str(helper),a,str(x),str(n),str(store)],check=True)
   run('enable'); self.assertIn('testuser',x.read_text()); self.assertEqual(set(ss.split_nginx(n.read_text())[1]),{'ws','grpc'}); self.assertEqual(len(ss.split_xray(x.read_text())[1]),2)
   run('disable');self.assertNotIn('testuser',x.read_text());self.assertFalse(ss.split_xray(x.read_text())[1]);self.assertIn('testuser',store.read_text());self.assertFalse(ss.nginx_blocks(n.read_text()))
   run('enable');self.assertIn('testuser',x.read_text());self.assertEqual(ss.bounds(core)[2], [a for a in ss.bounds(x.read_text())[2] if not ss.is_ss(a)])
 def test_restore_does_not_enable_shadowsocks(self):
  with tempfile.TemporaryDirectory() as d:
   x,b=[Path(d)/a for a in ('x','b')]; core=(ROOT/'Cfg/config.json').read_text();data=json.loads((ROOT/'Optional/ss-template.json').read_text());x.write_text(core);b.write_text(ss.add_xray(core,data['inbounds']));subprocess.run(['python3',str(ROOT/'Optional/ss-config.py'),'merge-restore',str(x),str(b)],check=True);self.assertFalse(ss.split_xray(b.read_text())[1]);self.assertEqual(ss.bounds(core)[2],ss.bounds(b.read_text())[2])
 def test_no_auto_install(self):
  v=(ROOT/'v5.sh').read_text();u=(ROOT/'update.sh').read_text();self.assertNotRegex(v,r'(?m)^(udp_mini|ssh_slow|ins_openvpn)$');self.assertNotIn('systemctl enable --now openvpn',v);self.assertNotIn('cek_slowdns',u);self.assertNotIn('for p in vmess vless trojan shadowsocks',(ROOT/'Fls/limit.sh').read_text())
 def test_archive(self):
  with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as z:
   pwd=b'HeyHeyMauDecryptYaAwokawok';menu=z.read('menu/menu',pwd=pwd).decode();self.assertNotIn('apiserver',menu);self.assertIn('13) clear ; optional-features',menu);self.assertEqual(z.read('menu/optional-features',pwd=pwd),(ROOT/'Optional/optional-features').read_bytes());self.assertEqual(z.read('menu/optional-lib/common.sh',pwd=pwd),(ROOT/'Optional/common.sh').read_bytes());self.assertIsNone(z.testzip() if not z.infolist()[1].flag_bits&1 else None)
if __name__=='__main__':unittest.main()
