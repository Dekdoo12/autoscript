#!/usr/bin/env python3
"""One snapshot of managed SSH sessions. No daemon restart or password locking."""
import argparse
import collections
import datetime as dt
import ipaddress
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import json
import fcntl

AUTH = re.compile(r"(?:sshd(?:-session)?\[(\d+)\]: Accepted \S+ for (\S+) from (\S+) port \d+|dropbear\[(\d+)\]: (?:Password|Pubkey) auth succeeded for '([^']+)' from (\S+))")
USER = re.compile(r'[a-zA-Z_][a-zA-Z0-9_.-]*\$?\Z')
PROC = Path('/proc')


def account_map(passwd=Path('/etc/passwd'), db=Path('/etc/ssh/.ssh.db'), limits=Path('/etc/kyt/limit/ssh/ip')):
    # Only explicitly managed local VPN accounts, never an interactive admin.
    managed = set()
    if db.is_file():
        with db.open(errors='replace') as f:
            for line in f:
                fields = line.split()
                if len(fields) >= 2 and fields[0] == '#ssh#':
                    managed.add(fields[1])
    if limits.is_dir():
        managed.update(p.name for p in limits.iterdir() if p.is_file() and not p.is_symlink())
    result = {}
    # Protect explicit administrator groups too, even if the account uses nologin.
    admins=set(); admin_gids=set()
    if passwd == Path('/etc/passwd'):
        try:
            with open('/etc/group',errors='replace') as groups:
                for line in groups:
                    parts=line.rstrip('\n').split(':')
                    if len(parts)==4 and parts[0] in ('sudo','wheel','admin','root'):
                        admins.update(parts[3].split(','))
                        admin_gids.add(parts[2])
        except OSError:
            pass
    with passwd.open(errors='replace') as f:
        for line in f:
            fields = line.rstrip('\n').split(':')
            if len(fields) != 7:
                continue
            u, _, uid, gid, _, _, shell = fields
            if u in managed and u not in admins and gid not in admin_gids and USER.fullmatch(u) and uid.isdigit() and 1000 <= int(uid) < 65534 and shell in ('/bin/false', '/usr/bin/false', '/usr/sbin/nologin', '/sbin/nologin'):
                result[u] = int(uid)
    return result


def read_proc(pid):
    p = PROC / str(pid)
    try:
        path = os.readlink(p / 'exe')
        exe = os.path.basename(path)
        if path not in ('/usr/sbin/sshd','/usr/lib/openssh/sshd-session','/usr/libexec/sshd-session','/usr/sbin/sshd-session','/usr/sbin/dropbear','/usr/bin/dropbear'):
            return None
        stat = (p / 'stat').read_text().rsplit(')', 1)[1].split()
        # Authenticated OpenSSH monitor runs as root; Dropbear may drop UID.
        uid = int(re.search(r'(?m)^Uid:\s+(\d+)', (p / 'status').read_text())[1])
        title = (p / 'cmdline').read_bytes().replace(b'\0', b' ').decode(errors='replace').strip()
        return (int(stat[1]), int(stat[19]), exe, uid, title)
    except (OSError, IndexError, ValueError, TypeError):
        return None


def process_snapshot():
    result = {}
    for p in PROC.iterdir():
        if p.name.isdigit():
            item = read_proc(int(p.name))
            if item:
                result[int(p.name)] = item
    return result


def parse_time(line, now):
    # rsyslog ISO timestamp or classic syslog timestamp (local time).
    try:
        first = line.split(None, 1)[0]
        if re.match(r'\d{4}-\d\d-\d\dT', first):
            return dt.datetime.fromisoformat(first.replace('Z', '+00:00')).timestamp()
        stamp = dt.datetime.strptime(str(now.year) + ' ' + line[:15], '%Y %b %d %H:%M:%S')
        if stamp.timestamp() > now.timestamp() + 86400:
            stamp = stamp.replace(year=now.year-1)
        return stamp.timestamp()
    except (ValueError, IndexError):
        return None


def parse_auth(line):
    m = AUTH.search(line)
    if not m:
        return None
    if m[1]:
        pid, user, ip, kind = int(m[1]), m[2], m[3], 'sshd'
    else:
        pid, user, ip, kind = int(m[4]), m[5], m[6], 'dropbear'
        ip = ip.rsplit(':', 1)[0].strip('[]')
    try:
        ip = str(ipaddress.ip_address(ip))
    except ValueError:
        return None
    return pid, user, ip, kind


def candidates(procs, accounts, records, boot, hz):
    found = {}
    children = collections.defaultdict(set)
    for c in procs.values():
        if c[2] in ('sshd','sshd-session'): children[c[0]].add(c[3])
    for record in records:
        stamp, line, trusted = record
        auth = parse_auth(line)
        if not auth or stamp is None:
            continue
        pid, user, ip, kind = auth
        p = procs.get(pid)
        if not p or user not in accounts:
            continue
        parent, start, exe, uid, title = p
        # Reject stale PID reuse; classic syslog has one-second precision.
        if stamp < (boot + start / hz if trusted else int(boot + start / hz)):
            continue
        if kind == 'sshd':
            if exe not in ('sshd', 'sshd-session') or uid != 0 or not re.fullmatch(r'sshd(?:-session)?: '+re.escape(user)+r' \[priv\]', title):
                continue
            if accounts[user] not in children[pid]:
                continue
        else:
            # A live listener can have a different parent; never signal it.
            par = procs.get(parent)
            if exe != 'dropbear' or uid not in (0, accounts[user]) or (uid == 0 and not trusted) or not par or par[2] != 'dropbear' or par[3] != 0 or par[1] >= start:
                continue
        if pid not in found or stamp >= found[pid][0]:
            found[pid] = (stamp, (pid, user, ip, kind, start))
    return [v[1] for v in found.values()]


def auth_records(earliest):
    now = dt.datetime.now()
    for path in ('/var/log/auth.log.1', '/var/log/auth.log', '/var/log/secure.1', '/var/log/secure'):
        try:
            with open(path, 'rb') as f:
                # Bounded tail, once per file. Missing/rotated auth evidence is not guessed.
                size=os.fstat(f.fileno()).st_size
                if size>16*1024*1024:
                    f.seek(size-16*1024*1024); f.readline()
                for raw in f:
                    line=raw.decode(errors='replace')
                    if 'Accepted ' in line or 'auth succeeded' in line:
                        stamp = parse_time(line, now)
                        if stamp is not None and stamp >= earliest - 1:
                            yield stamp, line, False
        except OSError:
            continue


def journal_records(earliest):
    # Trusted journal metadata prevents accepting forged syslog tags for root-owned Dropbear children.
    import tempfile
    try:
        with tempfile.TemporaryFile(mode='w+t') as out:
            r = subprocess.run(['journalctl','-b','--since',f'@{int(earliest)-1}','--no-pager','-o','json','--grep','Accepted |auth succeeded','--lines=20000','-t','sshd','-t','sshd-session','-t','dropbear'], stdout=out, stderr=subprocess.DEVNULL, timeout=10)
            if r.returncode == 0:
                out.seek(0)
                for line in out:
                    try:
                        entry = json.loads(line)
                        pid = int(entry['_PID']); exe = entry['_EXE']; msg = entry['MESSAGE']
                        if exe not in ('/usr/sbin/sshd','/usr/lib/openssh/sshd-session','/usr/libexec/sshd-session','/usr/sbin/sshd-session','/usr/sbin/dropbear','/usr/bin/dropbear') or not isinstance(msg,str):
                            continue
                        name = os.path.basename(exe)
                        yield int(entry['__REALTIME_TIMESTAMP'])/1000000, f'{name}[{pid}]: {msg}', True
                    except (ValueError, KeyError, TypeError):
                        continue
    except (OSError, subprocess.TimeoutExpired):
        pass


def snapshot(accounts):
    procs = process_snapshot()
    if not procs or not accounts:
        return [], procs
    boot = int(next(l.split()[1] for l in (PROC/'stat').read_text().splitlines() if l.startswith('btime ')))
    hz = os.sysconf('SC_CLK_TCK')
    # Do not query journal if current/previous auth log already identifies all eligible monitors.
    titles = {f'{exe}: {u} [priv]' for u in accounts for exe in ('sshd','sshd-session')}
    potential = {pid for pid,p in procs.items() if (p[2].startswith('sshd') and p[4] in titles) or (p[2]=='dropbear' and p[0] in procs and procs[p[0]][2]=='dropbear')}
    if not potential:
        return [], procs
    earliest = min(boot+procs[pid][1]/hz for pid in potential)
    found = candidates(procs, accounts, auth_records(earliest), boot, hz)
    if potential - {s[0] for s in found}:
        more = candidates(procs, accounts, journal_records(earliest), boot, hz)
        found = list({s[0]:s for s in found+more}.values())
    return found, procs


def limit_for(user, root=Path('/etc/kyt/limit/ssh/ip')):
    try:
        p = root / user
        if p.is_symlink():
            return None
        value = p.read_text().strip()
    except FileNotFoundError:
        return 2
    except OSError:
        return None
    return int(value) if re.fullmatch(r'[1-9][0-9]{0,5}', value) else None


def excess(sessions, global_limit=None, lookup=limit_for):
    grouped = collections.defaultdict(list)
    for s in sessions:
        grouped[s[1]].append(s)
    for u, items in grouped.items():
        lim = lookup(u)
        if lim is None:
            print(f'Limit tidak valid untuk {u}; sesi tidak ditindak.', file=sys.stderr)
            continue
        if global_limit is not None:
            lim = min(lim, global_limit)
        # Retain oldest sessions; terminate only surplus, newest first.
        for s in reversed(sorted(items, key=lambda s:(s[4],s[0]))[lim:]):
            yield s


def terminate(s, procs):
    pid, user, ip, kind, start = s
    # pidfd prevents signaling a reused PID. Fail closed on unsupported kernels.
    if not hasattr(os,'pidfd_open') or not hasattr(signal,'pidfd_send_signal'):
        raise RuntimeError('pidfd tidak tersedia; tidak ada kill yang aman')
    # OpenSSH child belongs to this authenticated monitor. Do not touch shell or other users.
    targets = [pid] + [p for p, item in procs.items() if kind == 'sshd' and item[0] == pid and item[2] in ('sshd','sshd-session') and item[1] >= start]
    handles = []
    try:
        for p in targets:
            try:
                fd = os.pidfd_open(p)
            except ProcessLookupError:
                continue
            handles.append((p,fd))
            if read_proc(p) != procs.get(p):
                return False
        if not handles or handles[0][0] != pid:
            return False
        for p,fd in reversed(handles):
            try:
                signal.pidfd_send_signal(fd, signal.SIGTERM)
            except ProcessLookupError:
                pass
        return True
    finally:
        for _,fd in handles:
            os.close(fd)


def notify(counts):
    if not counts:
        return
    try:
        import urllib.request, urllib.parse
        db=Path('/etc/bot/.bot.db')
        if not db.is_file(): return
        entries=[l.split() for l in db.read_text().splitlines() if l.startswith('#bot# ')]
        if len(entries)!=1 or len(entries[0])<3: return
        _, token, chat = entries[0][:3]
        if not re.fullmatch(r'[0-9]+:[A-Za-z0-9_-]+',token) or not re.fullmatch(r'-?[0-9]+',chat): return
        text='NOTIFICATIONS MULTI LOGIN SSH\n'+'\n'.join(f'{u}: {n} sesi berlebih dikirimi SIGTERM' for u,n in sorted(counts.items()))
        # One request, plain text, bounded payload. Use only owner's configured bot.
        data=urllib.parse.urlencode({'chat_id':chat,'text':text[:3900]}).encode()
        with urllib.request.urlopen(f'https://api.telegram.org/bot{token}/sendMessage',data=data,timeout=5) as r: r.read(1024)
    except (OSError, ValueError):
        print('Notifikasi Telegram SSH tidak terkirim.',file=sys.stderr)

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('mode', choices=['list','counts','enforce'])
    parser.add_argument('maximum', nargs='?', type=int)
    args=parser.parse_args()
    if os.geteuid()!=0:
        parser.error('Jalankan sebagai root')
    if args.maximum is not None and not 1 <= args.maximum <= 999999:
        parser.error('Limit harus 1–999999')
    if args.mode=='enforce':
        lock=open('/run/lock/kizaru-ssh-sessions.lock','a')
        try: fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError: return 0
    accounts=account_map()
    sessions, procs=snapshot(accounts)
    if args.mode=='list':
        for pid,user,ip,kind,_ in sorted(sessions): print(pid,user,ip,kind)
    elif args.mode=='counts':
        for u,n in sorted(collections.Counter(s[1] for s in sessions).items()):
            lim=limit_for(u); print(u,n,lim if lim is not None else '?')
    else:
        counts=collections.Counter()
        current=account_map()
        for s in excess(sessions,args.maximum):
            if current.get(s[1]) != accounts.get(s[1]): continue
            if terminate(s,procs):
                counts[s[1]]+=1
                msg=f'{dt.datetime.now().isoformat(timespec="seconds")} - {s[1]} - SIGTERM sesi berlebih PID {s[0]}'
                print(msg)
                # Existing auto-kill log, no credentials or public IP.
                fd=os.open('/root/log-limit.txt',os.O_WRONLY|os.O_APPEND|os.O_CREAT|os.O_NOFOLLOW,0o600)
                with os.fdopen(fd,'a') as f: f.write(msg+'\n')
        notify(counts)
    return 0

if __name__=='__main__':
    try: sys.exit(main())
    except (OSError, RuntimeError, ValueError) as e:
        print(f'Pemeriksaan SSH gagal: {e}',file=sys.stderr); sys.exit(1)
