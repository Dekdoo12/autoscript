"""Isolated tests: no live system files, no external network, no real service changes."""
import hashlib
import io
import os
import pathlib
import subprocess
import tarfile
import tempfile
import unittest
ROOT=pathlib.Path(__file__).resolve().parents[1]

class SecurityTests(unittest.TestCase):
    def setUp(self):
        self.t=tempfile.TemporaryDirectory(); self.addCleanup(self.t.cleanup)
        self.d=pathlib.Path(self.t.name)
    def runbash(self, code, *args, env=None):
        return subprocess.run(['bash','-c',code,'test',*map(str,args)],capture_output=True,text=True,env=env)
    def test_verified_download_and_mismatch(self):
        payload=self.d/'payload'; payload.write_bytes(b'approved binary')
        dest=self.d/'dest'; dest.write_bytes(b'old')
        expected=hashlib.sha256(payload.read_bytes()).hexdigest()
        code='''source "$1"; kizaru_pin() { printf '%s\\n' "$2PIN"; }; curl() { while (($#)); do if [[ $1 == -o ]]; then cp "$PAYLOAD" "$2"; return; fi; shift; done; return 1; }; kizaru_fetch fixture https://example.invalid/file "$2"'''.replace('$2PIN','$PIN')
        env=dict(os.environ,PAYLOAD=str(payload),PIN=expected)
        p=self.runbash(code,ROOT/'Security/verify.sh',dest,env=env); self.assertEqual(p.returncode,0,p.stderr); self.assertEqual(dest.read_bytes(),payload.read_bytes())
        payload.write_bytes(b'bad'); p=self.runbash(code,ROOT/'Security/verify.sh',dest,env=env); self.assertNotEqual(p.returncode,0); self.assertEqual(dest.read_bytes(),b'approved binary')
        self.assertFalse(list(self.d.glob('*.download.*')))
    def test_missing_pin_does_not_download(self):
        dest=self.d/'dest'
        p=self.runbash('source "$1"; kizaru_pin(){ return 1; }; curl(){ touch "$2"; }; kizaru_fetch test https://example.invalid/file "$2"',ROOT/'Security/verify.sh',dest)
        self.assertNotEqual(p.returncode,0); self.assertFalse(dest.exists())
    def test_safe_archive_and_link_rejection(self):
        for bad in (False,True):
            a=self.d/f'archive-{bad}.tgz'; out=self.d/f'out-{bad}'; out.mkdir()
            with tarfile.open(a,'w:gz') as t:
                i=tarfile.TarInfo('root/file'); i.size=3; t.addfile(i,io.BytesIO(b'abc'))
                if bad:
                    i=tarfile.TarInfo('root/link'); i.type=tarfile.SYMTYPE; i.linkname='/etc'; t.addfile(i)
            p=subprocess.run(['python3',str(ROOT/'Security/safe-archive.py'),str(a),str(out)],capture_output=True)
            self.assertEqual(p.returncode==0,not bad)
            if not bad: self.assertEqual((out/'file').read_bytes(),b'abc')
            else: self.assertEqual(list(out.iterdir()),[])
    @unittest.skipUnless(os.geteuid()==0,'root-only backup fixture')
    def test_backup_restore_and_integrity(self):
        fake=self.d/'root'; fake.mkdir(); base=self.d/'backups'
        path=fake/'usr/local/sbin/sample'; path.parent.mkdir(parents=True); path.write_text('original'); path.chmod(0o751)
        # Remap every live file access in an isolated copy; run real tar/checksum logic.
        s=(ROOT/'Security/backup-manager').read_text().replace('BASE=/var/backups/kizaru',f'BASE={base}').replace(' -C / ',f' -C {fake} ').replace(' /$p',f' {fake}/$p').replace('"/$p"',f'"{fake}/$p"').replace('rm -rf -- /opt/kizaru-modules',f'rm -rf -- {fake}/opt/kizaru-modules')
        script=self.d/'backup'; script.write_text(s)
        def run(*args): return subprocess.run(['bash',str(script),*args],capture_output=True,text=True)
        r=run('create','update','usr/local/sbin/sample','usr/local/sbin/new'); self.assertEqual(r.returncode,0,r.stderr); ident=r.stdout.strip()
        self.assertEqual(run('verify',ident).returncode,0)
        path.write_text('changed'); (path.parent/'new').write_text('new')
        r=run('restore-update',ident); self.assertEqual(r.returncode,0,r.stderr); self.assertEqual(path.read_text(),'original'); self.assertEqual(path.stat().st_mode&0o777,0o751); self.assertFalse((path.parent/'new').exists())
        dest=self.d/'extract'; dest.mkdir(mode=0o700); r=run('extract',ident,str(dest)); self.assertEqual(r.returncode,0,r.stderr); self.assertEqual((dest/'usr/local/sbin/sample').read_text(),'original')
        with (base/ident/'files.tar.gz').open('ab') as f: f.write(b'bad')
        self.assertNotEqual(run('verify',ident).returncode,0); self.assertNotEqual(run('restore-update',ident).returncode,0)
    def test_update_rollback_service_sequence(self):
        source=(ROOT/'update.sh').read_text()
        fn=source[source.index('rollback_update() {'):source.index('\ntrap rollback_update EXIT')]
        root=self.d/'source'; (root/'Security').mkdir(parents=True)
        (root/'Security/backup-manager').write_text('#!/bin/bash\necho "backup:$*" >> "$TRACE"\n')
        work=self.d/'work'; work.mkdir(); trace=self.d/'trace'
        script=fn+'''
V5_ROOT=$1; WORK=$2; export TRACE=$3
units=(limitvmess limitvless)
declare -A was_enabled=([limitvmess]=enabled [limitvless]=disabled)
declare -A was_active=([limitvmess]=active [limitvless]=inactive)
backup_id=fixture; committed=0
systemctl(){ echo "systemctl:$*" >> "$TRACE"; }
false; rollback_update
'''
        p=self.runbash(script,root,work,trace)
        self.assertNotEqual(p.returncode,0); self.assertFalse(work.exists())
        lines=trace.read_text().splitlines()
        self.assertIn('backup:restore-update fixture',lines)
        self.assertLess(lines.index('systemctl:stop limitvmess'),lines.index('backup:restore-update fixture'))
        self.assertLess(lines.index('backup:restore-update fixture'),lines.index('systemctl:start limitvmess'))
        self.assertNotIn('systemctl:start limitvless',lines)
        self.assertIn('systemctl:disable limitvless',lines)
    def test_release_manifest(self):
        p=subprocess.run(['sha256sum','--strict','--quiet','-c','Security/SHA256SUMS'],cwd=ROOT,capture_output=True);self.assertEqual(p.returncode,0,p.stderr)

if __name__=='__main__': unittest.main()
