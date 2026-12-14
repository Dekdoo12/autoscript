"""Isolated fixtures, mocked core/systemd. No real VPN or live files."""
import datetime as dt
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
import zipfile
from unittest.mock import patch
R=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('xray_backend',R/'Fls/xray-backend.py')
x=importlib.util.module_from_spec(spec); spec.loader.exec_module(x)
T=(R/'Cfg/config.json').read_text()
UUID='de345061-9345-4344-b446-1ba2ff02b734'
UUID2='b411820d-3c10-43ec-848f-297155b3ab67'
class BackendTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name);self.calls=[];self.raw={};self.gen='a'*32;self.fail_test=False;self.fail_restart=False
        self.b=x.Backend(self.root,self.runner);x.atomic(self.b.cfg,T,0o644)
    def runner(self,*a,timeout=20):
        self.calls.append(a)
        if a[:2]==('systemctl','show'): return self.gen+'\n'
        if a[:3]==(x.XRAY,'api','statsquery'): return json.dumps({'stat':[{'name':f'user>>>{k}>>>traffic>>>downlink','value':v} for k,v in self.raw.items()]})
        if a[:3]==(x.XRAY,'run','-test'):
            if self.fail_test: raise RuntimeError('invalid config')
            x.parse_config(Path(a[-1]).read_text());return 'OK'
        if a[:2]==('systemctl','restart'):
            if self.fail_restart: self.fail_restart=False;raise RuntimeError('restart fail')
            self.gen=('b' if self.gen=='a'*32 else 'a')*32;self.raw={};return ''
        if a[:2]==('systemctl','is-active'):return ''
        raise AssertionError(a)
    def restarts(self):return sum(a[:2]==('systemctl','restart') for a in self.calls)
    def queries(self):return sum(a[:3]==(x.XRAY,'api','statsquery') for a in self.calls)
    def seed(self,items):
        text=T
        for p,u,e,secret in items:text=x.add_client(text,p,u,e,secret)
        x.atomic(self.b.cfg,text)
    def test_marker_roundtrip_and_format(self):
        for p in x.MARK:
            t=x.add_client(T,p,'alice.1','2099-01-01',UUID)
            self.assertEqual(len(x.accounts(t)[p,'alice.1']),2)
            self.assertIn('": "'+UUID+'"',t)
            self.assertEqual(x.change(t,[(p,'alice.1')]),T)
            self.assertEqual(x.parse_config(t),x.parse_config(x.change(t,[(p,'alice.1')],'2099-02-01')))
    def test_add_duplicate_and_disabled_ss(self):
        self.b.add('vmess','alice','2099-01-01',UUID,2,3)
        self.assertEqual(self.restarts(),1);self.assertEqual(x.number(self.b.cap('vmess','alice')),2*1024**3)
        with self.assertRaises(ValueError):self.b.add('vless','alice','2099-01-01',UUID2,1,1)
        with self.assertRaises(ValueError):self.b.add('vless','../bad','2099-01-01',UUID2,1,1)
        self.assertEqual(self.restarts(),1)
    def test_batch_counters_no_reset_no_double_count(self):
        self.seed([('vmess','alice','2099-01-01',UUID),('vless','bob','2099-01-01',UUID2)])
        x.atomic(self.b.usage('vmess','alice'),'100\n');self.raw={'alice':50,'bob':20}
        self.assertEqual(self.b.checkpoint(),{('vmess','alice'):150,('vless','bob'):20});self.assertEqual(self.queries(),1)
        self.raw={'alice':75,'bob':20};self.b.checkpoint();self.assertEqual(x.number(self.b.usage('vmess','alice')),175)
        self.b.checkpoint();self.assertEqual(x.number(self.b.usage('vmess','alice')),175)
        self.assertTrue(all('-reset' not in a for a in self.calls));self.assertEqual(self.queries(),3)
    def test_generation_change(self):
        self.seed([('vmess','alice','2099-01-01',UUID)]);self.raw={'alice':100};self.b.checkpoint()
        self.gen='c'*32;self.raw={'alice':5};self.b.checkpoint();self.assertEqual(x.number(self.b.usage('vmess','alice')),105)
    def test_mirror_write_failure_recovers(self):
        self.seed([('vmess','alice','2099-01-01',UUID)]);self.raw={'alice':100};orig=x.atomic
        def fail(path,content,*a,**kw):
            if path==self.b.usage('vmess','alice'):raise OSError('disk')
            return orig(path,content,*a,**kw)
        with patch.object(x,'atomic',side_effect=fail):
            with self.assertRaises(OSError):self.b.checkpoint()
        self.raw={'alice':110};self.b.checkpoint();self.assertEqual(x.number(self.b.usage('vmess','alice')),110)
    def test_explicit_legacy_mirror_reset(self):
        self.seed([('vmess','alice','2099-01-01',UUID)]);self.raw={'alice':100};self.b.checkpoint()
        x.atomic(self.b.usage('vmess','alice'),'0\n');self.raw={'alice':105};self.b.checkpoint();self.assertEqual(x.number(self.b.usage('vmess','alice')),5)
    def test_duplicate_email_is_not_charged(self):
        self.seed([('vmess','alice','2099-01-01',UUID),('vless','alice','2099-01-01',UUID2)])
        self.raw={'alice':100};self.assertEqual(self.b.checkpoint(),{});self.assertFalse(self.b.usage('vmess','alice').exists())
    def test_renew_preserves_secret_usage_and_no_restart(self):
        self.b.add('vmess','alice','2099-01-01',UUID,2,1);self.raw={'alice':25};self.b.checkpoint();self.calls=[]
        old=x.parse_config(self.b.config());self.b.renew('vmess','alice','2099-01-01','2099-02-01',3,4)
        self.assertEqual(x.parse_config(self.b.config()),old);self.assertEqual(self.restarts(),0);self.assertEqual(x.number(self.b.usage('vmess','alice')),25)
        self.assertIn(UUID,self.b.db('vmess').read_text());self.assertEqual(x.number(self.b.ipcap('vmess','alice')),4)
        with self.assertRaises(ValueError):self.b.renew('vmess','alice','2099-01-01','2099-03-01',3,4)
    def test_batch_quota_lock_one_query_one_restart(self):
        self.seed([('vmess','alice','2099-01-01',UUID),('vless','bob','2099-01-01',UUID2)])
        for p,u in [('vmess','alice'),('vless','bob')]:x.atomic(self.b.cap(p,u),'10\n')
        self.raw={'alice':20,'bob':25};events=self.b.check();self.assertEqual(len(events),2);self.assertEqual(self.restarts(),1);self.assertEqual(self.queries(),1)
        self.assertEqual(x.accounts(self.b.config()),{});self.assertIn('alice',self.b.path('etc/xray/.lock.db').read_text());self.assertEqual(x.number(self.b.usage('vless','bob')),25)
    def test_unlock_preserves_usage(self):
        self.b.add('vmess','alice','2099-01-01',UUID,2,1);self.raw={'alice':25};self.b.remove([('vmess','alice')],lock=True)
        self.b.unlock('vmess','alice');self.assertEqual(x.accounts(self.b.config())['vmess','alice'][0][2],UUID);self.assertEqual(x.number(self.b.usage('vmess','alice')),25)
    def test_expire_batch_noop_and_exact_username(self):
        self.seed([('vmess','alice','2000-01-01',UUID),('vmess','alice.1','2099-01-01',UUID2),('trojan','bob','2000-01-01',UUID)])
        x.atomic(self.b.ipcap('vmess','alice.1'),'7\n');self.assertEqual(self.b.remove([('vmess','alice'),('trojan','bob')]),2)
        self.assertEqual(self.restarts(),1);self.assertIn(('vmess','alice.1'),x.accounts(self.b.config()));self.assertEqual(x.number(self.b.ipcap('vmess','alice.1')),7)
        self.assertEqual(self.b.remove([('vmess','alice')]),0);self.assertEqual(self.restarts(),1)
    def test_validation_failure_does_not_mutate(self):
        self.fail_test=True
        with self.assertRaises(RuntimeError):self.b.add('vmess','alice','2099-01-01',UUID,2,1)
        self.assertEqual(self.b.config(),T);self.assertEqual(self.restarts(),0);self.assertFalse(self.b.db('vmess').exists())
    def test_restart_failure_restores_config_and_metadata(self):
        self.b.add('vmess','alice','2099-01-01',UUID,2,1);old=self.b.config();db=self.b.db('vmess').read_bytes();self.calls=[];self.fail_restart=True
        with self.assertRaises(RuntimeError):self.b.remove([('vmess','alice')])
        self.assertEqual(self.b.config(),old);self.assertEqual(self.b.db('vmess').read_bytes(),db);self.assertEqual(self.restarts(),2);self.assertEqual(x.number(self.b.ipcap('vmess','alice')),1)
    def test_ip_parse_exact_ipv6_loopback_and_stale(self):
        now=dt.datetime.now();fmt=lambda t:t.strftime('%Y/%m/%d %H:%M:%S')
        rows=[f'{fmt(now)} from tcp:192.0.2.1:9 accepted tcp:foo:443 [x] email: alice',f'{fmt(now)} from [2001:db8::1]:10 accepted tcp:foo:443 [x] email: alice',f'{fmt(now)} from 127.0.0.1:2 accepted tcp:foo:443 [x] email: alice',f'{fmt(now-dt.timedelta(minutes=5))} from 192.0.2.9:1 accepted tcp:foo:443 [x] email: alice',f'{fmt(now)} from 192.0.2.2:1 accepted tcp:foo:443 [x] email: alice2']
        found=x.log_ips(rows,now-dt.timedelta(seconds=60));self.assertEqual(found['alice'],{'192.0.2.1','2001:db8::1'});self.assertEqual(found['alice2'],{'192.0.2.2'})
    def test_stats_parser_refuses_invalid(self):
        with self.assertRaises(ValueError):x.stat_values('{"stat":[{"name":"user>>>a>>>traffic>>>downlink","value":-1}]}')
        self.assertEqual(x.stat_values('{"stat":[{"name":"user>>>a>>>traffic>>>downlink","value":"5"}]}'),{'a':5})
    def test_trial_stale_job_no_delete(self):
        self.seed([('vmess','Trial-VM111','2099-01-01',UUID)]);self.assertEqual(self.b.remove([('vmess','Trial-VM111')],expected='2099-01-01',secret=UUID2),0);self.assertEqual(self.restarts(),0)
    def test_set_limit_no_restart(self):
        self.b.add('trojan','alice','2099-01-01',UUID,2,1);self.calls=[];self.b.set_limit('trojan','alice','ip',5);self.assertEqual(x.number(self.b.ipcap('trojan','alice')),5);self.assertEqual(self.restarts(),0)
    def test_no_unnecessary_idle_api(self):
        self.assertEqual(self.b.checkpoint(),{});self.assertEqual(self.queries(),0)
    def test_expired_locked_cleanup_without_restart(self):
        self.seed([('vmess','alice','2000-01-01',UUID)])
        self.b.remove([('vmess','alice')],lock=True);self.calls=[]
        self.assertEqual(self.b.expire_locked('2026-12-14'),1);self.assertEqual(self.restarts(),0)
        self.assertNotIn('alice',self.b.path('etc/xray/.lock.db').read_text())
        self.assertIn(UUID,self.b.path('etc/xray/.userall.db').read_text())
    def test_custom_client_lock_refused(self):
        self.seed([('vless','alice','2099-01-01',UUID)])
        text=self.b.config().replace('"email": "alice"','"flow": "xtls-rprx-vision","email": "alice"')
        x.atomic(self.b.cfg,text)
        with self.assertRaises(ValueError):self.b.remove([('vless','alice')],lock=True)
        self.assertEqual(self.restarts(),0);self.assertEqual(self.b.config(),text)
    def test_shadow_disabled_and_core_account_still_adds(self):
        spec=importlib.util.spec_from_file_location('module_config',R/'Modules/config.py')
        c=importlib.util.module_from_spec(spec);spec.loader.exec_module(c)
        x.atomic(self.b.cfg,c.shadow(T,T,False))
        with self.assertRaises(ValueError):self.b.add('shadowsocks','ss','2099-01-01',UUID,1,1)
        self.b.add('vmess','alice','2099-01-01',UUID,1,1)
        self.assertEqual(len(x.accounts(self.b.config())['vmess','alice']),2)
    def test_menu_delegates(self):
        with zipfile.ZipFile(R/'Cdy/menu.zip') as z:
            for name in ('add-vme','renew-vme','del-vle','lock-vm','unlock-vm','trial-vme','recover-tr','xp','expire-trial','limit-on-off'):
                data=z.read('menu/'+name,pwd=b'HeyHeyMauDecryptYaAwokawok').decode();self.assertIn('kizaru-xray',data,name)
                self.assertNotIn('systemctl restart xray',data,name)
    def test_update_does_not_restart_core(self):
        s=(R/'update.sh').read_text();self.assertNotIn('systemctl restart xray',s);self.assertIn('xray-quota)',s);self.assertIn('kizaru-xray.lock',s)

if __name__=='__main__':unittest.main(verbosity=2)
