"""Offline fixtures, not a live daemon or OS integration test."""
import datetime as dt
import importlib.machinery as machinery
import importlib.util
import gzip
import io
import contextlib
from unittest import mock
import json
import tempfile
import time
import unittest
import zipfile
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
TEMP=tempfile.TemporaryDirectory()
with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as archive:
    data=archive.read('menu/ssh-sessions',pwd=b'HeyHeyMauDecryptYaAwokawok')
helper=Path(TEMP.name)/'ssh_sessions.py'
helper.write_bytes(data)
spec=importlib.util.spec_from_loader('ssh_sessions', machinery.SourceFileLoader('ssh_sessions',str(helper)))
s=importlib.util.module_from_spec(spec)
spec.loader.exec_module(s)

class CompatibilityTests(unittest.TestCase):
    def setUp(self):
        self.now=time.time()
    def test_old_syslog(self):
        stamp=dt.datetime.fromtimestamp(self.now).strftime('%b %d %H:%M:%S')
        line=stamp+" vps dropbear[123]: Password auth succeeded for 'alice' from 192.0.2.5:43210"
        self.assertEqual(s.log_record(line,self.now)[:4],('dropbear',123,'alice','192.0.2.5'))
    def test_iso_syslog_and_ipv6(self):
        stamp=dt.datetime.fromtimestamp(self.now,dt.timezone.utc).isoformat()
        line=stamp+" vps dropbear[123]: Pubkey auth succeeded for 'alice' from [2001:db8::1]:12345"
        self.assertEqual(s.log_record(line,self.now)[:4],('dropbear',123,'alice','2001:db8::1'))
    def test_journald_openssh(self):
        obj={'SYSLOG_IDENTIFIER':'sshd','_PID':'500','MESSAGE':'Accepted publickey for bob from 192.0.2.9 port 33211 ssh2: RSA SHA256:test','__REALTIME_TIMESTAMP':str(int(self.now*1e6))}
        self.assertEqual(s.journal_record(json.dumps(obj))[:4],('openssh',500,'bob','192.0.2.9'))
        obj['SYSLOG_IDENTIFIER']='sshd-session'
        obj['MESSAGE']='Accepted keyboard-interactive/pam for bob from 2001:db8::3 port 33211 ssh2'
        self.assertEqual(s.journal_record(json.dumps(obj))[:4],('openssh',500,'bob','2001:db8::3'))
    def test_stale_and_duplicate(self):
        live={123:('dropbear',self.now-10,'dropbear'), 500:('openssh',self.now-30,'sshd: bob [priv]')}
        rows=[('dropbear',123,'alice','192.0.2.5',self.now-9),
              ('dropbear',123,'alice','192.0.2.5',self.now-9),
              ('dropbear',123,'old','192.0.2.6',self.now-10000),
              ('openssh',500,'fake','192.0.2.7',self.now-20),
              ('openssh',500,'bob','192.0.2.9',self.now-20),
              ('openssh',999,'bob','192.0.2.9',self.now-20)]
        self.assertEqual([(r[1],r[2]) for r in s.active(rows,live)],[(123,'alice'),(500,'bob')])
    def test_vpn_formats(self):
        v1=['OpenVPN CLIENT LIST','Updated,Wed Dec 16 12:00:00 2026','Common Name,Real Address,Bytes Received,Bytes Sent,Connected Since','alice,192.0.2.5:555,10,20,Wed Dec 16 11:00:00 2026','ROUTING TABLE','Virtual Address,Common Name,Real Address,Last Ref','10.8.0.1,alice,192.0.2.5:555,x']
        v2=['CLIENT_LIST,bob,[2001:db8::3]:123,10.8.0.2,,100,200,Wed Dec 16 11:00:00 2026,0,bob']
        self.assertEqual(list(s.vpn_rows(v1,'openvpn-tcp'))[0][:4],('openvpn-tcp','-','alice','192.0.2.5'))
        self.assertEqual(list(s.vpn_rows(v2,'openvpn-udp'))[0][:4],('openvpn-udp','-','bob','2001:db8::3'))
        self.assertEqual(len(list(s.vpn_rows(v2[0].replace(',','\t').splitlines(),'openvpn-udp'))),1)
    def test_invalid_auth(self):
        self.assertIsNone(s.record('sshd',123,'Failed password for user from 192.0.2.5 port 22',self.now))
        self.assertIsNone(s.record('sshd',123,'Accepted password for user from bad-ip port 22',self.now))
        self.assertFalse(s.managed('root'))
        self.assertFalse(s.managed('../root'))
    def test_install_update_include_shared_helper(self):
        self.assertIn('menu/ssh-sessions',(ROOT/'v5.sh').read_text())
        self.assertIn('menu/ssh-sessions',(ROOT/'update.sh').read_text())
        with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as z:
            for name in ('cek-ssh','cek-multilogin','tendang','limitssh-ip','bot-ceklim','bot-cek-login-ssh'):
                self.assertIn('/usr/local/sbin/ssh-sessions',z.read('menu/'+name,pwd=b'HeyHeyMauDecryptYaAwokawok').decode())

    def test_vnstat_json(self):
        with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as archive:
            path=Path(TEMP.name)/'vnstat_summary.py'
            path.write_bytes(archive.read('menu/vnstat-summary',pwd=b'HeyHeyMauDecryptYaAwokawok'))
        spec=importlib.util.spec_from_file_location('vnstat_summary',path)
        mod=importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        today=dt.date(2026,12,16)
        obj={'jsonversion':'2','interfaces':[{'traffic':{'day':[{'date':{'year':2026,'month':12,'day':16},'rx':1024,'tx':1024}], 'month':[{'date':{'year':2026,'month':12},'rx':2048,'tx':1024}]}}]}
        self.assertEqual(mod.totals(obj,today),[None,2048,3072])
        self.assertEqual(mod.format_bytes(2048),'2.0 KiB')
        obj['jsonversion']='1'
        self.assertEqual(mod.totals(obj,today),[None,2097152,3145728])

    def test_bounded_large_log(self):
        with tempfile.TemporaryDirectory() as d:
            path=Path(d)/'auth.log'
            stamp=dt.datetime.fromtimestamp(self.now,dt.timezone.utc).isoformat()
            bad=(stamp+' vps sshd[99999]: Failed password for invalid user x from 192.0.2.5 port 123 ssh2\n').encode()
            line=(stamp+" vps dropbear[123]: Password auth succeeded for 'alice' from 192.0.2.9:12345\n").encode()
            with path.open('wb') as f:
                for _ in range(24):
                    f.write(bad*10000)
                # Successful login near the end of a large, noisy log.
                f.write(line)
            live={123:('dropbear',self.now-10,'dropbear')}
            found={}
            start=time.monotonic()
            self.assertTrue(s.collect_files(live,found,[str(path)],start+2,max_bytes=1024*1024))
            elapsed=time.monotonic()-start
            self.assertEqual(found[123][:4],('dropbear',123,'alice','192.0.2.9'))
            self.assertLess(elapsed,2.0)
            print('Log fixture:',path.stat().st_size,'bytes; found in %.4fs'%elapsed)

    def test_rotated_gzip_and_block_boundaries(self):
        with tempfile.TemporaryDirectory() as d:
            stamp=dt.datetime.fromtimestamp(self.now,dt.timezone.utc).isoformat()
            good=(stamp+' vps sshd[500]: Accepted password for bob from 2001:db8::8 port 12345 ssh2\n').encode()
            # Construct complete auth records spanning chunk boundaries.
            content=(b'noise\n' * 100) + good + b'noise\n'*100
            live={500:('openssh',self.now-20,'sshd: bob [priv]')}
            for filename in ('auth.log.1','auth.log.2.gz'):
                path=Path(d)/filename
                if filename.endswith('.gz'):
                    with gzip.open(path,'wb') as f: f.write(content)
                else: path.write_bytes(content)
                found={}
                with mock.patch.object(s,'BLOCK',64):
                    s.collect_files(live,found,[str(path)],time.monotonic()+2)
                self.assertEqual(found[500][2:4],('bob','2001:db8::8'))

    def test_missing_auth_limited_read(self):
        with tempfile.TemporaryDirectory() as d:
            path=Path(d)/'auth.log'
            path.write_bytes(b'not an authentication event\n' * 100000)
            found={}
            live={123:('dropbear',self.now-10,'dropbear')}
            start=time.monotonic()
            self.assertTrue(s.collect_files(live,found,[str(path)],start+1,max_bytes=65536))
            self.assertEqual(found,{})
            self.assertLess(time.monotonic()-start,1)

    def test_incomplete_enforcement_fails_closed(self):
        row=('dropbear',123,'alice','192.0.2.5',self.now)
        with mock.patch.object(s,'scan',return_value=([row],True,False)), mock.patch.object(s.sys,'argv',['ssh-sessions','over']), mock.patch.object(s,'managed',side_effect=AssertionError('must not enforce')), contextlib.redirect_stderr(io.StringIO()) as stderr:
            self.assertEqual(s.main(),2)
            self.assertIn('dilewati',stderr.getvalue())
        with mock.patch.object(s,'scan',return_value=([row],True,False)), mock.patch.object(s.sys,'argv',['ssh-sessions','ssh']), contextlib.redirect_stdout(io.StringIO()) as stdout, contextlib.redirect_stderr(io.StringIO()) as stderr:
            self.assertEqual(s.main(),0)
            self.assertIn('alice',stdout.getvalue())
            self.assertIn('belum terverifikasi',stderr.getvalue())

    def test_listener_is_excluded(self):
        live={123:('dropbear',self.now-60,'dropbear'),124:('dropbear',self.now-15,'dropbear'),500:('openssh',self.now-10,'sshd: bob [priv]')}
        result=mock.Mock(returncode=0,stdout='LISTEN 0 128 0.0.0.0:143 0.0.0.0:* users:(("dropbear",pid=123,fd=3))')
        with mock.patch.object(s.subprocess,'run',return_value=result):
            self.assertEqual(s.listener_pids(live,time.monotonic()+2),{123})

    def test_journal_filtered_by_active_pids(self):
        live={123:('dropbear',self.now-10,'dropbear')}
        found={}
        obj={'SYSLOG_IDENTIFIER':'dropbear','SYSLOG_PID':'123','MESSAGE':"Password auth succeeded for 'alice' from 192.0.2.5:12222",'__REALTIME_TIMESTAMP':str(int(self.now*1e6))}
        with mock.patch.object(s.subprocess,'run',return_value=mock.Mock(returncode=0,stdout=json.dumps(obj))) as run:
            self.assertTrue(s.collect_journal(live,found,time.monotonic()+2))
            args=run.call_args[0][0]
            self.assertIn('_PID=123',args)
            self.assertIn('SYSLOG_PID=123',args)
            self.assertIn(123,found)
            self.assertLessEqual(run.call_args[1]['timeout'],s.JOURNAL_SECONDS)

    def test_autokill_notifies_only_confirmed_end(self):
        row1=('dropbear',123,'alice','192.0.2.5',self.now-1)
        row2=('dropbear',124,'alice','192.0.2.5',self.now)
        info=('dropbear',self.now-10,'dropbear')
        # Mock every OS signal call; never signal a real process.
        with mock.patch.object(s,'scan',return_value=([row1,row2],True,True)), mock.patch.object(s,'managed',return_value=True), mock.patch.object(s,'boot_time',return_value=1), mock.patch.object(s.sys,'argv',['ssh-sessions','disconnect','1']), mock.patch.object(s,'process',side_effect=[info,info,None]), mock.patch.object(s.os,'pidfd_open',return_value=100,create=True), mock.patch.object(s.signal,'pidfd_send_signal',create=True), mock.patch.object(s.os,'close'), mock.patch.object(s.os,'kill'), mock.patch.object(s.time,'sleep'), mock.patch.object(s.subprocess,'run') as notify, contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(s.main(),0)
            notify.assert_called_once()
            self.assertEqual(notify.call_args.args[0],['/usr/local/sbin/ssh-monitor','autokill','alice','2','1','1'])
        with mock.patch.object(s,'scan',return_value=([row1,row2],True,True)), mock.patch.object(s,'managed',return_value=True), mock.patch.object(s,'boot_time',return_value=1), mock.patch.object(s.sys,'argv',['ssh-sessions','disconnect','1']), mock.patch.object(s,'process',side_effect=[info,info,info]), mock.patch.object(s.os,'pidfd_open',return_value=100,create=True), mock.patch.object(s.signal,'pidfd_send_signal',create=True), mock.patch.object(s.os,'close'), mock.patch.object(s.os,'kill'), mock.patch.object(s.time,'sleep'), mock.patch.object(s.subprocess,'run') as notify, contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(s.main(),0)
            notify.assert_not_called()

if __name__=='__main__':
    unittest.main()
