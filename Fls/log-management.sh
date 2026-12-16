#!/bin/bash
# AUTOSCRIPT LOG MANAGEMENT V1
# Called by existing GitHub installer/update; cron invokes --clean only.
exec python3 - "$0" "$@" <<'PYLOG'
import datetime
import fcntl
import os
from pathlib import Path
import stat
import sys
import tempfile
import time

POLICY = 'adaptive'
HELPER = Path('/usr/local/sbin/autoscript-log-management')
CRON = Path('/etc/cron.d')
BACKUP = Path('/var/backups/autoscript-log')
RUN = Path('/run/autoscript-limit-ip')
LOCK = Path('/run/lock/autoscript-xray-quota.lock')
CLEAN_LOCK = Path('/run/lock/autoscript-log-clean.lock')
LOG = Path('/var/log')
TAIL_CAP = 2 * 1024 * 1024
PRESSURE_CAP = 32 * 1024 * 1024
WINDOW = 15
PREFIX = 'SHELL=/bin/sh\nPATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin\n'
OLD = {
    'logclean': PREFIX + '*/10 * * * * root truncate -s 0 /var/log/syslog && truncate -s 0 /var/log/nginx/error.log && truncate -s 0 /var/log/nginx/access.log && truncate -s 0 /var/log/xray/error.log && truncate -s 0 /var/log/xray/access.log\n',
    'log.nginx': '*/1 * * * * root echo -n > /var/log/nginx/access.log\n',
    'log.xray': '*/1 * * * * root echo -n > /var/log/xray/access.log\n',
}
NEW_NAME = 'autoscript-log'
NEW = '# AUTOSCRIPT LOG MANAGEMENT V1\n' + PREFIX + '* * * * * root /bin/bash /usr/local/sbin/autoscript-log-management --clean\n'


def atomic(path, data, mode):
    fd, name = tempfile.mkstemp(prefix='.' + path.name + '.', dir=path.parent)
    try:
        with os.fdopen(fd, 'wb') as f:
            os.fchmod(f.fileno(), mode)
            f.write(data)
        os.replace(name, path)
    finally:
        if os.path.exists(name): os.unlink(name)


def regular(path):
    try:
        s = path.lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(s.st_mode) or s.st_nlink != 1:
        raise OSError('not a regular single-link file: ' + str(path))
    return s


def known(name, data):
    if name == NEW_NAME:
        return data == NEW.encode()
    # Accept repeated stock lines (old installer appended log.xray).
    lines = [x.strip() for x in data.decode().splitlines() if x.strip()]
    expected = OLD[name].splitlines()
    if name == 'log.xray':
        return bool(lines) and all(x == expected[0] for x in lines)
    return lines == expected


def migrate(source, mode='install'):
    paths = {name: CRON / name for name in (*OLD, NEW_NAME)}
    paths['helper'] = HELPER
    before = {}
    for name, path in paths.items():
        s = regular(path)
        if s is None:
            before[name] = None
            continue
        data = path.read_bytes()
        valid = (b'# AUTOSCRIPT LOG MANAGEMENT V1\n' in data.splitlines(keepends=True)[:3]
                 if name == 'helper' else known(name, data))
        if not valid:
            print('log management: custom file, skipped:', path, file=sys.stderr)
            return 1
        before[name] = (data, stat.S_IMODE(s.st_mode))
    if mode == 'update' and before[NEW_NAME] is None and any(before[name] is None for name in OLD):
        print('log management: legacy schedule incomplete/disabled; not re-enabled')
        return 0
    if POLICY == 'adaptive':
        desired = {name: None for name in OLD}
        desired[NEW_NAME] = (NEW.encode(), 0o644)
        desired['helper'] = (source.read_bytes(), 0o755)
        order = ['helper', *OLD, NEW_NAME]
    elif POLICY == 'legacy':
        # Restore stock schedule. Existing custom files have already been rejected.
        desired = {name: (data.encode(), 0o644) for name, data in OLD.items()}
        desired[NEW_NAME] = None
        desired['helper'] = before['helper']  # unused after cron removal
        order = [NEW_NAME, *OLD, 'helper']
    else:
        raise ValueError('invalid policy')
    if before == desired:
        print('log management: already configured'); return 0
    BACKUP.mkdir(mode=0o700, parents=True, exist_ok=True)
    saved = Path(tempfile.mkdtemp(prefix='backup.', dir=BACKUP))
    for name, entry in before.items():
        if entry is not None: atomic(saved / name, entry[0], entry[1])
    (saved / 'absent.txt').write_text('\n'.join(name for name, entry in before.items() if entry is None) + '\n')
    changed = []
    try:
        for name in order:
            if before[name] == desired[name]: continue
            path = paths[name]
            s = regular(path)
            current = None if s is None else (path.read_bytes(), stat.S_IMODE(s.st_mode))
            if current != before[name]: raise OSError('concurrent change: ' + str(path))
            if desired[name] is None: path.unlink(missing_ok=True)
            else: atomic(path, *desired[name])
            changed.append(name)
    except OSError:
        for name in reversed(changed):
            try:
                if before[name] is None: paths[name].unlink(missing_ok=True)
                else: atomic(paths[name], *before[name])
            except OSError as exc: print('rollback failed:', exc, file=sys.stderr)
        print('backup:', saved, file=sys.stderr)
        raise
    print('log management:', POLICY, 'backup:', saved)
    return 0


def open_log(path):
    if regular(path) is None: return None
    fd = os.open(path, os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK)
    s = os.fstat(fd)
    if not stat.S_ISREG(s.st_mode) or s.st_nlink != 1:
        os.close(fd); raise OSError('unsafe log: ' + str(path))
    return os.fdopen(fd, 'r+b', buffering=0)


def same_file(path, stream):
    s = regular(path)
    f = os.fstat(stream.fileno())
    return s is not None and (s.st_dev, s.st_ino) == (f.st_dev, f.st_ino)


def trim(path, threshold, retain=False):
    s = regular(path)
    if s is None or s.st_size <= threshold: return
    stream = open_log(path)
    if stream is None: return
    with stream as f:
        if same_file(path, f) and os.fstat(f.fileno()).st_size > threshold:
            if retain:
                initial=os.fstat(f.fileno()).st_size
                archive=path.with_name(path.name+'.autoscript-prev')
                if regular(archive) is not None and archive.stat().st_uid != os.geteuid():
                    raise OSError('unsafe diagnostic archive')
                start=max(0,initial-threshold)
                f.seek(start); data=f.read(initial-start)
                if start: data=data.partition(b'\n')[2]
                if not same_file(path,f) or os.fstat(f.fileno()).st_size != initial: return
                atomic(archive,data,0o600)
                # Never discard newly written records intentionally; log writer is not locked.
                if not same_file(path,f) or os.fstat(f.fileno()).st_size != initial: return
            f.truncate(0)


def clean_xray(now):
    path = LOG / 'xray/access.log'
    snap = RUN / 'access-before-clean.log'
    # Serialize only with the already existing quota/Smart IP lock. If busy,
    # defer the access cleanup rather than drop evidence or block the cron.
    with LOCK.open('a') as mutex:
        try: fcntl.flock(mutex, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError: return
        if regular(path) is None: return
        stream = open_log(path)
        if stream is None: return
        with stream as f:
            size = os.fstat(f.fileno()).st_size
            if not size:
                snap.unlink(missing_ok=True); return
            start = max(0, size - TAIL_CAP)
            f.seek(start)
            data = f.read(size - start)
            if start: data = data.partition(b'\n')[2]
            # Do not carry partial lines or records outside the Smart IP window.
            cutoff = datetime.datetime.fromtimestamp(now - WINDOW - 1).strftime('%Y/%m/%d %H:%M:%S').encode()
            upper = datetime.datetime.fromtimestamp(now + 1).strftime('%Y/%m/%d %H:%M:%S').encode()
            recent = b''.join(line for line in data.splitlines(keepends=True)
                              if line.endswith(b'\n') and cutoff <= line.lstrip()[:19] <= upper)
            # Defer if the producer wrote more, except under disk pressure.
            # In-place truncation cannot be atomic with a live Xray writer.
            if not same_file(path, f): return
            current = os.fstat(f.fileno()).st_size
            if current < size or (current != size and current < PRESSURE_CAP): return
            RUN.mkdir(mode=0o700, parents=True, exist_ok=True)
            if recent: atomic(snap, recent, 0o600)
            else: snap.unlink(missing_ok=True)
            if same_file(path, f):
                current = os.fstat(f.fileno()).st_size
                if current == size or (current >= size and current >= PRESSURE_CAP):
                    if current != size:
                        print('log management: busy access log over pressure threshold; sample may be incomplete', file=sys.stderr)
                    f.truncate(0)


def clean():
    with CLEAN_LOCK.open('a') as mutex:
        try: fcntl.flock(mutex, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError: return 0
        failed = False
        for action in (lambda: clean_xray(int(time.time())),
                       lambda: trim(LOG / 'nginx/access.log', 0),
                       lambda: trim(LOG / 'xray/error.log', 5*1024**2, retain=True),
                       lambda: trim(LOG / 'nginx/error.log', 5*1024**2, retain=True),
                       lambda: trim(LOG / 'syslog', 10*1024**2, retain=True)):
            try: action()
            except OSError as exc:
                print('log management:', exc, file=sys.stderr); failed = True
        return int(failed)


def main():
    if os.geteuid() != 0: return 1
    if len(sys.argv) != 3: return 1
    if sys.argv[2] == '--clean': return clean()
    if sys.argv[2] not in ('--install', '--update'): return 1
    with CLEAN_LOCK.open('a') as mutex:
        fcntl.flock(mutex, fcntl.LOCK_EX)
        return migrate(Path(sys.argv[1]), sys.argv[2][2:])


if __name__ == '__main__':
    try: sys.exit(main())
    except (OSError, ValueError) as exc:
        print('log management:', exc, file=sys.stderr); sys.exit(1)
PYLOG
