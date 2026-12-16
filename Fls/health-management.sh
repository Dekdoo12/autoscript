#!/bin/bash
# AUTOSCRIPT SERVICE HEALTH V1
# Existing GitHub installer/update calls --install/--update. Cron calls --check.
exec python3 - "$0" "$@" <<'PYHEALTH'
import contextlib
import fcntl
import json
import hashlib
import os
from pathlib import Path
import stat
import socket
import subprocess
import sys
import tempfile
import time
import syslog

POLICY = 'adaptive'  # 'disabled' removes only our health cron (GitHub rollback).
MARKER = b'# AUTOSCRIPT SERVICE HEALTH V1\n'
HELPER = Path('/usr/local/sbin/autoscript-service-health')
CRON = Path('/etc/cron.d/autoscript-health')
BACKUP = Path('/var/backups/autoscript-health')
STATE = Path('/run/autoscript-service-health')
LOCKDIR = Path('/run/lock')
MAINTENANCE = Path('/run/autoscript-health-maintenance.lock')
LOCKS = ('autoscript-health-maintenance.lock', 'autoscript-optional.lock',
         'autoscript-xray-quota.lock')
OWN_LOCK = 'autoscript-health-check.lock'
SCHEDULE = MARKER + (b'SHELL=/bin/sh\nPATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin\n'
                     b'*/5 * * * * root /bin/bash /usr/local/sbin/autoscript-service-health --check\n')
# Only known core services may be recovered. Workers already have systemd
# recovery, so health check only reports them. No optional feature is started.
CORE = ('xray', 'nginx', 'haproxy', 'ssh', 'dropbear', 'ws', 'fail2ban', 'vnstat', 'chrony')
MONITOR = ('cron', 'limitvmess', 'limitvless', 'limittrojan', 'limitshadowsocks', 'vmip', 'vlip', 'trip')
PROPS = ('Id', 'Names', 'LoadState', 'ActiveState', 'UnitFileState', 'Result', 'ExecMainStatus',
         'RestartPreventExitStatus', 'Job', 'InvocationID', 'FragmentPath', 'DropInPaths')
COOLDOWN = 1800  # per unit, including failed start requests; monotonic, per boot
MAX_GAP = 660    # don't combine observations from distant cron ticks
MIN_GAP = 240    # distinct scheduled observations, not repeated manual checks

HEARTBEAT_DIR = Path('/run/autoscript-heartbeat')
HEARTBEAT_TIMEOUT = 600
STOCK_HEARTBEAT_UNITS = {'limitvmess': 'a2aa8bafe067ed04d93cce5d52555801d980f3adbae3ef8b9027107de1c22734', 'limitvless': '90e3da1e31b54a2a13d46714088a09bd694ce0d4eec9232f0f3208bde2d9c6bc', 'limittrojan': '84da35996890e8590f23d74a77a6468517f2b255af53bde9465bc465de102a50', 'limitshadowsocks': '421c996336cc48128fe71d051fe679501da4fc5b2fa6e3927a1e8e8c5cf7f6cd', 'vmip': '671dcad9608dfaa6a0cd3d1cf0b04435268b71a81f57a68e5d01bfc5a2483df5', 'vlip': 'd784d63bec2b375f7405f6e68e158a47851873ad370727c888048c03d17ad459', 'trip': 'bd2211f63829627e4a68462b249fa5739b15dda12f9ca218749f7d3a030d58a1'}


def heartbeat_status(unit, props):
    # No restart for custom units, missing/old heartbeat, stale PID incarnation,
    # disabled services, transitions, or administrator jobs.
    if unit not in STOCK_HEARTBEAT_UNITS or props is None: return None
    if props.get('ActiveState') != 'active' or props.get('UnitFileState') != 'enabled': return None
    if props.get('Job') not in ('','0','0 /') or props.get('DropInPaths') != '': return None
    invocation = props.get('InvocationID','')
    if len(invocation) != 32 or any(c not in '0123456789abcdef' for c in invocation): return None
    path = Path('/etc/systemd/system')/(unit+'.service')
    if props.get('FragmentPath') != str(path): return None
    try:
        if path.is_symlink() or hashlib.sha256(path.read_bytes()).hexdigest() != STOCK_HEARTBEAT_UNITS[unit]: return None
        entry = read_entry(HEARTBEAT_DIR/unit)
        if entry is None: return 'heartbeat-unavailable'
        owner, tick = entry[0].decode().split()
        if owner != invocation: return 'heartbeat-unavailable'
        age = float(Path('/proc/uptime').read_text().split()[0])-float(tick)
        if 0 <= age <= HEARTBEAT_TIMEOUT: return 'active'
        if age > HEARTBEAT_TIMEOUT: return 'heartbeat-stale'
    except (OSError,ValueError,UnicodeError): pass
    return 'heartbeat-unavailable'


def safe_dir(path):
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    st = path.lstat()
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.geteuid() or st.st_mode & 0o077:
        raise OSError('unsafe private directory: ' + str(path))


def regular(path):
    try:
        st = path.lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1 or st.st_uid != os.geteuid() or st.st_mode & 0o022:
        raise OSError('unsafe file: ' + str(path))
    return st


def read_entry(path):
    st = regular(path)
    return None if st is None else (path.read_bytes(), stat.S_IMODE(st.st_mode))


def atomic(path, data, mode):
    fd, tmp = tempfile.mkstemp(prefix='.'+path.name+'.', dir=path.parent)
    try:
        with os.fdopen(fd, 'wb') as f:
            os.fchmod(f.fileno(), mode)
            f.write(data)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp): os.unlink(tmp)


@contextlib.contextmanager
def lock(name, blocking=False):
    # Shared paths are already used by the previous optimization stages.
    path = MAINTENANCE if name == LOCKS[0] else LOCKDIR / name
    fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid() or st.st_nlink != 1:
            raise OSError('unsafe lock file')
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | (0 if blocking else fcntl.LOCK_NB))
        except BlockingIOError:
            yield False
        else:
            yield True
    finally:
        os.close(fd)


def migrate(source, mode):
    paths = {'helper': HELPER, 'cron': CRON}
    before = {k: read_entry(p) for k,p in paths.items()}
    if before['helper'] is not None and MARKER not in before['helper'][0].splitlines(keepends=True)[:3]:
        print('service health: custom helper preserved'); return 1
    if before['cron'] is not None and before['cron'] != (SCHEDULE, 0o644):
        print('service health: custom/disabled cron preserved'); return 0
    if POLICY == 'adaptive':
        # An absent cron alongside an installed helper is treated as intentional OFF.
        if before['helper'] is not None and before['cron'] is None:
            print('service health: previously disabled, not re-enabled'); return 0
        data = source.read_bytes()
        if MARKER not in data.splitlines(keepends=True)[:3]: return 1
        desired = {'helper': (data, 0o755), 'cron': (SCHEDULE, 0o644)}
        order = ('helper', 'cron')
    elif POLICY == 'disabled':
        # Leave an installed helper as an OFF marker, including on first deploy.
        desired = {'cron': None, 'helper': before['helper'] or (source.read_bytes(), 0o755)}
        order = ('cron', 'helper')
    else:
        raise ValueError('unknown health policy')
    if before == desired:
        print('service health: already configured'); return 0
    safe_dir(BACKUP)
    saved = Path(tempfile.mkdtemp(prefix='backup.', dir=BACKUP))
    for k, entry in before.items():
        if entry is not None: atomic(saved / k, entry[0], entry[1])
    atomic(saved/'absent.txt', ('\n'.join(k for k,v in before.items() if v is None)+'\n').encode(), 0o600)
    changed = []
    try:
        for k in order:
            if before[k] == desired[k]: continue
            if read_entry(paths[k]) != before[k]: raise OSError('concurrent change: '+k)
            if desired[k] is None: paths[k].unlink()
            else: atomic(paths[k], *desired[k])
            changed.append(k)
    except OSError:
        for k in reversed(changed):
            try:
                if read_entry(paths[k]) != desired[k]: continue
                if before[k] is None: paths[k].unlink()
                else: atomic(paths[k], *before[k])
            except OSError as exc: print('health rollback failed:', exc, file=sys.stderr)
        print('health backup:', saved, file=sys.stderr)
        raise
    print('service health:', POLICY, 'backup:', saved)
    return 0


def command(args):
    try:
        return subprocess.run(['systemctl', *args], capture_output=True, text=True,
                              timeout=4, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return None


def show_many(units, require_success=False):
    r = command(['show', '--all', '--no-pager', *['--property='+x for x in PROPS],
                 *[unit+'.service' for unit in units]])
    if r is None or (require_success and r.returncode != 0): return {}
    # A missing optional unit can make systemctl return nonzero. Accept only
    # individually complete records with a known Id/name, never guess a unit.
    output = {}
    for block in r.stdout.split('\n\n'):
        props = dict(x.split('=',1) for x in block.splitlines() if '=' in x)
        if not all(x in props for x in ('Id','LoadState','ActiveState','UnitFileState')): continue
        names = set(props.get('Names','').split()) | {props['Id']}
        for unit in units:
            if unit+'.service' in names:
                output[unit] = props
    return output


def show(unit):
    return show_many((unit,), require_success=True).get(unit)


def classification(p, recoverable):
    if p is None: return 'unknown'
    if p['LoadState'] != 'loaded': return 'unavailable'
    if p['ActiveState'] == 'active': return 'active'
    if p['UnitFileState'] != 'enabled': return 'off-or-not-enabled'
    if p['ActiveState'] != 'failed': return 'inactive-or-transition'
    if not recoverable: return 'failed-monitor-only'
    # Respect systemd's stop/restart limits, refused dependencies and the
    # explicit exit-status 23 exception in Xray / ws. Unknown formats fail closed.
    if p.get('Job') not in ('','0','0 /'): return 'failed-job-pending'
    if p.get('Result') not in ('exit-code','signal','core-dump','watchdog','timeout','resources','oom-kill'):
        return 'failed-manual-review'
    if 'RestartPreventExitStatus' not in p: return 'failed-manual-review'
    prevent = p['RestartPreventExitStatus'].split()
    if prevent:
        if not all(x.isdecimal() for x in prevent): return 'failed-manual-review'
        if p.get('Result') != 'exit-code' or not p.get('ExecMainStatus','').isdecimal():
            return 'failed-manual-review'
        if int(p['ExecMainStatus']) in [int(x) for x in prevent]: return 'failed-manual-review'
    return 'failed-recoverable'


def event(unit, message):
    # No raw systemctl output, command line, customer data or credentials.
    syslog.syslog(syslog.LOG_NOTICE, unit+': '+message)


def read_state():
    safe_dir(STATE)
    p = STATE/'status.json'
    entry = read_entry(p)
    if entry is None: return {}
    try:
        value = json.loads(entry[0])
        if isinstance(value, dict): return value
    except (ValueError, UnicodeError): pass
    # Corrupt state never triggers immediate action: two fresh observations needed.
    return {}


def save_state(value):
    atomic(STATE/'status.json', (json.dumps(value, sort_keys=True)+'\n').encode(), 0o600)


def probe_xray_api(props):
    # Diagnostic only. Only probe the known local stats API, never external hosts.
    if not props or props.get('ActiveState') != 'active': return 'not-active'
    try:
        with socket.create_connection(('127.0.0.1',10000),timeout=1): pass
    except OSError:
        return 'tcp-unreachable'
    # Use the existing Xray stats API without reset, with a non-customer
    # pattern. Discard all output except response shape; never log counters.
    try:
        result=subprocess.run(['/usr/local/bin/xray','api','statsquery','--server=127.0.0.1:10000','-pattern','autoscript-health-probe>>>'],capture_output=True,text=True,timeout=3)
        if result.returncode: return 'api-unreachable'
        value=json.loads(result.stdout)
        if not isinstance(value,dict) or ('stat' in value and not isinstance(value['stat'],list)): return 'api-invalid-response'
        return 'api-reachable'
    except FileNotFoundError:
        return 'api-client-unavailable'
    except (OSError,subprocess.TimeoutExpired,ValueError):
        return 'api-unreachable'


def check(now=None, allow_recovery=True):
    if now is None: now = time.monotonic()
    previous = read_state()
    state = dict(previous)
    snapshot = show_many(CORE + MONITOR)
    requests = 0
    for unit in CORE + MONITOR:
        old = previous.get(unit, {})
        if not isinstance(old, dict): old = {}
        current = classification(snapshot.get(unit), unit in CORE)
        if current == 'active':
            current = heartbeat_status(unit, snapshot.get(unit)) or current
        prior = old.get('status')
        if prior != current and (current not in ('active','off-or-not-enabled','unavailable','inactive-or-transition') or str(prior).startswith('failed')):
            event(unit, current)
        entry = {'status': current}
        last_attempt = old.get('attempt')
        if isinstance(last_attempt,(int,float)) and 0 <= now-last_attempt < COOLDOWN:
            entry['attempt'] = last_attempt
        if current in ('failed-recoverable','heartbeat-stale'):
            observed = old.get('observed')
            entry['observed'] = now
            if prior == current and isinstance(observed,(int,float)) and 0 <= now-observed < MIN_GAP:
                entry['observed'] = observed  # don't count rapid rechecks
            eligible = (prior == current and isinstance(observed,(int,float)) and
                        MIN_GAP <= now-observed <= MAX_GAP and 'attempt' not in entry and requests < 2 and allow_recovery)
            if eligible:
                # Recheck just before requesting a start. Never replace a queued
                # administrator job, never reset-failed, enable, or restart a unit.
                latest = show(unit)
                again = (heartbeat_status(unit, latest) if current == 'heartbeat-stale' else classification(latest, True))
                if again == current:
                    entry['attempt'] = now
                    state[unit] = entry
                    save_state(state)  # persist cooldown even if the request fails
                    requests += 1
                    action = 'try-restart' if current == 'heartbeat-stale' else 'start'
                    result = command(['--no-block','--job-mode=fail',action,unit+'.service'])
                    event(unit, action+' requested; verify next scan' if result is not None and result.returncode == 0 else action+' request failed; cooldown active')
                else:
                    entry = {'status': again, **({'attempt':entry['attempt']} if 'attempt' in entry else {})}
        state[unit] = entry
    # Track sustained mutex contention without attempting to kill an owner
    # whose quota reset or restore could be halfway through a transaction.
    old_lock=previous.get('_quota_mutex',{})
    if not isinstance(old_lock,dict): old_lock={}
    if not allow_recovery:
        since=old_lock.get('since',now)
        if not isinstance(since,(int,float)) or since>now: since=now
        blocked={'status':'busy','since':since}
        if now-since >= 600:
            blocked['status']='busy-over-10m'
            if old_lock.get('status')!='busy-over-10m': event('quota-mutex','busy over 10 minutes; inspect owner, no forced recovery')
        state['_quota_mutex']=blocked
    else:
        if old_lock.get('status')=='busy-over-10m': event('quota-mutex','available again')
        state['_quota_mutex']={'status':'available'}
    api_status=probe_xray_api(snapshot.get('xray'))
    old_api=previous.get('_xray_api',{})
    if api_status in ('tcp-unreachable','api-unreachable','api-invalid-response','api-client-unavailable') and (not isinstance(old_api,dict) or old_api.get('status')!=api_status):
        event('xray-api',api_status+'; diagnostic only, no restart')
    state['_xray_api']={'status':api_status}
    if state != previous: save_state(state)
    return 0


def main():
    if os.geteuid() != 0 or len(sys.argv) != 3: return 1
    mode = sys.argv[2]
    if mode in ('--install','--update'):
        with lock(OWN_LOCK, blocking=True):
            return migrate(Path(sys.argv[1]), mode)
    if mode != '--check': return 1
    # A removed/commented/custom schedule means OFF, including a stale queued cron.
    if POLICY != 'adaptive' or read_entry(CRON) != (SCHEDULE, 0o644): return 0
    syslog.openlog('autoscript-health')
    with contextlib.ExitStack() as stack:
        # Same order as limit.sh: Optional Features before quota. Nonblocking;
        # no recovery while an installer/update/optional/quota transaction runs.
        for name in LOCKS[:2]:
            if not stack.enter_context(lock(name)): return 0
        quota_available = stack.enter_context(lock(LOCKS[2]))
        if not stack.enter_context(lock(OWN_LOCK)): return 0
        if read_entry(CRON) != (SCHEDULE, 0o644): return 0
        # Do not enqueue service starts during boot/shutdown/maintenance.
        system = command(['is-system-running'])
        if system is None or system.stdout.strip() not in ('running', 'degraded'): return 0
        return check() if quota_available else check(allow_recovery=False)


if __name__ == '__main__':
    try: sys.exit(main())
    except (OSError, ValueError) as exc:
        print('service health:', exc, file=sys.stderr); sys.exit(1)
PYHEALTH
