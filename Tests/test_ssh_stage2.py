"""Isolated SSH tests; no real VPS service, network request, account or session is touched."""
import datetime as dt
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT=Path(__file__).resolve().parents[1]
BASE=Path('/mnt/data/autoscript-stage1-refined-stage4-github.zip')
def load(name,file):
    spec=importlib.util.spec_from_file_location(name,ROOT/'Fls'/file)
    mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod);return mod
S=load('ssh_sessions','ssh-sessions.py');P=load('ssh_profile','ssh-profile.py')
PASS=b'HeyHeyMauDecryptYaAwokawok'

def script(name):
    with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as z: return z.read('menu/'+name,pwd=PASS).decode()

def proc_fixture():
    return {10:(1,10,'sshd',0,'sshd: listener'),11:(10,100,'sshd',0,'sshd: alice [priv]'),12:(11,110,'sshd',1001,'sshd: alice@notty'),13:(10,200,'sshd-session',0,'sshd-session: alice [priv]'),14:(13,210,'sshd-session',1001,'sshd-session: alice@notty'),15:(10,150,'sshd',0,'sshd: root [priv]'),16:(15,160,'sshd',0,'sshd: root@pts/0'),17:(10,180,'sshd',0,'sshd: alice [priv]'),18:(17,181,'sshd',104,'sshd: alice [net]'),20:(1,10,'dropbear',0,'dropbear -F'),21:(20,300,'dropbear',0,'dropbear -F'),22:(20,400,'dropbear',1001,'dropbear -F')}

class SessionsTests(unittest.TestCase):
    def test_managed_only(self):
        with tempfile.TemporaryDirectory() as d:
            d=Path(d); pw=d/'passwd'; db=d/'db'; limits=d/'limits'; limits.mkdir()
            pw.write_text('root:x:0:0::/root:/bin/bash\nalice:x:1001:1001::/home/alice:/bin/false\ntrial:x:1002:1002::/home/trial:/usr/sbin/nologin\nadmin:x:1003:1003::/home/admin:/bin/bash\nunknown:x:1004:1004::/home/unknown:/bin/false\nnobody:x:65534:65534::/:/bin/false\n')
            db.write_text('#ssh# alice placeholder 0 2 2099-01-01\n#ssh# root\n#ssh# admin\n#ssh# nobody\n')
            (limits/'trial').write_text('2');(limits/'unknown').symlink_to(limits/'trial')
            self.assertEqual(S.account_map(pw,db,limits),{'alice':1001,'trial':1002})
    def test_auth_ipv4_ipv6(self):
        self.assertEqual(S.parse_auth('dropbear[21]: Password auth succeeded for \'alice\' from [2001:db8::1]:1234'),(21,'alice','2001:db8::1','dropbear'))
        self.assertEqual(S.parse_auth('sshd-session[13]: Accepted publickey for alice from 192.0.2.8 port 9922 ssh2'),(13,'alice','192.0.2.8','sshd'))
        self.assertIsNone(S.parse_auth('sshd[11]: Failed password for alice from 192.0.2.8 port 99'))
    def test_timestamps(self):
        now=dt.datetime(2026,1,2)
        self.assertEqual(S.parse_time('Dec 31 23:59:50 host sshd[11]: Accepted',now),dt.datetime(2025,12,31,23,59,50).timestamp())
        self.assertEqual(S.parse_time('2026-01-02T01:02:03+00:00 host',now),dt.datetime.fromisoformat('2026-01-02T01:02:03+00:00').timestamp())
    def test_candidates_dedup_and_admin_and_preauth(self):
        p=proc_fixture(); records=[]
        for pid,user in ((11,'alice'),(13,'alice'),(15,'root'),(17,'alice'),(10,'alice'),(99,'alice')):
            records.append((1010,f'sshd[{pid}]: Accepted password for {user} from 127.0.0.1 port 9876',False))
        records.append(records[0]); records.append((1000,'sshd[13]: Accepted password for alice from 127.0.0.1 port 9876',False))
        self.assertEqual({s[0] for s in S.candidates(p,{'alice':1001},records,1000,100)},{11,13})
    def test_dropbear_root_requires_trusted_journal(self):
        p=proc_fixture(); records=[(1010,"dropbear[21]: Password auth succeeded for 'alice' from 127.0.0.1:1234",False),(1010,"dropbear[22]: Password auth succeeded for 'alice' from 127.0.0.1:1234",False),(1010,"dropbear[20]: Password auth succeeded for 'alice' from 127.0.0.1:1234",True)]
        self.assertEqual({s[0] for s in S.candidates(p,{'alice':1001},records,1000,100)},{22})
        records[0]=(records[0][0],records[0][1],True)
        self.assertEqual({s[0] for s in S.candidates(p,{'alice':1001},records,1000,100)},{21,22})
    def test_pid_reuse_stale_log(self):
        p=proc_fixture(); rec=[(1001,"dropbear[21]: Password auth succeeded for 'alice' from 127.0.0.1:1234",True)]
        self.assertEqual(S.candidates(p,{'alice':1001},rec,1000,100),[])
    def test_per_user_limits_and_global(self):
        items=[(i,'alice','127.0.0.1','sshd',i) for i in (1,2,3)]+[(4,'bob','127.0.0.1','dropbear',4)]
        self.assertEqual([s[0] for s in S.excess(items,lookup=lambda u:2)],[3])
        self.assertEqual([s[0] for s in S.excess(items,1,lambda u:2)],[3,2])
        self.assertEqual(list(S.excess(items,lookup=lambda u:None)),[])
    def test_limit_validation(self):
        with tempfile.TemporaryDirectory() as d:
            d=Path(d); self.assertEqual(S.limit_for('alice',d),2)
            for val in ('0','-1','1; reboot','08','1000000','2\n3'):
                (d/'alice').write_text(val);self.assertIsNone(S.limit_for('alice',d))
            (d/'alice').write_text('3\n');self.assertEqual(S.limit_for('alice',d),3)
            (d/'bob').symlink_to(d/'alice');self.assertIsNone(S.limit_for('bob',d))
    @unittest.skipUnless(hasattr(os,'pidfd_open'),'pidfd API unavailable')
    def test_terminate_only_session_and_child(self):
        p=proc_fixture();s=(11,'alice','127.0.0.1','sshd',100)
        with patch.object(S.os,'pidfd_open',side_effect=lambda pid:pid+100) as op,patch.object(S,'read_proc',side_effect=lambda pid:p[pid]),patch.object(S.signal,'pidfd_send_signal') as sig,patch.object(S.os,'close'):
            self.assertTrue(S.terminate(s,p));self.assertEqual([a.args[0] for a in op.call_args_list],[11,12]);self.assertEqual([a.args[0] for a in sig.call_args_list],[112,111])
    @unittest.skipUnless(hasattr(os,'pidfd_open'),'pidfd API unavailable')
    def test_recheck_refuses_changed_process(self):
        p=proc_fixture();s=(11,'alice','127.0.0.1','sshd',100)
        with patch.object(S.os,'pidfd_open',return_value=111),patch.object(S,'read_proc',return_value=None),patch.object(S.signal,'pidfd_send_signal') as sig,patch.object(S.os,'close'):
            self.assertFalse(S.terminate(s,p));sig.assert_not_called()
    def test_empty_session_snapshot_no_logs(self):
        with patch.object(S,'process_snapshot',return_value={}),patch.object(S,'auth_records') as logs:
            self.assertEqual(S.snapshot({'alice':1001}),([],{}));logs.assert_not_called()

class IntegrationTests(unittest.TestCase):
    def test_stock_profiles_only(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'profile'
            for stock in P.STOCKS:
                p.write_bytes(stock);p.chmod(0o640)
                self.assertTrue(P.migrate(p));self.assertEqual(p.read_text(),P.NEW);self.assertEqual(p.stat().st_mode&0o777,0o640);self.assertFalse(P.migrate(p))
            p.write_text('export CUSTOM=1\nmenu\n');self.assertFalse(P.migrate(p));self.assertEqual(p.read_text(),'export CUSTOM=1\nmenu\n')
            q=p.with_name('link');q.symlink_to(p);self.assertFalse(P.migrate(q))
    def test_wrappers_safe_and_arguments(self):
        with tempfile.TemporaryDirectory() as d:
            d=Path(d); mock=d/'mock';mock.write_text('#!/bin/bash\nprintf "%s\\n" "$*"\n');mock.chmod(0o755)
            for name,args,expected in [('tendang',['3'],'enforce 3'),('tendang',[],'enforce 1'),('limitssh-ip',[],'enforce'),('mullog',[],'enforce')]:
                f=d/name;f.write_text(script(name).replace('/usr/local/sbin/kizaru-ssh-sessions',str(mock)))
                r=subprocess.run(['bash',str(f),*args],capture_output=True,text=True);self.assertEqual(r.returncode,0);self.assertEqual(r.stdout.strip(),expected)
    def test_menu_archive_syntax(self):
        for name in ('tendang','limitssh-ip','mullog','cek-ssh','ceklim','cek-multilogin','m-ssh','auto-kill','Lt-on-off','fixws-epro'):
            r=subprocess.run(['bash','-n'],input=script(name),text=True,capture_output=True);self.assertEqual(r.returncode,0,name+': '+r.stderr)
    def test_cron_one_minute_preserves_entered_limit(self):
        with tempfile.TemporaryDirectory() as d:
            d=Path(d);cron=d/'cron';cron.mkdir();bin=d/'bin';bin.mkdir()
            for name in ('clear','sleep','menu'):
                f=bin/name;f.write_text('#!/bin/bash\nexit 0\n');f.chmod(0o755)
            f=d/'auto';f.write_text(script('auto-kill').replace('/etc/cron.d',str(cron)))
            env=dict(os.environ,PATH=str(bin)+':'+os.environ['PATH'])
            r=subprocess.run(['bash',str(f)],input='1\n5\n\n',env=env,capture_output=True,text=True);self.assertEqual(r.returncode,0,r.stderr);self.assertIn('tendang 5',(cron/'limitssh-ip').read_text())
            old=(cron/'limitssh-ip').read_bytes();r=subprocess.run(['bash',str(f)],input='1\n0\n',env=env,capture_output=True,text=True);self.assertNotEqual(r.returncode,0);self.assertEqual((cron/'limitssh-ip').read_bytes(),old)
    def test_update_does_not_reload_live_ssh_or_ws(self):
        text=(ROOT/'update.sh').read_text();self.assertNotRegex(text,r'systemctl (?:restart|reload|stop) (?:ssh|sshd|dropbear|ws)(?:\s|$)');self.assertIn('paths+=(root/.profile)',text);self.assertIn('root/.profile|',(ROOT/'Security/backup-manager').read_text())
    def test_ws_repair_verified_and_no_remote_fetch(self):
        text=(ROOT/'Fls/ssh-ws-repair').read_text();self.assertIn('sha256sum --strict --quiet -c',text);self.assertIn('kizaru-backup create ssh-ws-repair',text);self.assertNotRegex(text,r'\b(?:wget|curl)\b');self.assertIn('cmp -s',text);self.assertIn('trap rollback EXIT',text)
    @unittest.skipUnless(os.geteuid()==0,'root-only isolated repair fixture')
    def test_ws_repair_simulated(self):
        import hashlib
        for mode in ('unchanged','success','restart_failure','tamper'):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as d:
                d=Path(d); fake=d/'root'; cache=fake/'opt/kizaru-modules'; bin=d/'bin'; bin.mkdir(); log=d/'trace'; fail=d/'fail'
                for path,data in {'Fls/ws':b'new-binary','Fls/ws.service':b'new unit','Cfg/tun.conf':b'template','Modules/config.py':b'placeholder'}.items():
                    f=cache/path; f.parent.mkdir(parents=True,exist_ok=True);f.write_bytes(data)
                manifest=cache/'Security/SHA256SUMS';manifest.parent.mkdir();manifest.write_text(''.join(hashlib.sha256((cache/p).read_bytes()).hexdigest()+'  '+p+'\n' for p in ('Fls/ws','Fls/ws.service','Cfg/tun.conf','Modules/config.py')))
                original=b'new-binary' if mode=='unchanged' else b'old-binary'
                for path,data in {'usr/bin/ws':original,'usr/bin/tun.conf':b'custom-config','etc/systemd/system/ws.service':b'custom-unit'}.items():
                    f=fake/path;f.parent.mkdir(parents=True,exist_ok=True);f.write_bytes(data)
                if mode=='tamper': (cache/'Fls/ws').write_bytes(b'tamper')
                (fake/'run/lock').mkdir(parents=True)
                fakecmds={
                    'systemctl': "#!/bin/bash\nprintf '%s\\n' \"$*\" >> \"$TRACE\"\nif [[ $1 == restart && $MODE == restart_failure && ! -e $FAIL ]]; then touch \"$FAIL\"; exit 1; fi\nexit 0\n",
                    'kizaru-backup': "#!/bin/bash\necho backup >> \"$TRACE\"\necho fixture-backup\n",
                    'sleep': '#!/bin/bash\nexit 0\n',
                    'service-manager': '#!/bin/bash\nexit 1\n'}
                for name,code in fakecmds.items():
                    f=bin/name;f.write_text(code);f.chmod(0o755)
                src=(ROOT/'Fls/ssh-ws-repair').read_text()
                # Rewrite every live absolute path and dynamic path /$p to the fixture.
                for path in ('/opt/kizaru-modules','/run/lock','/usr/bin/ws','/usr/bin/tun.conf','/etc/systemd/system/ws.service'):
                    src=src.replace(path,str(fake)+path)
                src=src.replace(' /$p',' '+str(fake)+'/$p').replace('"/$p"','"'+str(fake)+'/$p"')
                f=d/'repair';f.write_text(src)
                env=dict(os.environ,PATH=str(bin)+':'+os.environ['PATH'],TRACE=str(log),FAIL=str(fail),MODE=mode)
                r=subprocess.run(['bash',str(f)],env=env,capture_output=True,text=True,timeout=10)
                trace=log.read_text() if log.exists() else ''
                self.assertEqual(r.returncode==0,mode in ('unchanged','success'),r.stdout+r.stderr)
                self.assertEqual((fake/'usr/bin/ws').read_bytes(),b'new-binary' if mode in ('success','unchanged') else original)
                self.assertEqual((fake/'usr/bin/tun.conf').read_bytes(),b'custom-config')
                self.assertEqual((fake/'etc/systemd/system/ws.service').read_bytes(),b'custom-unit')
                self.assertEqual(trace.count('restart ws'),{'unchanged':0,'success':1,'restart_failure':2,'tamper':0}[mode])
                self.assertEqual('backup' in trace,mode in ('success','restart_failure'))
    def test_unchanged_xray_and_ws_binary(self):
        # Baseline is optional; Modules/config.py is now covered by stage-3 refined SS tests.
        if not BASE.is_file(): self.skipTest('baseline ZIP not present')
        with zipfile.ZipFile(BASE) as z:
            for name in ('Cfg/config.json','Fls/ws'):
                self.assertEqual((ROOT/name).read_bytes(),z.read('v5-main/'+name),name)

if __name__=='__main__': unittest.main(verbosity=2)
