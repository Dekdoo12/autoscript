"""Offline tests for Smart Update; uses only temp fixtures and fake systemctl."""
import os
import pathlib
import subprocess
import tempfile
import unittest

ROOT=pathlib.Path(__file__).resolve().parents[1]
UPDATE=(ROOT/'update.sh').read_text()
def frag(a,b):
    return UPDATE[UPDATE.index(a):UPDATE.index(b,UPDATE.index(a)+len(a))]
PROGRAM=frag('plan_file() {','plan_programs() {')
LIMIT=frag('pause_workers() {','rollback() {')
INIT='''declare -a plan_paths check_paths targets units
declare -A incoming owner mode skipped paused present was_active was_enabled
CHANGED=0; UNCHANGED=0
'''
class SmartUpdate(unittest.TestCase):
    def run_script(self,script):
        with tempfile.TemporaryDirectory() as d:
            r=subprocess.run(['bash','-c',INIT+script,'_',d],capture_output=True,text=True)
            self.assertEqual(r.returncode,0,r.stdout+'\n'+r.stderr)
    def test_unchanged_keeps_inode_and_no_install(self):
        self.run_script(PROGRAM+'''
dest="$1/dest"; src="$1/src"; printf abc >"$src"; cp "$src" "$dest"; chmod 755 "$dest"
identity=$(stat -c %u:%g "$dest"); inode=$(stat -c %i "$dest")
plan_file "$src" "$dest" 755 "$identity" || exit 1
[[ $UNCHANGED == 1 && $CHANGED == 0 ]] || exit 1
atomic_install() { return 99; }
apply_programs && verify_programs && [[ $(stat -c %i "$dest") == "$inode" ]]
''')
    def test_changed_program_and_verify_corruption(self):
        self.run_script(PROGRAM+'''
dest="$1/dest"; src="$1/src"; printf new >"$src"; printf old >"$dest"; chmod 755 "$dest"
identity=$(stat -c %u:%g "$dest")
plan_file "$src" "$dest" 755 "$identity" && apply_programs && verify_programs || exit 1
[[ $CHANGED == 1 && $(cat "$dest") == new ]] || exit 1
printf corrupt >"$dest"
! verify_programs
''')
    def test_mode_drift_and_symlink(self):
        self.run_script(PROGRAM+'''
dest="$1/dest"; src="$1/src"; printf abc >"$src"; cp "$src" "$dest"; chmod 600 "$dest"
identity=$(stat -c %u:%g "$dest")
plan_file "$src" "$dest" 755 "$identity" || exit 1
[[ $CHANGED == 1 ]] || exit 1
ln -s "$dest" "$1/link"
! plan_file "$src" "$1/link" 755 "$identity"
''')
    def test_failed_install_preserves_old_file(self):
        self.run_script(PROGRAM+'''
printf old >"$1/dest"; printf new >"$1/src"
install() { printf truncated >"${@: -1}"; return 1; }
! atomic_install "$1/src" "$1/dest" 755
[[ $(cat "$1/dest") == old && $(find "$1" -type f | wc -l) == 2 ]]
''')
    def test_same_release_does_not_stop_or_reload_worker(self):
        self.run_script(LIMIT+'''
systemctl() { printf '%s\\n' "$*" >>"$1/log"; return 99; }
pause_workers && install_limit
'''.replace('>>"$1/log"','>>"$LOG"').replace('systemctl()', 'LOG="$1/log"; systemctl()'))
    def test_worker_state_preserved(self):
        self.run_script(LIMIT+'''
units=(limitvmess limitvless limittrojan vmip kyt)
was_active[limitvmess]=1; was_active[limitvless]=0; was_active[limittrojan]=0; was_active[vmip]=0; was_active[kyt]=0
was_enabled[limitvmess]=enabled; was_enabled[limitvless]=disabled; was_enabled[limittrojan]=masked; was_enabled[vmip]=disabled; was_enabled[kyt]=disabled
LOG="$1/log"
systemctl() {
    echo "$*" >>"$LOG"
    case "$1" in
        is-enabled) printf '%s\\n' "${was_enabled[$2]}";;
        is-active) [[ $3 == limitvmess ]];;
        *) return 0;;
    esac
}
pause_workers && install_limit || exit 1
grep -qx 'stop limitvmess' "$LOG" && grep -qx 'start limitvmess' "$LOG" &&
! grep -E '^(enable|start|stop) (limitvless|limittrojan|vmip|kyt)$' "$LOG"
''')
    def test_new_worker_initialized_only_if_missing(self):
        self.run_script(LIMIT+'''
units=(limitvmess); was_active[limitvmess]=0; was_enabled[limitvmess]=not-found
present[/etc/systemd/system/limitvmess.service]=0; plan_paths=(/etc/systemd/system/limitvmess.service)
LOG="$1/log"
systemctl() { echo "$*" >>"$LOG"; return 0; }
install_limit && grep -qx 'daemon-reload' "$LOG" && grep -qx 'enable limitvmess' "$LOG" && grep -qx 'start limitvmess' "$LOG"
''')
    def test_download_before_scheduler_and_no_core_restart(self):
        self.assertLess(UPDATE.index('step "Unduh dan validasi daemon kuota"'),UPDATE.index('flock -w 60 8'))
        self.assertLess(UPDATE.index('step "Bandingkan program'),UPDATE.index('step "Jeda worker'))
        self.assertLess(UPDATE.index('step "Verifikasi file program'),UPDATE.index('SUCCESS=1'))
        self.assertNotIn('systemctl restart xray',UPDATE)
        self.assertNotIn('systemctl restart ssh',UPDATE)
        self.assertIn('IN_PROGRESS',UPDATE)
        self.assertIn('sync -f "$WORK"',UPDATE)
if __name__=='__main__':unittest.main()
