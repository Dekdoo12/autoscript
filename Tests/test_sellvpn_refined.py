"""Stage 7 refined: API adapter compatibility, real HTTP mock routing, module rollback.
Set SELLVPN_SOURCE to extracted API source and SELLVPN_ZIP to exact release ZIP.
No VPS, live user modifications, payments or Telegram calls.
"""
import datetime as dt, decimal, hashlib, importlib.util, io, json, os, re, subprocess, tempfile, unittest, zipfile
from pathlib import Path
from unittest.mock import Mock,patch
import test_integration_stage7 as prev
R=Path(__file__).resolve().parents[1]
API=Path(os.environ.get('SELLVPN_SOURCE',str(R.parent/'api-serversellvpn')))
ZIP=Path(os.environ.get('SELLVPN_ZIP',str(R.parent/'api-serversellvpn-refined.zip')))
BOT=Path(os.environ.get('SELLVPN_BOT_REFERENCE','/mnt/data/botvpnv4.zip'))
manager=prev.load('sellvpn_install',R/'Modules/sellvpn-install.py')

@unittest.skipUnless((API/'backend.py').is_file(),'Extract matching API source or set SELLVPN_SOURCE')
class BridgeTests(unittest.TestCase):
    def setUp(self):
        self.f=prev.AccountTests();self.f.setUp();self.addCleanup(self.f.doCleanups)
        self.b=self.f.b;self.api=prev.api;self.x=prev.x;self.bridge=prev.load('sellvpn_bridge',API/'backend.py');self.sched=Mock();self.auth=Mock()
    def req(self,a,p='vmess',**r):return self.bridge.xray_dispatch(self.api,self.b,a,p,r,self.auth,self.sched)
    def create(self,p='vmess',**kw):return self.req('create',p,**dict({'user':'alice','exp':'30','quota':'1.50','iplimit':'2'},**kw))['data']
    def test_all_protocols_create_json_and_suffix(self):
        for p,suffix in [('vmess','VM'),('vless','VL'),('trojan','TR')]:
            d=self.create(p);u=d['username'];self.assertRegex(u,fr'^alice{suffix}[0-9]{{3}}$');self.assertEqual(d['quota'],'1.50 GB');self.assertEqual(d['ip_limit'],'2 IP');self.assertRegex(d['expired'],r'^\d\d [A-Z][a-z]{2}, \d{4}$');self.assertEqual(d['domain'],'vpn.example.com');self.assertEqual(len(d),17);self.assertEqual(self.x.number(self.b.cap(p,u)),1610612736);self.assertTrue(d[p+'_tls_link'].startswith(p+'://'));self.assertIn('grpc',d[p+'_grpc_link'] if p!='vmess' else 'grpc');self.assertEqual(self.req('checkuser',p,user=u),{'status':'success','exists':True})
        self.assertFalse(any(c[:2]==('systemctl','restart') for c in self.f.calls))
    def test_renew_and_ip_preserve_fractional_usage(self):
        d=self.create();u=d['username'];self.x.atomic(self.b.usage('vmess',u),'12345\n');old=self.x.accounts(self.b.config())['vmess',u][0][1]
        out=self.req('renew',user=u,exp='5',quota='2.25',iplimit='3')['data'];self.assertEqual(out['expired'],(self.x.date(old)+dt.timedelta(days=5)).isoformat());self.assertEqual(out['quota'],'2.25 Devic');self.assertEqual(self.req('addip',user=u,add='2',max='10')['data'],{'before':3,'after':5});self.assertEqual(self.x.number(self.b.cap('vmess',u)),2415919104);self.assertIn('2.25 5',self.x.read(self.b.db('vmess')))
        self.b.set_limit('vmess',u,'ip',6);self.assertIn('2.25 6',self.x.read(self.b.db('vmess')))
        before=self.x.accounts(self.b.config())['vmess',u][0][1];self.b.renew('vmess',u,before,(self.x.date(before)+dt.timedelta(days=1)).isoformat());self.assertIn('2.25 6',self.x.read(self.b.db('vmess')));self.assertFalse(any(c[:2]==('systemctl','restart') for c in self.f.calls))
    def test_lock_unlock_and_delete_locked_no_reactivation(self):
        u=self.create()['username'];self.assertEqual(self.req('lock',user=u)['status'],'success');self.assertTrue(self.req('checkuser',user=u)['locked']);self.assertEqual(self.req('lock',user=u)['data']['note'],'sudah terkunci');self.req('addip',user=u,add='1',max='10')
        with self.assertRaises(ValueError):self.req('renew',user=u,exp='2',quota='1',iplimit='3')
        self.req('unlock',user=u);self.req('lock',user=u);n=len(self.f.ops);self.req('delete',user=u);self.assertEqual(len(self.f.ops),n);self.assertFalse(self.req('checkuser',user=u)['exists']);self.assertFalse(self.b.cap('vmess',u).exists());self.assertFalse(any(c[:2]==('systemctl','restart') for c in self.f.calls))
    def test_trial_schedule_and_rollback(self):
        d=self.req('trial','trojan')['data'];u=d['username'];self.assertRegex(u,r'^TrialTR\d{3}$');self.assertEqual(d['expired'],'30 minutes');self.assertEqual(d['ip_limit'],'1 IP');self.assertEqual(self.sched.call_args.args[-1],30);self.assertEqual(self.x.number(self.b.ipcap('trojan',u)),1)
        self.sched.side_effect=RuntimeError('fixture at failure')
        with self.assertRaises(RuntimeError):self.req('trial','vmess')
        self.assertFalse(any(p=='vmess' for p,u in self.x.accounts(self.b.config())))
    def test_rpc_failure_restores_db_and_export(self):
        self.f.fail=True
        with self.assertRaises(RuntimeError):self.create()
        self.assertFalse(self.x.accounts(self.b.config()));self.assertFalse(list(self.b.path('var/www/html').glob('*.txt')))
    def test_invalid_parameters_and_limits(self):
        with self.assertRaises(ValueError):self.create(quota='1.2.3')
        with self.assertRaises(ValueError):self.create(user='a'*32)
        u=self.create()['username'];before=self.b.ipcap('vmess',u).read_bytes()
        with self.assertRaises(ValueError):self.req('addip',user=u,add='30',max='99')
        self.assertEqual(self.b.ipcap('vmess',u).read_bytes(),before)
    def test_create_requires_license_before_change(self):
        self.auth.side_effect=ValueError('fixture license expired')
        with self.assertRaises(ValueError):self.create()
        self.assertFalse(self.x.accounts(self.b.config()))
    def test_actual_http_contract_mock_backend(self):
        p=subprocess.run(['node',str(API/'Tests/test_http.js')],capture_output=True,text=True,timeout=20);self.assertEqual(p.returncode,0,p.stderr);self.assertIn('28 legacy operation routes',p.stdout)
    @unittest.skipUnless(BOT.is_file(),'Bot source reference not available')
    def test_bot_source_endpoints_and_schema(self):
        with zipfile.ZipFile(BOT) as z:
            names=z.namelist();s='\n'.join(z.read(n).decode('utf-8',errors='replace') for n in names if re.search(r'/modules/(create|renew|trial|delete|akunctl)\.js$',n));self.assertIn(':5888/',s);self.assertIn('/checkuser',s)
            for p in ('ssh','vmess','vless','trojan'):
                for a in ('create','renew','trial'):self.assertIn('/'+a+p,s)
            self.assertIn('d.before',s);self.assertIn('d.after',s);self.assertIn('response.data.status',s)
        d=self.create();self.assertTrue({'username','password','ip_limit','domain','isp','expired','uuid','quota','vmess_tls_link','vmess_nontls_link','vmess_grpc_link','vless_tls_link','vless_nontls_link','vless_grpc_link','trojan_tls_link','trojan_nontls_link1','trojan_grpc_link'}<=set(d))
    def test_ssh_adapter_preserves_managed_boundary_and_trial_limit(self):
        s=Mock();s.x=self.x;s.create=Mock();s.managed.side_effect=ValueError('admin protected')
        with patch.object(self.bridge,'ssh_lock',return_value=__import__('contextlib').nullcontext()),patch.object(self.api,'authorize',return_value=None),patch.object(self.api,'domain_for',return_value='vpn.example.com'),patch('pwd.getpwnam',side_effect=KeyError):
            d=self.bridge.ssh_dispatch(self.api,s,'trial',{})['data'];self.assertRegex(d['username'],r'^TrialSSH\d{3}$');self.assertEqual(s.create.call_args.args[2:],(1,1,30));self.assertEqual(d['expired'],'30 minutes')
            with self.assertRaises(ValueError):self.bridge.ssh_dispatch(self.api,s,'delete',{'user':'root'})
            s.delete.assert_not_called()

class ArchiveTests(unittest.TestCase):
    def test_traversal_duplicate_and_symlink_rejected(self):
        for names in [['root/../bad'],['root/api.js','root/api.js']]:
            with tempfile.TemporaryDirectory() as d:
                p=Path(d);a=p/'bad.zip';out=p/'out';out.mkdir()
                with zipfile.ZipFile(a,'w') as z:
                    for n in names:z.writestr(n,'test')
                with self.assertRaises(ValueError):manager.unpack(a,out)
        with tempfile.TemporaryDirectory() as d:
            p=Path(d);a=p/'bad.zip';out=p/'out';out.mkdir()
            with zipfile.ZipFile(a,'w') as z:
                v=zipfile.ZipInfo('root/link');v.create_system=3;v.external_attr=0o120777<<16;z.writestr(v,'/etc/shadow')
            with self.assertRaises(ValueError):manager.unpack(a,out)
    def fixture(self):
        t=tempfile.TemporaryDirectory();self.addCleanup(t.cleanup);r=Path(t.name);state={'active':True,'enabled':True};calls=[]
        def run(*a,check=True,timeout=45):
            calls.append(a);out='';rc=0
            if a[:2]==('systemctl','is-active'):rc=0 if state['active'] else 3
            elif a[:2]==('systemctl','is-enabled'):out='enabled\n' if state['enabled'] else 'disabled\n'
            elif a[:2]==('systemctl','show'):
                out={'MainPID':'0\n','DropInPaths':'','Environment':'AUTH_KEY=old-fixture-key\n'}[a[3]]
            elif a[:2]==('systemctl','stop'):state['active']=False
            elif a[:2]==('systemctl','disable'):state['enabled']=False
            elif a[:2]==('systemctl','enable'):state['enabled']=True;state['active']=state['active'] or '--now' in a
            elif a[:2]==('systemctl','start'):state['active']=True
            return subprocess.CompletedProcess(a,rc,out,'')
        for n in ('usr/bin/node','opt/kizaru-modules/Modules/account-api.py','opt/kizaru-modules/Modules/bot-ssh.py','opt/kizaru-modules/Fls/xray-backend.py',manager.UNIT_PATH):
            p=r/n;p.parent.mkdir(parents=True,exist_ok=True);p.write_text('old unit' if n==manager.UNIT_PATH else 'fixture')
        return r,state,calls,run
    @unittest.skipUnless(ZIP.is_file(),'Set SELLVPN_ZIP to release ZIP')
    def test_install_and_explicit_rollback_preserve_state(self):
        r,state,calls,run=self.fixture();m=manager.Manager(r,run,lambda key:self.assertEqual(key,'old-fixture-key'));m.install(ZIP,manager.digest(ZIP));self.assertEqual((r/manager.KEY).read_text(),'old-fixture-key\n');self.assertTrue((r/manager.APP/'api.js').is_file());self.assertTrue(state['active']);self.assertFalse(any('xray' in a or 'ssh' in a for a in calls));backups=list((r/manager.BACKUPS).iterdir());m.rollback(backups[0].name);self.assertEqual((r/manager.UNIT_PATH).read_text(),'old unit');self.assertFalse((r/manager.APP).exists());self.assertTrue(state['active'] and state['enabled'])
    @unittest.skipUnless(ZIP.is_file(),'Set SELLVPN_ZIP to release ZIP')
    def test_bad_hash_and_health_failure_rollback(self):
        r,state,calls,run=self.fixture();m=manager.Manager(r,run,Mock(side_effect=RuntimeError('fixture health fail')))
        with self.assertRaises(ValueError):m.install(ZIP,'0'*64)
        self.assertFalse(calls)
        with self.assertRaises(RuntimeError):m.install(ZIP,manager.digest(ZIP))
        self.assertEqual((r/manager.UNIT_PATH).read_text(),'old unit');self.assertFalse((r/manager.APP).exists());self.assertTrue(state['active'])
    def test_corrupt_backup_rejected_before_restore(self):
        r,state,calls,run=self.fixture();m=manager.Manager(r,run,Mock());d=m.save();(d/'files'/manager.UNIT_PATH).write_text('bad');calls.clear()
        with self.assertRaises(ValueError):m.restore(d)
        self.assertFalse(calls)
    def test_key_from_running_process_preserved(self):
        r,state,calls,run=self.fixture();p=r/'proc/456/environ';p.parent.mkdir(parents=True);p.write_bytes(b'AUTH_KEY=existing-exact-key\0')
        def runner(*a,**kw):
            if a[:2]==('systemctl','show') and a[3]=='MainPID':return subprocess.CompletedProcess(a,0,'456\n','')
            return run(*a,**kw)
        self.assertEqual(manager.Manager(r,runner,Mock()).key(),'existing-exact-key')
    def test_scope_menu_and_git_commands_unchanged(self):
        baseline=Path('/mnt/data/autoscript-stage1-refined-stage2-stage3-refined-stage4-stage5-stage6-stage7-github.zip')
        if not baseline.is_file():self.skipTest('Baseline not mounted')
        with zipfile.ZipFile(baseline) as z:
            for n in ('Cdy/menu.zip','Bot/kyt.zip','Bot/bot.zip','Cfg/config.json','Cfg/nginx.conf','Cfg/haproxy.cfg','Fls/sshd','Fls/bbr.sh','Fls/xray-quota.service','Modules/network.py','Modules/resource.py'):
                self.assertEqual((R/n).read_bytes(),z.read('v5-main/'+n),n)
        for n in ('v5.sh','update.sh'):
            self.assertIn('Dekdoo12/autoscript',(R/n).read_text())
        self.assertIn('apisellvpn-zip',(R/'Modules/service-manager').read_text())
if __name__=='__main__':unittest.main()
