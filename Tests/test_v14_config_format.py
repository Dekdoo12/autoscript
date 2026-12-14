"""Exercise actual repair shell and backend on isolated paths; Xray CLI mocked."""
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

R = Path(__file__).resolve().parents[1]
S = (R / 'v5.sh').read_text()

def load(name, path):
    spec = importlib.util.spec_from_file_location(name, R / path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

x = load('v14_backend', 'Fls/xray-backend.py')
c = load('v14_config', 'Modules/config.py')

class ConfigFormatTests(unittest.TestCase):
    def repair(self, fail=False):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            xr = root / 'etc/xray'; xr.mkdir(parents=True)
            state = root / 'var/lib/kizaru-install'; state.mkdir(parents=True)
            p = xr / 'config.json'
            t = (R / 'Cfg/config.json').read_text()
            fixed = x.prepare_dynamic(x.rotate_stock_anchors(c.shadow(t, t, False)))
            old = fixed.replace(', "network": "unix"', '', 1)
            p.write_text(old)
            stamp = state / 'config.sha256'
            oldhash = subprocess.check_output(['sha256sum',str(p)])
            stamp.write_bytes(oldhash)
            f = 'kizaru_repair_private_api()' + S.split('kizaru_repair_private_api()',1)[1].split('function resume_xray()',1)[0]
            f = f.replace('/etc/xray/', str(xr)+'/').replace('/var/lib/kizaru-install/', str(state)+'/')
            f = f.replace('/usr/bin/python3', 'test_python')
            pre = '''chown(){ :; }
test_python(){
    if [[ $2 != prepare-config ]]; then /usr/bin/python3 "$@"; return $?; fi
    /usr/bin/python3 - "$@" <<'PREP'
import importlib.util,sys,os
spec=importlib.util.spec_from_file_location('backend',sys.argv[1]); m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
# Stub only the real binary version/grpc dependency gate. Run actual CLI.
m.Backend.require_dynamic=lambda self: None
m.os.geteuid=lambda: 0
sys.argv=sys.argv[1:]; m.main()
PREP
}

runuser(){
    local last=${!#}
    [[ "$*" == *"run -test -format=json -config"* && "$last" == *.json ]] || { echo 'Failed to get format' >&2; return 23; }
    [[ $(stat -c '%a' "$last") == 640 ]] || return 23
    /usr/bin/python3 - "$last" <<'INNER'
import json,sys,re
obj=json.loads(re.sub(r'(?m)^\\s*#[^\\n]*','',open(sys.argv[1]).read()))
assert obj['inbounds'][0]['settings']['network']=='unix'
INNER
    [[ $? == 0 && "$FAIL" == 0 ]]
}
'''
            r = subprocess.run(['bash','-c',pre+f+'\nkizaru_repair_private_api'], env={**os.environ,'V5_ROOT':str(R),'INSTALL_STATE':str(state),'FAIL':str(int(fail))},text=True,capture_output=True,timeout=15)
            self.assertEqual(r.returncode, int(fail),r.stdout+r.stderr)
            self.assertFalse(list(xr.glob('.api-repair.*')))
            if fail:
                self.assertEqual(p.read_text(), old)
                self.assertEqual(stamp.read_bytes(),oldhash)
                self.assertFalse(list(state.glob('api-backup.*')))
            else:
                self.assertEqual(p.read_text(), fixed)
                self.assertEqual(stamp.read_bytes(),subprocess.check_output(['sha256sum',str(p)]))
                backups=list(state.glob('api-backup.*'))
                self.assertEqual(len(backups),1)
                self.assertEqual((backups[0]/'config.json').read_text(),old)
                self.assertEqual((backups[0]/'config.sha256').read_bytes(),oldhash)
    def test_real_repair_function_accepts_json_filename(self):
        self.repair()
    def test_real_repair_function_preserves_old_config_on_validation_failure(self):
        self.repair(True)
    def test_all_xray_validation_paths_explicit_format(self):
        for file in ('v5.sh','Modules/xray-start.sh','Fls/xray-backend.py'):
            source=(R/file).read_text()
            calls=[l for l in source.splitlines() if ('xray run -test' in l or "'run','-test'" in l)]
            self.assertTrue(calls,file)
            for call in calls:self.assertIn('-format=json',call)
        self.assertIn('mktemp /etc/xray/.install-config.XXXXXXXX.json',S)
    def test_backend_validation_calls_json_format(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d); (root/'etc/xray').mkdir(parents=True)
            calls=[]
            def runner(*a,**kw):
                calls.append(a)
                self.assertIn('-format=json',a)
                self.assertEqual(Path(a[-1]).suffix,'.json')
                self.assertTrue(Path(a[-1]).is_file())
                return ''
            x.Backend(root=root,runner=runner).validate((R/'Cfg/config.json').read_text())
            self.assertEqual(len(calls),1)
