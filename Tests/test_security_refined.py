import hashlib, os, pathlib, subprocess, tempfile, unittest
ROOT=pathlib.Path(__file__).resolve().parents[1]
class RefinedTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup); self.d=pathlib.Path(self.tmp.name)
    def runsh(self, code, *args, **env):
        return subprocess.run(['bash','-c',code,'test',str(ROOT),*map(str,args)],env=dict(os.environ,**env),capture_output=True,text=True)
    def sidecar(self,label,url,content):
        p=self.d/'digest';p.write_text(content)
        return self.runsh('source "$1/Security/upstream-auto.sh"; kizaru_https(){ cp "$DIGEST" "$2"; }; kizaru_publisher_hash "$2" "$3"',label,url,DIGEST=str(p))
    def test_xray_digest(self):
        h='a'*64;url='https://github.com/XTLS/Xray-core/releases/download/v1.8.24/Xray-linux-64.zip'
        for digest in ('SHA256= '+h+'\n','SHA2-256(Xray-linux-64.zip)= '+h+'\n'):
            r=self.sidecar('xray-release',url,digest); self.assertEqual(r.returncode,0,r.stderr); self.assertEqual(r.stdout.strip(),h)
    def test_duplicate_digest(self):
        h='a'*64;r=self.sidecar('xray-release','https://github.com/XTLS/Xray-core/releases/download/v1.8.24/Xray-linux-64.zip',('SHA256= '+h+'\n')*2);self.assertNotEqual(r.returncode,0)
    def test_geo_filename(self):
        h='b'*64;url='https://github.com/Loyalsoldier/v2ray-rules-dat/releases/download/20261213/geoip.dat'
        self.assertEqual(self.sidecar('geoip',url,h+'  geoip.dat\n').stdout.strip(),h)
        self.assertNotEqual(self.sidecar('geoip',url,h+'  wrong.dat\n').returncode,0)
    def test_unknown_source(self):
        self.assertNotEqual(self.sidecar('udp-custom','https://example.invalid/binary','a'*64).returncode,0)
    def test_failed_download_even_if_bytes_match(self):
        p=self.d/'payload';p.write_bytes(b'good');d=self.d/'dest';d.write_bytes(b'old')
        r=self.runsh('source "$1/Security/verify.sh"; kizaru_pin(){ echo "$PIN"; }; curl(){ while (($#)); do if [[ $1 == -o ]]; then cp "$PAYLOAD" "$2"; return 22; fi; shift; done; }; kizaru_fetch test https://example.invalid/file "$2" || exit 1',d,PAYLOAD=str(p),PIN=hashlib.sha256(p.read_bytes()).hexdigest());self.assertNotEqual(r.returncode,0);self.assertEqual(d.read_bytes(),b'old')
    def test_invalid_pin_no_fallback(self):
        r=self.runsh('source "$1/Security/verify.sh"; kizaru_pin(){ return 2; }; kizaru_publisher_hash(){ touch "$MARKER"; }; kizaru_fetch test https://example.invalid/file "$2"',self.d/'dest',MARKER=str(self.d/'called'));self.assertNotEqual(r.returncode,0);self.assertFalse((self.d/'called').exists())
    def test_git_failure_no_install(self):
        r=self.runsh('source "$1/Security/upstream-auto.sh"; git(){ return 1; }; kizaru_git_source wondershaper "$2" || exit 1',self.d/'out');self.assertNotEqual(r.returncode,0);self.assertFalse((self.d/'out').exists())
    @unittest.skipUnless(os.geteuid()==0,'root fixture')
    def test_backup_manifest_cannot_omit_payload(self):
        fake=self.d/'root';fake.mkdir();base=self.d/'backups';(fake/'test').write_text('data')
        s=(ROOT/'Security/backup-manager').read_text().replace('BASE=/var/backups/kizaru',f'BASE={base}').replace(' -C / ',f' -C {fake} ').replace(' /$p',f' {fake}/$p')
        script=self.d/'backup';script.write_text(s)
        def run(*args):return subprocess.run(['bash',str(script),*args],capture_output=True,text=True)
        r=run('create','update','test');self.assertEqual(r.returncode,0,r.stderr);ident=r.stdout.strip();m=base/ident/'SHA256SUMS';m.write_text(''.join(l+'\n' for l in m.read_text().splitlines() if not l.endswith('files.tar.gz')));self.assertNotEqual(run('verify',ident).returncode,0)
if __name__=='__main__':unittest.main()
