"""OS compatibility fixtures; no live service, package or firewall changes."""
import os
import json
import struct
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock
from zipfile import ZipFile
from test_ssh_compat import s

ROOT=Path(__file__).resolve().parents[1]
PW=b'HeyHeyMauDecryptYaAwokawok'
def inner(name):
    with ZipFile(ROOT/'Cdy/menu.zip') as z:
        return z.read('menu/'+name,pwd=PW)

class Stage7Tests(unittest.TestCase):
    def test_journal_fallback_still_uses_pids(self):
        now=time.time()
        obj={'SYSLOG_IDENTIFIER':'sshd-session','_PID':'123','MESSAGE':'Accepted password for alice from 192.0.2.1 port 12345 ssh2','__REALTIME_TIMESTAMP':str(int(now*1e6))}
        live={123:('openssh',now-5,'sshd-session: alice [priv] ')}
        found={}
        with mock.patch.object(s.subprocess,'run',side_effect=[mock.Mock(returncode=1),mock.Mock(returncode=0,stdout=json.dumps(obj))]) as run:
            self.assertTrue(s.collect_journal(live,found,time.monotonic()+2))
            args=run.call_args.args[0]
            self.assertIn('_PID=123',args)
            self.assertIn('SYSLOG_PID=123',args)
            self.assertNotIn('--grep=', ' '.join(args))
            self.assertEqual(found[123][2],'alice')
    def test_syslog_fallback_paths(self):
        with mock.patch.object(s.glob,'glob',side_effect=[['/var/log/auth.log.1'],[],['/var/log/syslog','/var/log/syslog.1.gz','/var/log/syslog.bad']]):
            self.assertEqual(s.log_paths(),['/var/log/auth.log.1','/var/log/syslog','/var/log/syslog.1.gz'])
    def test_new_openssh_exact_title(self):
        now=time.time()
        row=('openssh',123,'alice','192.0.2.1',now)
        self.assertEqual(s.active([row],{123:('openssh',now-10,'sshd-session: alice [priv] ')}),[row])
        self.assertEqual(s.active([row],{123:('openssh',now-10,'sshd-session: bob [priv] ')}),[])
    def test_changing_process_not_complete(self):
        now=time.time(); old=('openssh',now-5,'sshd: alice [priv] '); new=('openssh',now-4,'sshd: alice [priv] ')
        with mock.patch.object(s,'boot_time',return_value=1), mock.patch.object(s.os,'listdir',return_value=['123']), mock.patch.object(s,'process',side_effect=[old,new]), mock.patch.object(s,'listener_pids',return_value=set()), mock.patch.object(s,'cached_rows',return_value={}), mock.patch.object(s,'collect_journal',return_value=True), mock.patch.object(s,'collect_files',return_value=False), mock.patch.object(s,'cache_rows'):
            self.assertFalse(s.scan()[2])
    def test_journal_invalid_json_type_does_not_crash(self):
        self.assertIsNone(s.journal_record('[]'))
        self.assertIsNone(s.journal_record('null'))
    def test_binary_header_accepts_x86_rejects_arm_and_html(self):
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)/'bin'
            for machine,valid in [(62,True),(183,False)]:
                head=bytearray(64); head[:6]=b'\x7fELF\x02\x01';struct.pack_into('<HH',head,16,2,machine)
                path.write_bytes(head)
                result=subprocess.run(['bash','-c','BASE="$1"; LIB="$2"; source "$LIB/common.sh"; optional_binary "$3"','_',tmp,str(ROOT/'Optional'),str(path)],capture_output=True)
                self.assertEqual(result.returncode==0,valid)
            path.write_text('<html>not binary</html>')
            result=subprocess.run(['bash','-c','BASE="$1"; LIB="$2"; source "$LIB/common.sh"; optional_binary "$3"','_',tmp,str(ROOT/'Optional'),str(path)],capture_output=True)
            self.assertNotEqual(result.returncode,0)
    def test_all_optional_shell_modules_match_menu(self):
        for p in (ROOT/'Optional').glob('*.sh'):
            self.assertEqual(inner('optional-lib/'+p.name),p.read_bytes())
    def test_installer_and_update_paths(self):
        installer=(ROOT/'v5.sh').read_text()
        updater=(ROOT/'update.sh').read_text()
        for os_name in ('debian:11','debian:12','debian:13','ubuntu:20.04','ubuntu:22.04','ubuntu:24.04'):
            self.assertIn(os_name,installer)
        self.assertLess(installer.index('systemctl show -p Version'),installer.index('dpkg --configure'))
        self.assertIn('unzip -oq -P',installer)
        self.assertIn('unzip -oq -P',updater)
        self.assertIn('command -v 7zz',updater)
        self.assertNotIn('apt-get install',updater)
        self.assertIn('autoscript-check-os --core',updater)
        self.assertIn('backend = systemd',installer)
    def test_diagnostic_and_restart_mock(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            def executable(name,data):
                p=root/name;p.write_bytes(data if isinstance(data,bytes) else data.encode());p.chmod(0o755);return p
            executable('systemctl',r'''#!/bin/bash
if [[ $1 == show && "$*" == *Version* ]]; then echo 255; exit 0; fi
unit=${@: -1}
case "$1:$unit" in
    is-enabled:limitvless.service) [[ ${DISABLED_QUOTA:-0} != 1 ]]; exit $?;;
    is-active:ssh.service) exit 3;;
    is-active:ssh.socket) exit 0;;
esac
if [[ $1 == show ]]; then
    if [[ $unit == limitvmess.service && ${MISSING_QUOTA:-0} == 1 ]]; then printf 'LoadState=not-found\nActiveState=inactive\nSubState=dead\n'
    elif [[ $unit == xray.service && ${FAIL_XRAY:-0} == 1 ]]; then printf 'LoadState=loaded\nActiveState=failed\nSubState=failed\n'
    else printf 'LoadState=loaded\nActiveState=active\nSubState=running\n'; fi
elif [[ $1 == restart && $unit == xray.service && ${FAIL_XRAY:-0} == 1 ]]; then exit 3
fi
exit 0
''')
            for cmd in ('ip','ss','cron','journalctl'):
                executable(cmd,'#!/bin/sh\nexit 0\n')
            executable('optional-features','#!/bin/bash\nif [[ $1 == status ]]; then echo INACTIVE; else exit 99; fi\n')
            check=executable('check',inner('autoscript-check-os'))
            restart=executable('restart',inner('reset'))
            env=dict(os.environ,PATH=tmp+':'+os.environ['PATH'],TERM='dumb',FAIL_XRAY='1')
            good=subprocess.run([str(check),'--core'],env=dict(env,FAIL_XRAY='0'),capture_output=True,text=True)
            self.assertEqual(good.returncode,0,good.stdout+good.stderr)
            self.assertIn('OpenSSH (socket)',good.stdout)
            self.assertRegex(good.stdout,r'limitvmess\s+: ON')
            missing=subprocess.run([str(check),'--core'],env=dict(env,FAIL_XRAY='0',MISSING_QUOTA='1'),capture_output=True,text=True)
            self.assertEqual(missing.returncode,1)
            self.assertRegex(missing.stdout,r'limitvmess\s+: BELUM TERPASANG')
            disabled=subprocess.run([str(check),'--core'],env=dict(env,FAIL_XRAY='0',DISABLED_QUOTA='1'),capture_output=True,text=True)
            self.assertEqual(disabled.returncode,1)
            self.assertIn('limitvless: belum enabled',disabled.stdout)
            bad=subprocess.run([str(check),'--core'],env=env,capture_output=True,text=True)
            self.assertEqual(bad.returncode,1)
            self.assertRegex(bad.stdout,r'xray\s+: FAILED')
            res=subprocess.run([str(restart)],env=env,capture_output=True,text=True,stdin=subprocess.DEVNULL)
            self.assertEqual(res.returncode,1)
            self.assertRegex(res.stdout,r'xray\s+: GAGAL')
            self.assertRegex(res.stdout,r'openvpn\s+: DILEWATI \(INACTIVE\)')
            self.assertNotIn('DILEWATI (INACTIVE) / OK',res.stdout)

if __name__=='__main__':unittest.main()
