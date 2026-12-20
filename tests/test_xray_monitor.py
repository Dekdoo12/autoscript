"""Offline fixture tests, no VPS services, real accounts or Telegram calls."""
import contextlib, datetime, importlib.machinery, importlib.util, json, pathlib, tempfile, unittest, zipfile
from unittest import mock
ROOT=pathlib.Path(__file__).resolve().parents[1]
T=tempfile.TemporaryDirectory()
# Load the shared helper from the same release archive; isolate its storage per fixture.
import sys
with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as _z:
    (pathlib.Path(T.name)/'autoscript_unlock.py').write_bytes(_z.read('menu/autoscript_unlock.py',pwd=b'HeyHeyMauDecryptYaAwokawok'))
sys.path.insert(0,T.name)
import autoscript_unlock
def module(name):
    p=pathlib.Path(T.name)/name
    with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as z:
        p.write_bytes(z.read('menu/'+name,pwd=b'HeyHeyMauDecryptYaAwokawok'))
    loader=importlib.machinery.SourceFileLoader(name,str(p))
    spec=importlib.util.spec_from_loader(name,loader)
    m=importlib.util.module_from_spec(spec); loader.exec_module(m)
    return m
x=module('xray-account')
m=module('ssh-monitor')
BASE=(ROOT/'Cfg/config.json').read_text()
EXP='2030-01-01'
def add(cfg,proto,user,anchors=None):
    marker,a,b,_=x.PROTOS[proto]
    for anchor in anchors or (a,b):
        cfg=cfg.replace('#'+anchor+'\n','#'+anchor+'\n'+marker+' '+user+' '+EXP+'\n'+x.new_payload(proto,user,'5adf1d55-1532-440e-b57b-9cf3d89cbe06'))
    return cfg
class XrayTest(unittest.TestCase):
    def test_lock_unlock_all_protocols(self):
        conf=BASE
        for p in x.PROTOS: conf=add(add(conf,p,'alice'),p,'alice2')
        for p in x.PROTOS:
            nc,db,state,exp=x.plan('lock',p,'alice',conf,None,{})
            self.assertEqual(exp,EXP)
            _,_,entries=x.parse_config(nc)
            self.assertFalse(any(e['proto']==p and e['user']=='alice' for e in entries))
            self.assertEqual(len(entries),10)
            self.assertIsNone(x.plan('lock',p,'alice',nc,db,state))
            restored,db2,state2,_=x.plan('unlock',p,'alice',nc,db,state)
            self.assertCountEqual([(e["anchor"],e["lines"]) for e in x.parse_config(restored)[2]],[(e["anchor"],e["lines"]) for e in x.parse_config(conf)[2]])
            self.assertFalse(state2)
    def test_restore_legacy_and_ws_only(self):
        p='vmess'; marker,a,b,_=x.PROTOS[p]
        cfg=add(BASE,p,'alice',(a,))
        nc,db,state,_=x.plan('lock',p,'alice',cfg,None,{})
        self.assertEqual(x.plan('unlock',p,'alice',nc,db,state)[0],cfg)
        restored=x.plan('unlock',p,'alice',nc,db,{})[0]
        self.assertEqual(len(x.parse_config(restored)[2]),2)
        self.assertIn('","alterId": 0,"email": "alice"',restored)
    def test_ambiguous_and_invalid(self):
        cfg=add(add(BASE,'vmess','alice'),'trojan','alice')
        self.assertEqual(x.owners(cfg,x.parse_config(cfg)[2])['alice'],{'vmess','trojan'})
        with self.assertRaises(x.Failure): x.plan('lock','vmess','../alice',cfg,None,{})
        with self.assertRaises(x.Failure): x.parse_config(cfg.replace('### alice','#! alice',1))
    def set_paths(self,tmp):
        patch=mock.patch.object(autoscript_unlock,"ROOT",tmp/"unlock"); patch.start(); self.addCleanup(patch.stop)
        for n,p in [('CONF',tmp/'config.json'),('DB',tmp/'db'),('STATE',tmp/'state'),('RUNTIME',tmp/'run'),('QUOTAS',tmp/'quota'),('USAGES',tmp/'usage')]:
            patch=mock.patch.object(x,n,p); patch.start(); self.addCleanup(patch.stop)
    def test_success_and_rollback(self):
        with tempfile.TemporaryDirectory() as d:
            tmp=pathlib.Path(d); self.set_paths(tmp)
            cfg=add(BASE,'trojan','alice')
            x.CONF.write_text(cfg)
            (x.QUOTAS/'trojan').mkdir(parents=True); (x.QUOTAS/'trojan'/'alice').write_text('0')
            with mock.patch.object(x,'verify_config',return_value=True),mock.patch.object(x,'active',return_value=True),mock.patch.object(x,'restart',side_effect=[False,True]),mock.patch.object(x,'notify') as note:
                with self.assertRaises(x.Failure): x.change('lock','trojan','alice','CLI')
                self.assertEqual(x.CONF.read_text(),cfg)
                self.assertFalse(x.DB.exists()); self.assertFalse(x.STATE.exists()); note.assert_not_called()
            with mock.patch.object(x,'verify_config',return_value=False),mock.patch.object(x,'notify') as note:
                with self.assertRaises(x.Failure): x.change('lock','trojan','alice','CLI')
                note.assert_not_called()
            with mock.patch.object(x,'verify_config',return_value=True),mock.patch.object(x,'active',return_value=True),mock.patch.object(x,'restart',return_value=True),mock.patch.object(x,'notify') as note:
                self.assertEqual(x.change('lock','trojan','alice','CLI'),0)
                note.assert_called_once_with('xray-lock','trojan','alice','CLI',())
                self.assertEqual(x.change('lock','trojan','alice','CLI'),3)
                self.assertEqual(note.call_count,1)
                self.assertEqual(x.change('unlock','trojan','alice','Bot panel'),0)
                self.assertEqual(x.CONF.read_text(),cfg)
                self.assertEqual(note.call_args.args,('xray-unlock','trojan','alice','Bot panel',()))
    def test_quota_success_only(self):
        with tempfile.TemporaryDirectory() as d:
            tmp=pathlib.Path(d); self.set_paths(tmp)
            x.CONF.write_text(add(BASE,'vless','alice'))
            for base,value in [(x.QUOTAS,100),(x.USAGES,120)]:
                (base/'vless').mkdir(parents=True); (base/'vless'/'alice').write_text(str(value))
            with mock.patch.object(x,'verify_config',return_value=True),mock.patch.object(x,'active',return_value=True),mock.patch.object(x,'restart',return_value=True),mock.patch.object(x,'notify') as note:
                self.assertEqual(x.change('lock','vless','alice','quota',(120,100)),0)
                note.assert_called_once_with('xray-quota-lock','vless','alice','quota',(120,100))
                self.assertEqual((x.USAGES/'vless'/'alice').read_text(),'120')
                self.assertEqual((x.QUOTAS/'vless'/'alice').read_text(),'100')
    def test_ip_overlap_not_switch(self):
        now=datetime.datetime(2026,12,16,12,0,0).timestamp()
        def line(seconds,ip,user='alice'):
            t=datetime.datetime.fromtimestamp(now+seconds).strftime('%Y/%m/%d %H:%M:%S')
            return t+' from tcp:'+ip+':12345 accepted tcp:example.com:443 [in -> out] email: '+user
        log='\n'.join(line(s,ip) for s,ip in [(-50,'1.1.1.1'),(-40,'8.8.8.8'),(-30,'1.1.1.1'),(-20,'8.8.8.8'),(-10,'1.1.1.1'),(-5,'8.8.8.8'),(-30,'127.0.0.1'),(-5,'127.0.0.1')])
        self.assertEqual(x.observed(log,now,{'alice'}),{'alice':2})
        log='\n'.join(line(s,ip) for s,ip in [(-50,'1.1.1.1'),(-38,'1.1.1.1'),(-24,'8.8.8.8'),(-10,'8.8.8.8')])
        self.assertEqual(x.observed(log,now,{'alice'}),{'alice':1})
    def test_message(self):
        with mock.patch.object(m.os,'geteuid',return_value=0),mock.patch.object(m.os,'umask'),mock.patch.object(m,'emit') as emit,mock.patch.object(m.sys,'argv',['ssh-monitor','xray-event','xray-ip-lock','vmess','alice','ip','3','2']):
            self.assertEqual(m.main(),0)
            msg=m.message(emit.call_args.args[0])
            for part in ('VMESS','alice','AUTO LOCK XRAY','Limit IP','3','2'):
                self.assertIn(part,msg)
        e=m.event('xray-quota-lock','alice',1024,1000,origin='Limit kuota'); e['protocol']='trojan'
        self.assertIn('1024 B',m.message(e))
    def test_archives(self):
        with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as z:
            for name in ('lock-vm','unlock-vm','lock-vl','unlock-vl','lock-tr','unlock-tr'):
                for prefix in ('','bot-'):
                    self.assertIn(b'xray-account',z.read('menu/'+prefix+name,pwd=b'HeyHeyMauDecryptYaAwokawok'))
        with zipfile.ZipFile(ROOT/'Bot/bot.zip') as z:
            for name in ('vm','vl','tr'):
                for action in ('lock','unlock'):
                    self.assertIn(b'xray-account',z.read('bot/bot-'+action+'-'+name))
        for name in ('vmip','vlip','trip'):
            self.assertIn('/usr/bin/limit-ip '+name+' --loop',(ROOT/'Fls'/(name+'.service')).read_text())
if __name__=='__main__': unittest.main()
