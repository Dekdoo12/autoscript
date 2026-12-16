"""Final release checks: real shell functions tested with temporary files and mock units."""
import ast, pathlib, subprocess, tempfile, unittest, zipfile, os
from unittest import mock
from test_stage7 import ROOT,inner
from test_stage9 import h,unit_info

INSTALL=(ROOT/'v5.sh').read_text()
UPDATE=(ROOT/'update.sh').read_text()

def fragment(source,start,end):
    return source[source.index(start):source.index(end,source.index(start)+len(start))]

class Integration(unittest.TestCase):
    def run_shell(self,script,*args):
        return subprocess.run(['bash','-c',script,'_',*map(str,args)],capture_output=True,text=True)
    def test_valid_domain(self):
        fn=fragment(INSTALL,'valid_domain() {','function pasang_domain()')
        for domain,ok in [('vpn.example.com',True),('VPN-1.example.net',True),('',False),('a..b',False),('127.0.0.1',False),('a/b.com',False),('bad&.com',False),('a.-b.com',False),('a.com.',False),('a.'+'b'*64+'.com',False)]:
            self.assertEqual(self.run_shell(fn+'\nvalid_domain "$1"',domain).returncode==0,ok,domain)
    def test_geodata_failure_preserves_file(self):
        fn=fragment(INSTALL,'refresh_geo() {','function ins_epro()')
        with tempfile.TemporaryDirectory() as d:
            p=pathlib.Path(d)/'geoip.dat';p.write_bytes(b'old')
            mock_wget='wget() { local dest; while (( $# )); do if [[ $1 == -O ]]; then dest=$2; shift; fi; shift; done; printf partial >"$dest"; return 1; }\n'
            self.assertEqual(self.run_shell(fn+mock_wget+'refresh_geo geoip.dat "$1"',d).returncode,0)
            self.assertEqual(p.read_bytes(),b'old')
            p.unlink()
            self.assertNotEqual(self.run_shell(fn+mock_wget+'refresh_geo geoip.dat "$1"',d).returncode,0)
            self.assertFalse(p.exists())
            self.assertEqual(list(pathlib.Path(d).iterdir()),[])
    def test_geodata_success_replaces(self):
        fn=fragment(INSTALL,'refresh_geo() {','function ins_epro()')
        with tempfile.TemporaryDirectory() as d:
            p=pathlib.Path(d)/'geosite.dat';p.write_bytes(b'old')
            mock_wget='wget() { local dest; while (( $# )); do if [[ $1 == -O ]]; then dest=$2; shift; fi; shift; done; printf new >"$dest"; }\n'
            result=self.run_shell(fn+mock_wget+'refresh_geo geosite.dat "$1"',d)
            self.assertEqual(result.returncode,0,result.stderr)
            self.assertEqual(p.read_bytes(),b'new')
    def test_fresh_menu_syntax_validator(self):
        fn=fragment(INSTALL,'validate_menu_syntax() {','function menu(){')
        with tempfile.TemporaryDirectory() as d:
            p=pathlib.Path(d)/'fixture';p.write_text('#!/usr/bin/env python3\nif syntax error\n')
            self.assertNotEqual(self.run_shell(fn+'validate_menu_syntax "$1"',d).returncode,0)
            p.write_text('#!/usr/bin/env python3\nprint("ok")\n')
            self.assertEqual(self.run_shell(fn+'validate_menu_syntax "$1"',d).returncode,0)
            p.unlink();p.symlink_to('/nonexistent')
            self.assertNotEqual(self.run_shell(fn+'validate_menu_syntax "$1"',d).returncode,0)
    def test_updater_preflight_stages_real_dependencies(self):
        fn=fragment(UPDATE,'stage_limit() {','validate_menu() {')
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(self.run_shell(fn+'\nWORK="$1"; SOURCE="$2"; stage_limit',d,ROOT).returncode,0)
            self.assertEqual((pathlib.Path(d)/'staged/Fls/vmess').read_bytes(),(ROOT/'Fls/vmess').read_bytes())
    def test_rollback_restores_old_and_removes_new(self):
        remember=fragment(UPDATE,'remember() {','snapshot() {')
        rollback=fragment(UPDATE,'rollback() {','cleanup() {')
        with tempfile.TemporaryDirectory() as d:
            script=remember+rollback+'''
declare -a targets units
declare -A present was_active
WORK="$1/work"; mkdir -p "$WORK"
units=(kyt); was_active[kyt]=1
systemctl() { return 0; }
# No real services: mock systemctl only, and only temporary files tracked.
printf old >"$1/old"
remember "$1/old" && remember "$1/new" || exit 1
printf changed >"$1/old"; printf created >"$1/new"
rollback || exit 1
[[ $(cat "$1/old") == old && ! -e "$1/new" ]]
'''
            result=self.run_shell(script,d)
            self.assertEqual(result.returncode,0,result.stderr)
    def test_health_reenable_preserves_budget_resets_evidence(self):
        with tempfile.TemporaryDirectory() as d:
            root=pathlib.Path(d)
            with mock.patch.multiple(h,ROOT=root/'state',CONFIG=root/'config'):
                h.configure(monitor=True,recovery=True)
                s=h.new_state();s['units']['xray.service']=dict(h.incident(),failed=1,attempts=2,last_attempt=100,alerted=True);s['resources']['cpu']={'high':1,'low':0,'alerted':False};h.save_state(s)
                h.configure(monitor=False,recovery=False);h.configure(monitor=True,recovery=True)
                result=h.state();r=result['units']['xray.service']
                self.assertEqual((r['failed'],r['attempts'],r['last_attempt']),(0,2,100))
                self.assertEqual(result['resources']['cpu']['high'],0)
                with self.assertRaises(ValueError):h.configure(interval=2)
                self.assertEqual(h.settings()['interval'],3)
    def test_corrupt_state_does_not_block_off_switch(self):
        with tempfile.TemporaryDirectory() as d:
            root=pathlib.Path(d)
            with mock.patch.multiple(h,ROOT=root/'state',CONFIG=root/'config'):
                h.configure(monitor=True,recovery=True)
                path=h.ROOT/'state.json';path.write_text('broken json');path.chmod(0o600)
                h.configure(monitor=False,recovery=False)
                self.assertFalse(h.settings()['monitor'])
                with self.assertRaises(ValueError):h.configure(monitor=True,recovery=True)
                self.assertFalse(h.settings()['recovery'])
    def test_recovery_success_no_duplicate_normal_notification(self):
        s=h.new_state();c=dict(h.DEFAULT,monitor=True,recovery=True)
        u='xray.service';failed=unit_info(u);ready=unit_info(u,'active')
        with mock.patch.object(h,'show_unit',side_effect=lambda unit:failed if unit==u else unit_info(unit,'active')),mock.patch.object(h,'save_state'),mock.patch.object(h,'record') as ev:
            s['units'][u]=dict(h.incident(),failed=1,attempts=1,pending=True,alerted=True)
            with mock.patch.object(h,'show_unit',side_effect=lambda unit:ready if unit==u else unit_info(unit,'active')):
                h.update_units(c,s,600);h.update_units(c,s,800)
            self.assertEqual([a.args[1] for a in ev.call_args_list],['health-recovery-ok'])
    def test_release_integration_and_catalog(self):
        self.assertIn('validate_menu_syntax "$tmp/menu"',INSTALL)
        self.assertIn('run_after "Domain" "Direktori dasar Xray" pasang_domain',INSTALL)
        self.assertIn('health-monitor tick',inner('auto-unlock').decode())
        for name in ('openvpn','noobzvpn','slowdns','udp-custom','udp-mini','shadowsocks','api'):
            self.assertEqual((ROOT/'Optional'/(name+'.sh')).read_bytes(),inner('optional-lib/'+name+'.sh'))
        for name in ['ssh-monitor','health-monitor','auto-unlock','ssh-account-safe','xray-account','ssh-sessions']:
            ast.parse(inner(name),feature_version=(3,8))
if __name__=='__main__':unittest.main()
