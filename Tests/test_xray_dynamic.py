"""Stage 3 refinement: actual gRPC transport against a test server, mocked Xray/systemd."""
import concurrent.futures
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

R=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('xray_dynamic',R/'Fls/xray-backend.py')
x=importlib.util.module_from_spec(spec); spec.loader.exec_module(x)
T=(R/'Cfg/config.json').read_text(); D=x.prepare_dynamic(T)
UUID='de345061-9345-4344-b446-1ba2ff02b734'
UUID2='b411820d-3c10-43ec-848f-297155b3ab67'

def decode(buf):
    """Independent minimal test decoder for protobuf fields used by pinned schema."""
    at=0; out={}
    def get():
        nonlocal at
        n=0; shift=0
        while True:
            b=buf[at]; at+=1; n|=(b&127)<<shift
            if not b&128:return n
            shift+=7
    while at<len(buf):
        k=get(); num,typ=k>>3,k&7
        if typ==0: out[num]=get()
        elif typ==2:
            size=get();out[num]=buf[at:at+size];at+=size
        else:raise AssertionError(typ)
    return out

class PlanTests(unittest.TestCase):
    def test_private_endpoint_and_marker_preservation(self):
        old=x.add_client(T,'vmess','alice','2099-01-01',UUID)
        new=x.prepare_dynamic(old)
        self.assertEqual(x.prepare_dynamic(new),new)
        self.assertEqual(x.stats_target(old),'127.0.0.1:10000')
        self.assertEqual(x.stats_target(new),x.UNIX_TARGET)
        a,b=x.parse_config(old),x.parse_config(new)
        self.assertEqual(a['routing']['rules'][0],b['routing']['rules'][1])
        self.assertEqual(a['routing']['rules'][2],b['routing']['rules'][2])
        self.assertEqual(x.accounts(old)['vmess','alice'][0][1:],x.accounts(new)['vmess','alice'][0][1:])
        for i,j in zip(a['inbounds'][1:],b['inbounds'][1:]):
            j.pop('tag');self.assertEqual(i,j)
    def test_public_and_custom_api_refused(self):
        for bad in (T.replace('"listen": "127.0.0.1"','"listen": "0.0.0.0"',1), T.replace('"api": {','"api": {"listen":"0.0.0.0:12345",',1), T.replace('"port": "10001"','"port": "20001"')):
            with self.assertRaises(ValueError):x.prepare_dynamic(bad)
    def test_wire_types_and_both_inbounds(self):
        for p in x.MARK:
            new=x.add_client(D,p,'alice','2099-01-01',UUID)
            plan=x.dynamic_plan(D,new);self.assertEqual(len(plan),2)
            self.assertEqual({r[1] for r in plan},{'kizaru-'+p+'-ws','kizaru-'+p+'-grpc'})
            for op,tag,proto,c in plan:
                req=decode(x.rpc_wire(op,tag,proto,c));self.assertEqual(req[1].decode(),tag)
                typed=decode(req[2]);self.assertEqual(typed[1],b'xray.app.proxyman.command.AddUserOperation')
                user=decode(decode(typed[2])[1]);self.assertEqual(user[2],b'alice')
                account=decode(user[3]);self.assertEqual(account[1],('xray.proxy.'+p+'.Account').encode())
                fields=decode(account[2]);self.assertEqual(fields[1],UUID.encode())
                if p=='vmess':self.assertEqual(decode(fields[3]),{1:2})
                if p=='shadowsocks':self.assertEqual(fields[2],5)
            for op,tag,proto,c in x.dynamic_plan(new,D):
                req=decode(x.rpc_wire(op,tag,proto,c));typed=decode(req[2]);self.assertEqual(typed[1],b'xray.app.proxyman.command.RemoveUserOperation');self.assertEqual(decode(typed[2]),{1:b'alice'})
    def test_no_arbitrary_or_ambiguous_changes(self):
        old=x.add_client(D,'vmess','Alice','2099-01-01',UUID)
        for new in (x.add_client(old,'vless','alice','2099-01-01',UUID2), old.replace('"path": "/vmess"','"path": "/new"'),x.add_client(old,'vmess','bob','2099-01-01',UUID)):
            with self.assertRaises(ValueError): x.dynamic_plan(old,new)
    def test_ss_roundtrip_after_migration(self):
        s=importlib.util.spec_from_file_location('cfg',R/'Modules/config.py');c=importlib.util.module_from_spec(s);s.loader.exec_module(c)
        disabled=c.shadow(D,T,False);x.api_safe(x.parse_config(disabled))
        enabled=c.shadow(disabled,T,True);x.api_safe(x.parse_config(enabled));self.assertEqual(x.parse_config(enabled),x.parse_config(D))
    def test_real_grpc_transport_local_mock(self):
        import grpc,os
        with tempfile.TemporaryDirectory() as d:
            sock=d+'/api.sock';target='unix://'+sock;received=[]
            def receive(data,ctx):received.append(data);return b''
            server=grpc.server(concurrent.futures.ThreadPoolExecutor(max_workers=2));server.add_generic_rpc_handlers((grpc.method_handlers_generic_handler('xray.app.proxyman.command.HandlerService',{'AlterInbound':grpc.unary_unary_rpc_method_handler(receive)}),));server.add_insecure_port(target);server.start()
            try:
                os.chmod(sock,0o600)
                plan=x.dynamic_plan(D,x.add_client(D,'trojan','alice','2099-01-01',UUID))
                with patch.multiple(x,SOCKET_DIR=d,SOCKET=sock,UNIX_TARGET=target):
                    x.grpc_apply(plan);self.assertEqual(received,[x.rpc_wire(*op) for op in plan])
                    os.chmod(sock,0o666)
                    with self.assertRaises(RuntimeError):x.grpc_apply(plan)
                self.assertEqual(len(received),2)
            finally:server.stop(0).wait()
    def test_repair_retains_runtime_and_lock(self):
        with zipfile.ZipFile(R/'Cdy/menu.zip') as z:s=z.read('menu/fixxray.sh',pwd=b'HeyHeyMauDecryptYaAwokawok').decode()
        for needle in ('RuntimeDirectory=kizaru-xray-api','checkpoint --locked','kizaru-xray.lock','kizaru_fetch xray-release','pulihkan backup akun'):
            self.assertIn(needle,s)

class TransactionTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup);self.root=Path(self.tmp.name)
        self.calls=[];self.ops=[];self.raw={};self.gen='a'*32;self.fail_rpc=False;self.fail_stats=False;self.change_generation=False
        self.b=x.Backend(self.root,self.runner,self.rpc);x.atomic(self.b.cfg,D,0o644);x.atomic(self.b.settings,json.dumps({'quota':list(x.MARK),'ip':[],'dynamic':True}))
    def runner(self,*a,timeout=20):
        self.calls.append(a)
        if a[:2]==(x.XRAY,'version'):return 'Xray 1.8.24 (Xray, Penetrates Everything.)\n'
        if a[:2]==('systemctl','show'):
            return {'InvocationID':self.gen,'ExecStart':'{ path=/usr/local/bin/xray ; argv[]=/usr/local/bin/xray run -config /etc/xray/config.json ; }','User':'www-data','RuntimeDirectory':''}[a[3]]+'\n'
        if a[:3]==(x.XRAY,'api','statsquery'):
            if self.fail_stats and x.UNIX_TARGET in a[3]:raise RuntimeError('stats failed')
            return json.dumps({'stat':[{'name':f'user>>>{k}>>>traffic>>>downlink','value':v} for k,v in self.raw.items()]})
        if a[:3]==(x.XRAY,'run','-test'):x.parse_config(Path(a[-1]).read_text());return ''
        if a[:2]==('systemctl','restart'):
            self.gen=('b' if self.gen=='a'*32 else 'a')*32;self.raw={};return ''
        if a[:2] in (('systemctl','is-active'),('systemctl','daemon-reload')):return ''
        raise AssertionError(a)
    def rpc(self,plan):
        self.ops.extend(plan[:1] if self.fail_rpc else plan)
        if self.fail_rpc:raise RuntimeError('second RPC failed')
        if self.change_generation:self.gen='c'*32
    def restarts(self):return sum(a[:2]==('systemctl','restart') for a in self.calls)
    def add(self,p='vmess',user='alice',secret=UUID):self.b.add(p,user,'2099-01-01',secret,2,3)
    def test_add_lock_unlock_delete_no_restart(self):
        self.add();self.raw={'alice':25};self.b.remove([('vmess','alice')],lock=True);self.b.unlock('vmess','alice');self.b.remove([('vmess','alice')]);self.assertEqual(self.restarts(),0);self.assertEqual(len(self.ops),8);self.assertNotIn(('vmess','alice'),x.accounts(self.b.config()))
        self.assertIn('alice',self.b.path('etc/xray/.userall.db').read_text())
    def test_unlock_does_not_double_count(self):
        self.add();self.raw={'alice':100};self.b.remove([('vmess','alice')],lock=True);self.raw={'alice':120};self.b.unlock('vmess','alice');self.b.checkpoint();self.assertEqual(x.number(self.b.usage('vmess','alice')),120);self.assertEqual(self.restarts(),0)
    def test_reuse_same_generation_forces_restart(self):
        self.add();self.b.remove([('vmess','alice')]);self.add(secret=UUID2);self.assertEqual(self.restarts(),1);self.assertEqual(x.number(self.b.usage('vmess','alice')),0)
    def test_strict_quota_uses_restart(self):
        self.add();x.atomic(self.b.cap('vmess','alice'),'10\n');self.raw={'alice':20};self.b.check();self.assertEqual(self.restarts(),1);self.assertEqual(len(self.ops),2)
    def test_locked_expiry_terminates_old_sessions(self):
        self.b.add('vmess','alice','2000-01-01',UUID,2,1);self.b.remove([('vmess','alice')],lock=True);self.assertEqual(self.b.expire_locked('2026-12-14'),1);self.assertEqual(self.restarts(),1)
    def test_partial_rpc_failure_rolls_back(self):
        self.add();old=self.b.config();db=self.b.db('vmess').read_bytes();self.fail_rpc=True
        with self.assertRaises(RuntimeError):self.b.remove([('vmess','alice')])
        self.assertEqual(self.b.config(),old);self.assertEqual(self.b.db('vmess').read_bytes(),db);self.assertEqual(self.restarts(),1);self.assertFalse(list(self.b.path('var/backups/kizaru-xray').glob('txn-*')))
    def test_generation_change_rolls_back(self):
        self.change_generation=True
        with self.assertRaises(RuntimeError):self.add()
        self.assertEqual(self.b.config(),D);self.assertEqual(self.restarts(),1);self.assertFalse(self.b.db('vmess').exists())
    def test_migrate_old_config_once(self):
        old=x.add_client(T,'vmess','alice','2099-01-01',UUID);x.atomic(self.b.cfg,old);x.atomic(self.b.settings,json.dumps({'quota':list(x.MARK),'ip':[]}));self.raw={'alice':40}
        self.assertTrue(self.b.enable_dynamic());self.assertEqual(self.restarts(),1);self.assertTrue(self.b.opts()['dynamic']);self.assertEqual(x.number(self.b.usage('vmess','alice')),40);self.assertEqual(x.accounts(self.b.config())['vmess','alice'][0][2],UUID)
        self.assertFalse(self.b.enable_dynamic());self.assertEqual(self.restarts(),1)
    def test_migration_failed_private_stats_restores_dropin(self):
        x.atomic(self.b.cfg,T);x.atomic(self.b.settings,json.dumps({'quota':list(x.MARK),'ip':[]}));self.fail_stats=True
        with self.assertRaises(RuntimeError):self.b.enable_dynamic()
        self.assertEqual(self.b.config(),T);self.assertFalse(self.b.opts().get('dynamic'));self.assertFalse(self.b.path('etc/systemd/system/xray.service.d/90-kizaru-api.conf').exists());self.assertEqual(self.restarts(),2)
    def test_case_insensitive_duplicate_rejected(self):
        self.add(user='Alice');
        with self.assertRaises(ValueError):self.add(user='alice',secret=UUID2)
        self.assertEqual(self.restarts(),0)
    def test_strict_manual_removal(self):
        self.add();self.b.remove([('vmess','alice')],strict=True);self.assertEqual(self.restarts(),1)

if __name__=='__main__':unittest.main(verbosity=2)
