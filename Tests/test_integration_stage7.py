"""Stage 7: local cache, shared account API, bot transport and migration; no live VPS."""
import datetime as dt
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch,Mock
import zipfile
import hashlib
R=Path(__file__).resolve().parents[1]
BASE=Path('/mnt/data/autoscript-stage1-refined-stage2-stage3-refined-stage4-stage5-stage6-github.zip')
def load(name,path):
    s=importlib.util.spec_from_file_location(name,path);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);return m
info=load('info7',R/'Modules/info.py'); api=load('api7',R/'Modules/account-api.py'); sync=load('sync7',R/'Modules/bot-sync.py'); ssh=load('ssh7',R/'Modules/bot-ssh.py')
x=api.x
UUID='de345061-9345-4344-b446-1ba2ff02b734'

class CacheTests(unittest.TestCase):
    def test_cache_ttl_and_exact_license(self):
        with tempfile.TemporaryDirectory() as d:
            now=[1000];calls=[]
            def fetch(url):
                calls.append(url);return '8.8.8.8\n' if url==info.IP_URL else '### test Lifetime 8.8.8.8\n### other 2099-12-31 18.8.8.8\n'
            c=info.Cache(Path(d)/'cache',fetch,lambda:now[0]);self.assertEqual(c.ip(),'8.8.8.8');self.assertEqual(c.license()['name'],'test');self.assertEqual(c.license()['name'],'test');self.assertEqual(len(calls),2)
            now[0]+=61;c.license();self.assertEqual(len(calls),3);now[0]+=300;c.license();self.assertEqual(len(calls),5)
    def test_license_expiry_and_ambiguity(self):
        self.assertFalse(info.authorized({'expiry':'2026-01-01'},dt.date(2026,1,1)));self.assertTrue(info.authorized({'expiry':'Lifetime'}))
        for text in ('### test Lifetime 18.8.8.8','### test Lifetime 8.8.8.8\n### two Lifetime 8.8.8.8','### test invalid 8.8.8.8'):
            with self.assertRaises(ValueError):info.license_row(text,'8.8.8.8')
        for value in ('10.0.0.1','127.0.0.1','8.8.8.8\n1.1.1.1'):
            with self.assertRaises(ValueError):info.public_ip(value)
    def test_negative_cache_no_stale_authorization(self):
        with tempfile.TemporaryDirectory() as d:
            now=[1000];get=Mock(side_effect=OSError('offline'));c=info.Cache(Path(d)/'cache',get,lambda:now[0])
            for _ in range(2):
                with self.assertRaises(RuntimeError):c.ip()
            self.assertEqual(get.call_count,1);now[0]+=16
            with self.assertRaises(RuntimeError):c.ip()
            self.assertEqual(get.call_count,2)
    def test_monitor_local_only(self):
        with patch.object(info,'fetch',side_effect=AssertionError('network')):
            m=info.monitor(services=lambda:{'xray':'active'});self.assertGreater(m['ram_total'],0);self.assertIn('network',m);self.assertIn('KIZARU STORE VPN',info.display(m))
        self.assertEqual(info.cpu_usage((100,50),(200,75)),75)
    def test_timeout_shell_wrapper(self):
        s=(R/'Modules/net-client.sh').read_text();self.assertIn('--connect-timeout 5 --max-time 30',s);self.assertIn('180s wget --timeout=10 --tries=2',s)

class AccountTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup);self.root=Path(self.tmp.name);self.calls=[];self.ops=[];self.fail=False;self.gen='a'*32
        self.b=x.Backend(self.root,self.run,self.rpc);x.atomic(self.b.cfg,x.prepare_dynamic((R/'Cfg/config.json').read_text()));x.atomic(self.b.settings,json.dumps({'quota':list(x.MARK),'ip':[],'dynamic':True}));x.atomic(self.b.path('etc/xray/domain'),'vpn.example.com\n')
    def run(self,*args,timeout=20):
        # unittest also uses run(result); only backend calls are argv strings.
        if not args or not isinstance(args[0],str):return super().run(*args)
        self.calls.append(args)
        if args[:2]==(x.XRAY,'version'):return 'Xray 1.8.24 (Xray, Penetrates Everything.)\n'
        if args[:2]==('systemctl','show'):return {'InvocationID':self.gen,'ExecStart':'{ path=/usr/local/bin/xray ; argv[]=/usr/local/bin/xray run -config /etc/xray/config.json ; }','User':'www-data','RuntimeDirectory':''}[args[3]]+'\n'
        if args[:3]==(x.XRAY,'api','statsquery'):return '{"stat":[]}'
        if args[:3]==(x.XRAY,'run','-test'):x.parse_config(Path(args[-1]).read_text());return ''
        if args[:2]==('systemctl','restart'):self.gen='b'*32;return ''
        if args[:2] in (('systemctl','is-active'),('systemctl','daemon-reload')):return ''
        raise AssertionError(args)
    def rpc(self,ops):
        self.ops.extend(ops)
        if self.fail:raise RuntimeError('RPC fixture failure')
    def req(self,action,p='vmess',**kw):return api.dispatch(self.b,dict(action=action,protocol=p,**kw),lambda:None,lambda *a:None)
    def add(self,p='vmess',u='alice'):return self.req('add',p,user=u,days=30,quota=2,ip=3,secret=UUID)
    def test_account_add_renew_lock_unlock_delete_shared_dynamic(self):
        v=self.add();self.assertEqual(len(v['links']),3);file=self.b.path('var/www/html/vmess-alice.txt');self.assertTrue(file.is_file());self.assertIn(UUID,file.read_text());self.assertEqual(file.stat().st_mode&0o777,0o644)
        self.assertEqual(self.req('list')['accounts'][0]['user'],'alice');self.req('renew',user='alice',days=2);self.req('lock',user='alice');self.req('unlock',user='alice');self.req('set-limit',user='alice',kind='ip',value=4);self.req('delete',user='alice');self.assertFalse(file.exists());self.assertEqual(len(self.ops),8);self.assertFalse(any(a[:2]==('systemctl','restart') for a in self.calls))
    def test_other_protocol_exports_and_legacy_order(self):
        for p in ('vless','trojan','shadowsocks'):
            v=self.add(p,p); self.assertTrue(v['links'][0].startswith(('ss' if p=='shadowsocks' else p)+'://'))
            self.assertIn('grpc',v['links'][-1]);
            if p=='trojan':self.assertIn('grpc',api.legacy_output(v,p).splitlines()[1])
        self.assertTrue(self.b.path('var/www/html/sodosokws-shadowsocks.txt').exists())
    def test_rpc_failure_rolls_back_exports(self):
        self.fail=True
        with self.assertRaises(RuntimeError):self.add()
        self.assertFalse(self.b.path('var/www/html/vmess-alice.txt').exists());self.assertNotIn(('vmess','alice'),x.accounts(self.b.config()))
    def test_input_validation_and_license_failure(self):
        for args in [dict(user='../bad',days=1,quota=1,ip=1),dict(user='bad',days=True,quota=1,ip=1),dict(user='bad',days=1,quota=1,ip=1,extra='x')]:
            with self.assertRaises(ValueError):self.req('add',**args)
        with self.assertRaises(RuntimeError):api.dispatch(self.b,dict(action='add',protocol='vmess',user='alice',days=1,quota=1,ip=1),Mock(side_effect=RuntimeError('expired')))
        self.assertFalse(self.ops)
    def test_trial_scheduler_failure_rolls_back(self):
        with self.assertRaises(RuntimeError):api.dispatch(self.b,dict(action='trial',protocol='vmess',minutes=5),lambda:None,Mock(side_effect=RuntimeError('no at')))
        self.assertEqual(self.req('list')['accounts'],[])
    def test_legacy_fields(self):
        r=api.legacy_request('bot-add-vle',['alice','3','2','30']);self.assertEqual((r['protocol'],r['quota'],r['ip'],r['days']),('vless','3','2','30'))
        with self.assertRaises(ValueError):api.legacy_request('bot-add-vle',['alice'])
    def test_ssh_guard_and_trial_expiry_fingerprint(self):
        with patch.object(ssh.ssh,'account_map',return_value={'alice':1001}):
            self.assertEqual(ssh.managed('alice'),1001)
            with self.assertRaises(ValueError):ssh.managed('root')
        with patch.object(ssh,'cmd',side_effect=['alice:hash:1:0:99999:7::20000:', 'alice:hash:1:0:99999:7::20001:']):self.assertNotEqual(ssh.fingerprint('alice'),ssh.fingerprint('alice'))

class BotTests(unittest.TestCase):
    def test_payload_verified_and_no_credentials_or_binary_overlay(self):
        files=sync.files(R);self.assertIn(Path('usr/bin/kyt/bridge.py'),files);self.assertIn(Path('usr/bin/bot-add-vme'),files);self.assertNotIn(Path('usr/bin/add-ip-bot'),files);self.assertFalse(any(p.name in ('var.txt','database.db') or 'dist' in p.parts for p in files))
        for name in api.LEGACY:
            p=Path('usr/bin')/name
            self.assertIn(p,files);self.assertIn(b'kizaru-account-api',files[p])
    def test_bot_sync_preserves_existing_admin_and_rollback(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)/'root';p=root/'usr/bin/kyt/bridge.py';p.parent.mkdir(parents=True);p.write_bytes(b'old');db=p.with_name('var.txt');db.write_bytes(b'fixture')
            state=[True];calls=[]
            def service(op):
                calls.append(op)
                if op=='active':return state[0]
                if op=='stop':state[0]=False
                if op=='start':
                    if calls.count('start')==1:raise RuntimeError('fixture start failure')
                    state[0]=True
            with self.assertRaises(RuntimeError):sync.migrate({Path('usr/bin/kyt/bridge.py'):b'new'},root,service,Path(d)/'backup')
            self.assertEqual(p.read_bytes(),b'old');self.assertEqual(db.read_bytes(),b'fixture');self.assertTrue(state[0])
    def test_bridge_passes_literal_shell_metacharacters(self):
        with tempfile.TemporaryDirectory() as d,zipfile.ZipFile(R/'Bot/kyt.zip') as z:
            p=Path(d)/'bridge.py';p.write_bytes(z.read('kyt/bridge.py'));bridge=load('bridge7',p)
            argv,data=bridge.invocation(('bot-del-vme','$(touch /tmp/never)'));self.assertEqual(argv,['/usr/bin/bot-del-vme']);self.assertEqual(data,'$(touch /tmp/never)\n')
            with self.assertRaises(ValueError):bridge.invocation(('bot-del-vme','a\nb'))
    @unittest.skipUnless(BASE.exists(),'stage6 baseline not mounted')
    def test_stage7_scope(self):
        with zipfile.ZipFile(BASE) as z:
            for n in ('Cfg/config.json','Cfg/nginx.conf','Cfg/xray.conf','Cfg/haproxy.cfg','Fls/sshd','Fls/bbr.sh','Fls/xray-quota.service','Fls/ssh-sessions.py','Modules/resource.py','Modules/network.py','Modules/firewall.sh','Modules/config.py'):
                self.assertEqual((R/n).read_bytes(),z.read('v5-main/'+n),n)
            a=z.read('v5-main/Fls/xray-backend.py').decode();b=(R/'Fls/xray-backend.py').read_text()
            # unchanged critical dynamic API/worker/renew paths
            for start,end in [('    def renew(', '    def removable_lock('),('    def remove(', '    def unlock(')]:self.assertEqual(a[a.index(start):a.index(end)].replace('quota=number(self.cap(p,u))//1024**3','quota=self.recorded_quota(p,u)'),b[b.index(start):b.index(end)])
            with zipfile.ZipFile(io.BytesIO(z.read('v5-main/Cdy/menu.zip'))) as old,zipfile.ZipFile(R/'Cdy/menu.zip') as new:
                self.assertEqual(set(old.namelist()),set(new.namelist()))
                p=b'HeyHeyMauDecryptYaAwokawok';self.assertIn(b'PERFORMANCE MONITOR',new.read('menu/menu',pwd=p))
if __name__=='__main__':unittest.main()
