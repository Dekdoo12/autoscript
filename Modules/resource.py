#!/usr/bin/env python3
"""Stage 6: conservative resource maintenance. No account, network or auth edits."""
import argparse
import contextlib
import fcntl
import grp
import os
from pathlib import Path
import pwd
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile

HEADER = '# KIZARU STORE VPN stage6 (managed)\nSHELL=/bin/sh\nPATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n'
HELPER = '/usr/local/sbin/kizaru-resource'
CRON = Path('/etc/cron.d')
CONF = Path('/etc/kizaru-resource')
ROTATE = CONF/'xray.logrotate'
STATE = '/var/lib/logrotate/kizaru-xray.status'
BACKUPS = Path('/var/backups/kizaru')
SCHEDULE = ('59 * * * *','10 */6 * * *','10 */12 * * *','0 0 * * *','10 0 */7 * *','10 0 1 * *')
BACKUP_SCHEDULE = ('57 * * * *',)+SCHEDULE[1:]
LEGACY = {
    'daily_reboot': {'0 3 * * * root /sbin/reboot'},
    'logclean': {'*/10 * * * * root truncate -s 0 /var/log/syslog && truncate -s 0 /var/log/nginx/error.log && truncate -s 0 /var/log/nginx/access.log && truncate -s 0 /var/log/xray/error.log && truncate -s 0 /var/log/xray/access.log'},
    'log.nginx': {'*/1 * * * * root echo -n > /var/log/nginx/access.log'},
    'log.xray': {'*/1 * * * * root echo -n > /var/log/xray/access.log'},
    'daily_backup': {'0 23 * * * root /usr/local/bin/daily_backup'},
    'backup_otomatis': {s+' root /usr/local/bin/backup_otomatis' for s in BACKUP_SCHEDULE},
    'xp_sc': {'1 0 * * * root /usr/local/bin/xp_sc'},
    'xp_all': {'0 2 * * * root /usr/local/sbin/xp'},
    'reboot_otomatis': {s+' root /usr/local/bin/reboot_otomatis' for s in SCHEDULE},
}

def run(*args, timeout=60, check=True, **kwargs):
    return subprocess.run(args, check=check, timeout=timeout, text=True, **kwargs)

@contextlib.contextmanager
def lock(name, nonblocking=True):
    with open('/run/lock/kizaru-'+name+'.lock','a') as f:
        try: fcntl.flock(f,fcntl.LOCK_EX | (fcntl.LOCK_NB if nonblocking else 0))
        except BlockingIOError: raise ValueError('Job lain sedang berjalan: '+name)
        yield

def read(p):
    p=Path(p)
    if p.is_symlink(): raise ValueError('Symlink ditolak: '+str(p))
    if not p.exists(): return None
    s=p.stat()
    if not stat.S_ISREG(s.st_mode) or s.st_uid!=0 or s.st_mode & 0o022:
        raise ValueError('File bukan konfigurasi root yang aman: '+str(p))
    return p.read_text()

def atomic(p, text, mode=0o644):
    p=Path(p)
    if p.is_symlink(): raise ValueError('Symlink ditolak: '+str(p))
    if text is None:
        p.unlink(missing_ok=True); return
    fd,tmp=tempfile.mkstemp(prefix='.kizaru-',dir=p.parent)
    try:
        with os.fdopen(fd,'w') as f:
            os.fchmod(f.fileno(),mode); f.write(text); f.flush(); os.fsync(f.fileno())
        os.replace(tmp,p)
    finally:
        if os.path.exists(tmp): os.unlink(tmp)

def jobs(text):
    if not text: return []
    return [' '.join(x.split()) for x in text.splitlines() if x.strip() and not x.lstrip().startswith('#') and not re.match(r'^\s*(?:SHELL|PATH)\s*=',x)]

def managed(schedule, job):
    return HEADER+schedule+' root '+HELPER+' '+job+'\n'

def known(name,text):
    if text is None: return True
    # Non-stock environment settings may change behavior; leave such jobs alone.
    for l in text.splitlines():
        if re.match(r'^\s*(?:SHELL|PATH)\s*=',l) and l.strip() not in ('SHELL=/bin/sh','PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin','PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin'):
            return False
    lines=jobs(text)
    if name=='daily_backup': expected={s+' root '+HELPER+' backup-run' for s in ('0 23 * * *',)+BACKUP_SCHEDULE}
    elif name=='backup_otomatis': expected={s+' root '+HELPER+' backup-run' for s in BACKUP_SCHEDULE}
    elif name=='reboot_otomatis': expected={s+' root '+HELPER+' reboot-run' for s in SCHEDULE}
    elif name=='xp_sc': expected={'1 0 * * * root '+HELPER+' run-job expsc'}
    elif name=='xp_all': expected={'0 2 * * * root '+HELPER+' run-job xp'}
    else: expected=set()
    return len(lines)==1 and (lines[0] in LEGACY.get(name,set()) or (text.startswith(HEADER) and lines[0] in expected))

def plan_cron(current, fresh=False):
    changes={}; notes=[]
    for name in ('daily_reboot','logclean','log.nginx','log.xray'):
        if current.get(name) is not None:
            if known(name,current[name]): changes[name]=None
            else: notes.append('Custom dipertahankan, review manual: '+name)
    for name,schedule,job in (('xp_sc','1 0 * * *','expsc'),('xp_all','0 2 * * *','xp')):
        if fresh or current.get(name) is not None:
            if known(name,current.get(name)): changes[name]=managed(schedule,'run-job '+job)
            else: notes.append('Custom dipertahankan: '+name)
    daily=current.get('daily_backup'); custom=current.get('backup_otomatis')
    if not known('daily_backup',daily) or not known('backup_otomatis',custom):
        notes.append('Jadwal backup custom dipertahankan; periksa kemungkinan duplikasi.')
    elif custom is not None:
        # Existing user-chosen schedule takes precedence over old daily default.
        schedule=' '.join(jobs(custom)[0].split()[:5]); changes['backup_otomatis']=managed(schedule,'backup-run')
        if daily is not None: changes['daily_backup']=None
    elif fresh or daily is not None:
        schedule=' '.join(jobs(daily)[0].split()[:5]) if daily else '0 23 * * *'
        changes['daily_backup']=managed(schedule,'backup-run')
    reboot=current.get('reboot_otomatis')
    if reboot is not None:
        if known('reboot_otomatis',reboot):
            schedule=' '.join(jobs(reboot)[0].split()[:5]); changes['reboot_otomatis']=managed(schedule,'reboot-run')
            notes.append('Auto-reboot pilihan pengguna dipertahankan; gunakan menu untuk OFF.')
        else: notes.append('Auto-reboot custom dipertahankan.')
    return changes,notes

def backup_paths(paths):
    args=[str(p).lstrip('/') for p in paths]
    r=run('/usr/local/sbin/kizaru-backup','create','resource-config',*args,timeout=300,capture_output=True)
    print('Backup konfigurasi: '+r.stdout.strip(),flush=True)
    return r.stdout.strip()

def apply_files(changes):
    old={p:read(p) for p in changes}
    changes={p:v for p,v in changes.items() if old[p]!=v}
    if not changes: print('Tidak ada perubahan konfigurasi.'); return
    modes={p:stat.S_IMODE(p.stat().st_mode) if old[p] is not None else 0o644 for p in changes}
    backup_paths(changes)
    done=[]
    try:
        for p,value in changes.items():
            if read(p)!=old[p]: raise ValueError('Konfigurasi berubah bersamaan: '+str(p))
            atomic(p,value,modes[p]); done.append(p)
    except BaseException:
        for p in reversed(done): atomic(p,old[p],modes[p])
        raise

def logrotate_conf(user,group):
    if not all(re.fullmatch(r'[A-Za-z0-9_-]+',x) for x in (user,group)): raise ValueError('Nama user/group log tidak valid')
    return f'''# KIZARU STORE VPN stage6 - standalone logrotate, not included in /etc/logrotate.conf
/var/log/xray/access.log /var/log/xray/error.log {{
    su {user} {group}
    daily
    maxsize 32M
    rotate 7
    missingok
    notifempty
    compress
    delaycompress
    nodateext
    copytruncate
}}
'''

def rotation_plan():
    # Honor distribution/admin logrotate rules, including glob matches.
    if not shutil.which('logrotate'): raise ValueError('Pasang logrotate via APT dahulu.')
    result=run('logrotate','-d','/etc/logrotate.conf',capture_output=True,check=False)
    if result.returncode: raise ValueError('Konfigurasi logrotate sistem gagal validasi; periksa logrotate -d /etc/logrotate.conf')
    report=result.stdout+result.stderr
    if not re.search(r'(?:considering log|rotating pattern:) /var/log/nginx/',report):
        raise ValueError('Rule logrotate Nginx distro tidak ditemukan; periksa /etc/logrotate.d/nginx sebelum migrasi.')
    if re.search(r'considering log /var/log/xray/(?:access|error)\.log(?:\s|$)',report):
        if read(ROTATE) is not None or read(CRON/'kizaru_xray_log') is not None:
            raise ValueError('Dua konfigurasi logrotate Xray terdeteksi; review manual.')
        print('Rotasi Xray sudah dikelola sistem; tidak menambah rule duplikat. Pastikan kedua log access/error tercakup.')
        return {}
    directory=Path('/var/log/xray')
    if directory.is_symlink() or not directory.is_dir(): raise ValueError('Direktori log Xray tidak valid.')
    info=directory.stat(); uid,gid=info.st_uid,info.st_gid
    for name in ('access.log','error.log'):
        p=directory/name
        if p.is_symlink() or (p.exists() and (not p.is_file() or (uid!=0 and p.stat().st_uid!=uid))):
            raise ValueError('Ownership/path log tidak cocok; review manual: '+str(p))
    cfg=logrotate_conf(pwd.getpwuid(uid).pw_name,grp.getgrgid(gid).gr_name)
    if read(ROTATE) not in (None,cfg): raise ValueError('Konfigurasi rotasi custom dipertahankan: '+str(ROTATE))
    cron=managed('17 * * * *','rotate-logs')
    if read(CRON/'kizaru_xray_log') not in (None,cron): raise ValueError('Jadwal rotasi custom dipertahankan.')
    # Validate candidate without rotating or writing any real log/state file.
    with tempfile.NamedTemporaryFile(mode='w',prefix='kizaru-logrotate-') as f:
        f.write(cfg); f.flush(); run('logrotate','-d','-s','/dev/null',f.name,capture_output=True)
    return {ROTATE:cfg,CRON/'kizaru_xray_log':cron}

def memory_cleanup(text):
    """Retire only recognizable legacy V5 memory tuning, not arbitrary admin values."""
    if text is None: return None
    def old_buffer(key):
        return re.search(r'(?m)^(?:# KIZARU stage5 retired: )?\s*'+re.escape(key)+r'\s*=\s*67108864\s*$',text)
    if not all(old_buffer(k) for k in ('net.core.rmem_default','net.core.wmem_default')): return text
    for k,v in (('vm.swappiness','1'),('vm.overcommit_memory','1')):
        lines=re.findall(r'(?m)^\s*'+re.escape(k)+r'\s*=\s*([^#\n]+)',text)
        if len(lines)!=1 or lines[0].strip()!=v: return text
    return re.sub(r'(?m)^([ \t]*vm\.(?:swappiness|overcommit_memory)\s*=\s*1[ \t]*)$',r'# KIZARU stage6 retired: \1',text)


def maintenance(fresh=False, dry=False):
    current={name:read(CRON/name) for name in LEGACY}
    changes,notes=plan_cron(current,fresh)
    paths={CRON/k:v for k,v in changes.items()}
    # Do not remove old cleaners unless logrotate is available and a replacement is valid.
    paths.update(rotation_plan())
    if not fresh:
        p=Path('/etc/sysctl.conf'); old=read(p); new=memory_cleanup(old)
        if new!=old:
            paths[p]=new
            notes.append('Tuning VM bawaan lama dinonaktifkan pada file. Nilai runtime tetap sampai reboot maintenance; drop-in admin dipertahankan.')
    for note in notes: print(note)
    for p,value in paths.items():
        if read(p)!=value: print(('Hapus jadwal bawaan: ' if value is None else 'Tulis: ')+str(p))
    if not dry: apply_files(paths)
    print('Jadwal administrator di crontab/timer lain tidak diubah. Nginx/syslog mengikuti logrotate distro.')

def low_priority(*args, timeout=1800, **kwargs):
    # Nice and best-effort I/O priority; ionice is optional on constrained VPS.
    cmd=['nice','-n','10']
    if shutil.which('ionice'):
        test=run('ionice','-c','2','-n','7','true',check=False,capture_output=True)
        if test.returncode==0: cmd+=['ionice','-c','2','-n','7']
    # timeout wraps descendants (tar/zip/curl) so no orphan job keeps doing I/O.
    cmd+=['timeout','--kill-after=30s',str(timeout)+'s',*args]
    return run(*cmd,timeout=timeout+40,**kwargs)

def free_enough(path):
    d=shutil.disk_usage(path)
    return d.free>=max(512*1024**2,d.total//10)

def completed_automatic(base=BACKUPS):
    found=[]
    for p in base.iterdir():
        if not re.fullmatch(r'\d{8}T\d{6}Z-scheduled-[A-Za-z0-9]+',p.name) or p.is_symlink() or not p.is_dir(): continue
        st=p.stat()
        if st.st_uid==0 and stat.S_IMODE(st.st_mode)==0o700 and all((p/f).is_file() and not (p/f).is_symlink() for f in ('COMPLETE','SHA256SUMS','files.tar.gz')): found.append(p)
    return sorted(found,key=lambda p:p.name,reverse=True)

def retain_automatic(base=BACKUPS,keep=7):
    for p in completed_automatic(base)[keep:]:
        shutil.rmtree(p)

def append_status(path,text):
    fd=os.open(path,os.O_WRONLY|os.O_APPEND|os.O_CREAT|os.O_NOFOLLOW|os.O_NONBLOCK,0o600)
    with os.fdopen(fd,'a') as f:
        s=os.fstat(f.fileno())
        if not stat.S_ISREG(s.st_mode) or s.st_uid!=0: raise ValueError('Log status tidak aman')
        os.fchmod(f.fileno(),0o600); f.write(text+'\n')

def backup_run():
    import datetime
    if not free_enough('/var/backups'): raise ValueError('Disk bebas kurang dari 512 MiB atau 10%; backup dilewati tanpa menghapus backup lama.')
    with lock('resource-backup'):
        # Local backup by default; legacy Telegram schedule requires explicit local credentials.
        mode=read(CONF/'backup-mode') or 'local\n'
        if mode.strip() not in ('local','telegram'): raise ValueError('Mode backup tidak dikenal')
        try:
            r=low_priority('/usr/local/sbin/kizaru-backup','create','scheduled',capture_output=True)
            ident=r.stdout.strip()
            run('/usr/local/sbin/kizaru-backup','verify',ident,timeout=300,capture_output=True)
            # Delete only completed scheduled backups, never manual, update or rollback backups.
            with open(BACKUPS/'.lock','a') as guard:
                fcntl.flock(guard,fcntl.LOCK_EX)
                retain_automatic()
            if mode.strip()=='telegram':
                low_priority('env','KIZARU_BACKUP_LOCAL_CONFIG=1','/usr/local/sbin/backer','-r','now',timeout=1800)
        except BaseException:
            append_status('/root/log-backup.txt',datetime.datetime.now().isoformat(timespec='seconds')+' GAGAL/parsial (lihat output cron)'); raise
        append_status('/root/log-backup.txt',datetime.datetime.now().isoformat(timespec='seconds')+' OK '+ident)
        print('Backup lokal terverifikasi: '+ident)

def schedule(kind,choice):
    if kind=='backup': names=('daily_backup','backup_otomatis'); schedules=BACKUP_SCHEDULE; job='backup-run'
    elif kind=='reboot': names=('daily_reboot','reboot_otomatis'); schedules=SCHEDULE; job='reboot-run'
    else: raise ValueError('Jenis jadwal tidak valid')
    if choice not in range(0,7): raise ValueError('Pilihan jadwal tidak valid')
    for n in names:
        if not known(n,read(CRON/n)): raise ValueError('Jadwal custom tidak ditimpa: '+n)
    changes={CRON/n:None for n in names}
    if choice: changes[CRON/names[-1]]=managed(schedules[choice-1],job)
    apply_files(changes)

def swap_size(mem_mib, free_mib, total_mib):
    # Conservative fallback, not a hard performance guarantee. Keep disk reserve.
    if mem_mib>=4096: return 0
    wanted=512 if mem_mib<=768 else 1024 if mem_mib<=2048 else 512
    return wanted if free_mib-wanted>=max(1024,total_mib//10) else 0

def memory_info():
    out={}
    for l in Path('/proc/meminfo').read_text().splitlines():
        if ':' in l:
            k,v=l.split(':',1); fields=v.split()
            if fields and fields[0].isdigit(): out[k]=int(fields[0])//1024
    return out

def swap_plan():
    m=memory_info(); d=shutil.disk_usage('/')
    if m.get('SwapTotal',0)>0: return 0,'Swap aktif sudah ada; tidak diubah.'
    fstab=read(Path('/etc/fstab'))
    if fstab is None: return 0,'fstab tidak tersedia.'
    if any(len(l.split())>=3 and l.split()[2]=='swap' for l in fstab.splitlines() if l.strip() and not l.lstrip().startswith('#')): return 0,'Entri swap sudah ada di fstab; periksa manual.'
    p=Path('/swapfile')
    if p.exists() or p.is_symlink(): return 0,'/swapfile sudah ada; tidak ditimpa.'
    fs=run('findmnt','-n','-o','FSTYPE','-T','/',capture_output=True,check=False).stdout.strip()
    if fs not in ('ext4','xfs'): return 0,'Filesystem/virtualisasi memerlukan pengaturan swap manual: '+fs
    mib=swap_size(m.get('MemTotal',4096),d.free//1024**2,d.total//1024**2)
    return mib,('Buat swap baru %s MiB, tanpa mengubah swap lama.'%mib if mib else 'RAM cukup atau ruang disk terbatas; swap tidak dibuat otomatis.')

def swap_ensure(fstab=Path('/etc/fstab'), p=Path('/swapfile')):
    mib,msg=swap_plan(); print(msg)
    if not mib: return
    old=read(fstab); backup_paths([fstab])
    active=False
    fd=os.open(p,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600); os.close(fd)
    try:
        low_priority('dd','if=/dev/zero','of='+str(p),'bs=1M',f'count={mib}','conv=fsync','status=none',timeout=600)
        run('mkswap',str(p)); run('swapon',str(p)); active=True
        if read(fstab)!=old: raise ValueError('fstab berubah; swap aktif tetapi persistensi perlu diatur manual.')
        atomic(fstab,old.rstrip('\n')+'\n'+str(p)+' none swap sw 0 0\n',stat.S_IMODE(fstab.stat().st_mode))
    except BaseException:
        if not active: p.unlink(missing_ok=True)
        else: print('Swap aktif dipertahankan; tidak menjalankan swapoff. Cek /etc/fstab.',file=sys.stderr)
        raise

def status():
    for cmd in (('free','-h'),('swapon','--show'),('df','-h','/','/var/log','/var/backups'),('systemctl','is-active','vnstat','chrony','cron','logrotate.timer'),('journalctl','--disk-usage')):
        try: run(*cmd,check=False,timeout=10)
        except (OSError,subprocess.TimeoutExpired): pass
    for n in (*LEGACY,'kizaru_xray_log'):
        v=read(CRON/n)
        if v is not None: print(n+': '+ ' | '.join(jobs(v)))
    print('Mode backup: '+(read(CONF/'backup-mode') or 'local').strip())
    print(swap_plan()[1])

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action',choices=['status','plan','apply','fresh','swap-plan','swap-ensure','rotate-logs','backup-run','backup-mode','schedule','run-job','reboot-run'])
    parser.add_argument('args',nargs='*'); a=parser.parse_args()
    if os.geteuid()!=0: raise ValueError('Jalankan sebagai root.')
    if a.action=='status': status(); return
    if a.action=='swap-plan': print(swap_plan()[1]); return
    if a.action=='plan': maintenance(dry=True); return
    if a.action=='backup-run': backup_run(); return
    if a.action=='run-job':
        if a.args not in (['xp'],['expsc']): raise ValueError('Job tidak valid')
        # Separate locks: do not skip expiry just because a long backup is running.
        with lock('resource-'+a.args[0]):
            low_priority('/usr/local/sbin/'+a.args[0],*(['-r','now'] if a.args[0]=='expsc' else []),timeout=900)
        return
    if a.action=='rotate-logs':
        with lock('resource-rotate'):
            if read(ROTATE) is None: raise ValueError('Rotasi Xray standalone tidak terpasang; gunakan logrotate distro jika dikelola admin.')
            Path(STATE).parent.mkdir(mode=0o755,exist_ok=True)
            low_priority('logrotate','-s',STATE,str(ROTATE),timeout=600)
        return
    if a.action=='reboot-run':
        import datetime
        with lock('resource-backup'):
            append_status('/root/log-reboot.txt',datetime.datetime.now().isoformat(timespec='seconds')+' Permintaan reboot terjadwal')
            run('/sbin/shutdown','-r','now')
        return
    with lock('resource-config'):
        if a.action in ('fresh','apply'):
            CONF.mkdir(mode=0o700,exist_ok=True)
            if CONF.is_symlink() or CONF.stat().st_uid!=0 or CONF.stat().st_mode&0o077: raise ValueError('Direktori resource tidak aman')
            maintenance(fresh=a.action=='fresh')
        elif a.action=='swap-ensure': swap_ensure()
        elif a.action=='schedule':
            if len(a.args)!=2: raise ValueError('schedule backup|reboot 0..6')
            schedule(a.args[0],int(a.args[1]))
        elif a.action=='backup-mode':
            if a.args not in (['local'],['telegram']): raise ValueError('backup-mode local|telegram')
            CONF.mkdir(mode=0o700,exist_ok=True)
            if CONF.is_symlink() or CONF.stat().st_uid!=0 or CONF.stat().st_mode&0o077: raise ValueError('Direktori resource tidak aman')
            if a.args==['telegram']:
                p=Path('/etc/bot/backupbot.conf'); text=read(p) or ''
                if p.stat().st_mode&0o077 or not re.search(r'(?m)^BOT_TOKEN=[0-9]+:[A-Za-z0-9_-]+$',text) or not re.search(r'(?m)^CHAT_ID=-?[0-9]+$',text): raise ValueError('Isi BOT_TOKEN dan CHAT_ID lokal (root 600) terlebih dahulu.')
            apply_files({CONF/'backup-mode':a.args[0]+'\n'})
            os.chmod(CONF/'backup-mode',0o600)

if __name__=='__main__':
    def interrupted(sig,frame): raise InterruptedError('Operasi dihentikan')
    signal.signal(signal.SIGTERM,interrupted)
    try: main()
    except (OSError,ValueError,subprocess.SubprocessError,KeyboardInterrupt) as e:
        print('KIZARU resource: '+str(e),file=sys.stderr); sys.exit(1)
