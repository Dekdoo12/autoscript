"""Test only bootstrap logic with mock downloads and inert entrypoints; no VPS changes."""
import os
from pathlib import Path
import re
import subprocess
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]

class BootstrapTests(unittest.TestCase):
    def exercise(self, entrypoint, mode):
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            launcher = d / 'launcher'; launcher.mkdir()
            fakebin = d / 'bin'; fakebin.mkdir()
            source = d / 'autoscript-main'; source.mkdir()
            code = (ROOT / entrypoint).read_text()
            boundary = '\nexport DEBIAN_FRONTEND=' if entrypoint == 'v5.sh' else '\nV5_LOCAL_MENU='
            header = code.split(boundary, 1)[0]
            self.assertIn('V5_ARCHIVE_URL=', header)
            required = re.search(r'for f in (.*?)\s*; do', header).group(1).split()
            for f in required:
                p = source / f; p.parent.mkdir(parents=True, exist_ok=True); p.write_text('stub\n')
            for name in ('v5.sh', 'update.sh'):
                (source/name).write_text('#!/bin/bash\nprintf "%s\\n" "'+name+':$*" > "$MARKER"\n')
            if mode == 'missing': (source/'Modules/config.py').unlink()
            archive = d/'payload.tar.gz'
            with tarfile.open(archive,'w:gz') as t: t.add(source,arcname='autoscript-main')
            marker = d/'marker'; called = d/'called'
            mock = fakebin/'wget'
            mock.write_text('''#!/bin/bash
set -e
printf '%s\\n' "$*" > "$CALLED"
[[ "$FAIL_DOWNLOAD" != 1 ]] || exit 4
while [[ $# -gt 0 ]]; do
  if [[ "$1" == -O ]]; then cp "$MOCK_ARCHIVE" "$2"; exit; fi
  shift
done
exit 5
'''); mock.chmod(0o755)
            if mode == 'local':
                for f in ('v5.sh','update.sh','Modules/deploy.sh','Cdy/menu.zip','Fls/limit.sh'):
                    p=launcher/f; p.parent.mkdir(parents=True,exist_ok=True); p.write_text('stub\n')
            if mode == 'cached':
                for f in ('Modules/deploy.sh','Cdy/menu.zip','Fls/limit.sh'):
                    p=launcher/f; p.parent.mkdir(parents=True,exist_ok=True); p.write_text('stub\n')
            script = launcher/entrypoint
            script.write_text(header+'\nprintf "%s\\n" LOCAL > "$MARKER"\n')
            env = dict(os.environ,PATH=str(fakebin)+':'+os.environ['PATH'],MARKER=str(marker),CALLED=str(called),MOCK_ARCHIVE=str(archive),FAIL_DOWNLOAD='1' if mode=='failure' else '0')
            p = subprocess.run(['bash',str(script),'test-arg'],env=env,cwd=d,capture_output=True,text=True,timeout=10)
            if mode in ('failure','missing'):
                self.assertNotEqual(p.returncode,0,p.stdout+p.stderr)
                self.assertFalse(marker.exists())
                self.assertTrue(called.exists())
            else:
                self.assertEqual(p.returncode,0,p.stdout+p.stderr)
                self.assertEqual(marker.read_text().strip(),'LOCAL' if mode=='local' else entrypoint+':test-arg')
                self.assertEqual(called.exists(),mode!='local')
                if called.exists(): self.assertIn('https://github.com/Dekdoo12/autoscript/archive/refs/heads/main.tar.gz',called.read_text())
    def test_install_standalone(self): self.exercise('v5.sh','standalone')
    def test_update_standalone(self): self.exercise('update.sh','standalone')
    def test_menu_cached_update_fetches(self): self.exercise('update.sh','cached')
    def test_install_local_checkout(self): self.exercise('v5.sh','local')
    def test_update_local_checkout(self): self.exercise('update.sh','local')
    def test_install_failed_download_stops(self): self.exercise('v5.sh','failure')
    def test_update_failed_download_stops(self): self.exercise('update.sh','failure')
    def test_incomplete_package_stops(self): self.exercise('update.sh','missing')

if __name__=='__main__': unittest.main(verbosity=2)
