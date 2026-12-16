"""Regression tests from ZIP archives. No production account, network, systemd or userdel."""
import contextlib, datetime, hashlib, importlib.machinery, importlib.util, json, pathlib, tempfile, unittest, zipfile
from unittest import mock
ROOT=pathlib.Path(__file__).resolve().parents[1]
T=tempfile.TemporaryDirectory()
# Load the shared helper from the same release archive; isolate its storage per fixture.
import sys
with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as _z:
    (pathlib.Path(T.name)/'autoscript_unlock.py').write_bytes(_z.read('menu/autoscript_unlock.py',pwd=b'HeyHeyMauDecryptYaAwokawok'))
sys.path.insert(0,T.name)
import autoscript_unlock
def load(name):
    path=pathlib.Path(T.name)/name
    with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as z: path.write_bytes(z.read('menu/'+name,pwd=b'HeyHeyMauDecryptYaAwokawok'))
    loader=importlib.machinery.SourceFileLoader(name,str(path)); spec=importlib.util.spec_from_loader(name,loader)
    m=importlib.util.module_from_spec(spec); loader.exec_module(m); return m
x=load('xray-account'); s=load('ssh-account-safe'); monitor=load('ssh-monitor'); bp=load('bot-account-patch')
BASE=(ROOT/'Cfg/config.json').read_text()
FUTURE='2099-01-01'; PAST='2000-01-01'; CRED='test-fixture-credential'
def add(cfg,p,u,exp=FUTURE):
    marker,a,b,field=x.DELETE_PROTOS[p]
    for anchor in (a,b):
        obj={field:CRED,'email':u}
        if p=='vmess': obj['alterId']=0
        if p=='shadowsocks': obj['method']='aes-128-gcm'
        if '#'+anchor+'\n' not in cfg: cfg+='\n#'+anchor+'\n'
        cfg=cfg.replace('#'+anchor+'\n','#'+anchor+'\n'+marker+' '+u+' '+exp+'\n},'+json.dumps(obj)[:-1]+'\n')
    return cfg
class Stage1Tests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup); self.root=pathlib.Path(self.tmp.name)
        patch=mock.patch.object(autoscript_unlock,"ROOT",self.root/"unlock"); patch.start(); self.addCleanup(patch.stop)
    def setpaths(self,module,paths):
        for n,p in paths.items():
            pa=mock.patch.object(module,n,self.root/p); pa.start();self.addCleanup(pa.stop)
    def fixture_x(self):
        self.setpaths(x,dict(CONF='config.json',DB='lock.db',STATE='state.json',RUNTIME='run',QUOTAS='etc',USAGES='usage',IP_LIMITS='ips',WEB='web',HISTORY='history'))
        for p in x.DELETE_PROTOS:
            for path in (x.QUOTAS/p,x.USAGES/p,x.IP_LIMITS/p/'ip'):
                path.mkdir(parents=True,exist_ok=True)
        x.WEB.mkdir()
    def test_delete_exact_no_other_protocol(self):
        self.fixture_x()
        cfg=BASE
        for p in x.DELETE_PROTOS:
            for u in ('alice','alice2'): cfg=add(cfg,p,u)
        x.CONF.write_text(cfg)
        for p in x.DELETE_PROTOS:
            (x.QUOTAS/p/('.'+p+'.db')).write_text('### alice '+FUTURE+' '+CRED+'\n### alice2 '+FUTURE+' '+CRED+'\n')
            for u in ('alice','alice2'):
                for path in (x.QUOTAS/p/u,x.USAGES/p/u,x.IP_LIMITS/p/'ip'/u,x.WEB/(p+'-'+u+'.txt')):
                    path.write_text('test')
        for proto in ('trojan','vmess','vless','shadowsocks'):
            with mock.patch.object(x,'verify_config',return_value=True),mock.patch.object(x,'active',return_value=True),mock.patch.object(x,'restart',return_value=True) as restart:
                self.assertEqual(x.delete_accounts('manual',proto,'alice'),0)
                self.assertEqual(restart.call_count,1)
            self.assertFalse((x.IP_LIMITS/proto/'ip'/'alice').exists())
            self.assertTrue((x.IP_LIMITS/proto/'ip'/'alice2').exists())
            self.assertTrue((x.QUOTAS/proto/('.'+proto+'.db')).read_text().startswith('### alice2 '))
            entries=x.parse_config(x.CONF.read_text(),include_ss=True)[2]
            self.assertFalse(any(e['proto']==proto and e['user']=='alice' for e in entries))
            self.assertTrue(any(e['proto']==proto and e['user']=='alice2' for e in entries))
            if proto=='trojan': self.assertTrue((x.IP_LIMITS/'vless'/'ip'/'alice').exists())
    def test_expire_all_active_locked_and_batch(self):
        self.fixture_x()
        cfg=add(add(add(BASE,'vmess','expired',PAST),'vless','expired2',PAST),'trojan','current')
        cfg,db,state,_=x.plan('lock','vmess','expired',cfg,None,{})
        x.CONF.write_text(cfg);x.DB.write_text(db);x.STATE.write_text(json.dumps(state))
        with mock.patch.object(x,'verify_config',return_value=True),mock.patch.object(x,'active',return_value=True),mock.patch.object(x,'restart',return_value=True) as restart:
            self.assertEqual(x.delete_accounts('expired'),0)
            self.assertEqual(restart.call_count,1)
        self.assertNotIn('expired',x.DB.read_text());self.assertFalse(json.loads(x.STATE.read_text()))
        self.assertEqual({e['user'] for e in x.parse_config(x.CONF.read_text())[2]},{'current'})
    def test_expired_unlock_rejected(self):
        cfg=add(BASE,'vmess','expired',PAST)
        new,db,state,_=x.plan('lock','vmess','expired',cfg,None,{})
        with self.assertRaises(x.Failure): x.plan('unlock','vmess','expired',new,db,state)
        with self.assertRaises(x.Failure): x.plan('unlock','vmess','expired',new,db,{})
        with mock.patch.object(monitor,'vpn_user',return_value=True),mock.patch.object(monitor,'account_not_expired',return_value=False),mock.patch.object(monitor,'RUNTIME',self.root/'runtime'),mock.patch.object(monitor.subprocess,'run') as run:
            self.assertEqual(monitor.account_change('unlock','alice','CLI'),1);run.assert_not_called()
    def test_rollback_preserves_limit(self):
        self.fixture_x(); cfg=add(BASE,'trojan','alice');x.CONF.write_text(cfg)
        path=x.IP_LIMITS/'trojan'/'ip'/'alice';path.write_text('2')
        with mock.patch.object(x,'verify_config',return_value=True),mock.patch.object(x,'active',return_value=True),mock.patch.object(x,'restart',side_effect=[False,True]):
            with self.assertRaises(x.Failure): x.delete_accounts('manual','trojan','alice')
        self.assertEqual(x.CONF.read_text(),cfg);self.assertEqual(path.read_text(),'2')
    def test_stale_trial_job(self):
        cfg=add(BASE,'vmess','Trial-VM123')
        with self.assertRaises(x.Failure): x.delete_plan(cfg,None,{},'trial','vmess','Trial-VM123',PAST)
        with self.assertRaises(x.Failure): x.delete_plan(cfg,None,{},'trial','vmess','Trial-VM123',FUTURE,'0'*64)
        self.assertIsNotNone(x.delete_plan(cfg,None,{},'trial','vmess','Trial-VM123',FUTURE,hashlib.sha256(CRED.encode()).hexdigest()))
        self.assertIsNone(x.delete_plan(add(BASE,'vmess','Trial-Premium'),None,{},'trials'))
    def fixture_s(self):
        self.setpaths(s,dict(DB='ssh.db',SHADOW='shadow',LIMIT='ip',USAGE='usage',QUOTA='quota',WEB='web',HISTORY='history',RUNTIME='run'))
        for p in (s.LIMIT,s.USAGE,s.QUOTA,s.WEB):p.mkdir()
        s.DB.write_text('#ssh# alice testpass 0 2 Jan 01, 2099\n#ssh# alice2 testpass 0 2 Jan 01, 2099\n')
        s.SHADOW.write_text('alice:!:1:0:99999:7::1:\nalice2:!:1:0:99999:7::99999:\n')
    def test_ssh_protected(self):
        self.fixture_s()
        fake=mock.Mock(pw_uid=1001,pw_gid=1001,pw_shell='/bin/bash')
        with mock.patch.object(s.pwd,'getpwnam',return_value=fake):
            with self.assertRaises(s.Failure):s.identity('alice',s.records(s.read(s.DB)))
        fake.pw_shell='/bin/false'
        with mock.patch.object(s.pwd,'getpwnam',return_value=fake),mock.patch.object(s.pwd,'getpwall',return_value=[fake]),mock.patch.object(s.os,'getgrouplist',return_value=[27]),mock.patch.object(s.grp,'getgrgid',return_value=mock.Mock(gr_name='sudo')):
            with self.assertRaises(s.Failure):s.identity('alice',s.records(s.read(s.DB)))
        with mock.patch.object(s.pwd,'getpwnam',return_value=fake):
            with self.assertRaises(s.Failure):s.identity('root',{})
            with self.assertRaises(s.Failure):s.identity('unregistered',{})
    def test_ssh_delete_preserves_other_user(self):
        self.fixture_s()
        for u in ('alice','alice2'): (s.LIMIT/u).write_text('2')
        p=mock.Mock(pw_uid=1001)
        with mock.patch.object(s,'identity',return_value=p),mock.patch.object(s,'run',return_value=0),mock.patch.object(s,'exists',return_value=False):
            self.assertEqual(s.delete('alice','expired'),0)
        self.assertFalse((s.LIMIT/'alice').exists());self.assertTrue((s.LIMIT/'alice2').exists())
        self.assertEqual(set(s.records(s.DB.read_text())),{'alice2'})
    def test_ssh_delete_failure_no_cleanup(self):
        self.fixture_s();(s.LIMIT/'alice').write_text('2')
        with mock.patch.object(s,'identity',return_value=mock.Mock(pw_uid=1001)),mock.patch.object(s,'run',return_value=1),mock.patch.object(s,'exists',return_value=True),mock.patch.object(s.time,'sleep'):
            with self.assertRaises(s.Failure):s.delete('alice')
        self.assertTrue((s.LIMIT/'alice').exists());self.assertIn('alice',s.records(s.DB.read_text()))
    def test_ssh_renew_exact_record_and_no_unlock(self):
        self.fixture_s()
        exp=(datetime.date.today()+datetime.timedelta(days=30)-datetime.date(1970,1,1)).days
        with mock.patch.object(s,'identity',return_value=mock.Mock()),mock.patch.object(s,'expiry',side_effect=[1,exp]),mock.patch.object(s,'run',return_value=0) as run:
            self.assertEqual(s.renew('alice','30'),0)
            self.assertEqual(run.call_args.args[0][0],'chage')
            self.assertEqual(run.call_count,1)
        self.assertTrue(any(line.startswith('#ssh# alice2 ') and 'Jan 01, 2099' in line for line in s.DB.read_text().splitlines()))
    def test_bot_callbacks_package(self):
        with zipfile.ZipFile(ROOT/'Bot/kyt.zip') as z:
            for module,cmds in bp.MODULES.items():
                source=z.read('kyt/modules/'+module+'.py').decode()
                self.assertEqual(bp.patch(source,cmds),source)
                for c in cmds:self.assertIn(repr(c),source)
        with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as z:
            for n in ('del-vme','del-vle','del-tro','del-ssr','del-ssh','xp','delexp','bot-del-ssh','bot-del-vme','bot-del-vle','bot-del-tro'):
                content=z.read('menu/'+n,pwd=b'HeyHeyMauDecryptYaAwokawok')
                self.assertNotIn(b'rm -rf',content)
if __name__=='__main__': unittest.main()
