#!/usr/bin/python3
"""Explicit migration of stock plaintext bot helpers/modules; preserve admin DB, token, session, unit and venv."""
import hashlib
import os
from pathlib import Path,PurePosixPath
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile
import fcntl

ROOT=Path('/opt/kizaru-modules')

def checked_archive(path,kind):
    result={};seen=set();size=0
    with zipfile.ZipFile(path) as z:
        for entry in z.infolist():
            p=PurePosixPath(entry.filename)
            if p.is_absolute() or '..' in p.parts or p.as_posix() in seen or not p.parts or p.parts[0]!=kind:raise ValueError('Arsip bot tidak aman')
            seen.add(p.as_posix());mode=entry.external_attr>>16
            if stat.S_ISLNK(mode):raise ValueError('Symlink arsip ditolak')
            if entry.is_dir():continue
            size+=entry.file_size
            if size>16*1024**2:raise ValueError('Arsip terlalu besar')
            if kind=='bot' and len(p.parts)==2 and re.fullmatch(r'bot-[a-z0-9-]+',p.name):dest=Path('usr/bin')/p.name
            elif kind=='kyt' and ((len(p.parts)==2 and p.name in ('__init__.py','__main__.py','bridge.py')) or (len(p.parts)==3 and p.parts[1]=='modules' and p.suffix=='.py')):dest=Path('usr/bin')/p
            else:continue # retain encrypted dist, pyc and other assets on existing VPS, never overwrite DB/token.
            raw=z.read(entry)
            if dest.suffix=='.py':compile(raw,str(dest),'exec')
            elif not raw.startswith(b'#!'):raise ValueError('Helper bot bukan script')
            result[dest]=raw
    return result

def files(root=ROOT):
    manifest={}
    for line in (root/'Security/SHA256SUMS').read_text().splitlines():
        h,n=line.split('  ',1)
        if n in manifest:raise ValueError('Manifest duplikat')
        manifest[n]=h
    result={}
    for name,kind in [('Bot/bot.zip','bot'),('Bot/kyt.zip','kyt')]:
        p=root/name
        if hashlib.sha256(p.read_bytes()).hexdigest()!=manifest.get(name):raise ValueError('Checksum bot gagal')
        result.update(checked_archive(p,kind))
    if Path('usr/bin/kyt/bridge.py') not in result or Path('usr/bin/bot-add-vme') not in result:raise ValueError('Paket integrasi tidak lengkap')
    return result

def atomic(path,data,mode):
    path.parent.mkdir(parents=True,exist_ok=True)
    if path.is_symlink():raise ValueError('Symlink tujuan ditolak')
    fd,tmp=tempfile.mkstemp(prefix='.kizaru-bot-',dir=path.parent)
    try:
        with os.fdopen(fd,'wb') as f:os.fchmod(f.fileno(),mode);f.write(data);f.flush();os.fsync(f.fileno())
        os.replace(tmp,path)
    finally:
        if os.path.exists(tmp):os.unlink(tmp)

def migrate(payload,root=Path('/'),service=None,backup_base=Path('/var/backups/kizaru-bot')):
    # Validate all paths before stopping anything.
    old={}
    for rel,data in payload.items():
        p=root/rel
        if p.is_symlink() or any(parent.is_symlink() for parent in p.parents if parent!=root and root in parent.parents):raise ValueError('Symlink tujuan bot ditolak')
        if p.exists() and not p.is_file():raise ValueError('Tujuan bot bukan file biasa')
        if p.exists():old[p]=(p.read_bytes(),stat.S_IMODE(p.stat().st_mode))
        else:old[p]=None
    changed={root/rel:data for rel,data in payload.items() if old[root/rel] is None or old[root/rel][0]!=data}
    if not changed:return 'Bot sudah menggunakan paket yang sama.'
    backup_base.mkdir(parents=True,mode=0o700,exist_ok=True)
    if backup_base.is_symlink() or backup_base.stat().st_mode&0o077:raise ValueError('Backup bot tidak privat')
    backup=Path(tempfile.mkdtemp(prefix='bot-',dir=backup_base));(backup/'absent').write_text('\n'.join(str(p.relative_to(root)) for p in changed if old[p] is None))
    for p in changed:
        if old[p] is not None:
            dest=backup/'files'/p.relative_to(root);dest.parent.mkdir(parents=True,exist_ok=True);dest.write_bytes(old[p][0]);dest.chmod(old[p][1])
    active=service('active') if service else False
    touched=[]
    try:
        if active:service('stop')
        for p,data in changed.items():
            touched.append(p);atomic(p,data,old[p][1] if old[p] else (0o644 if p.suffix=='.py' else 0o755))
        if active:service('start');
        if active and not service('active'):raise RuntimeError('Bot gagal aktif')
    except BaseException:
        try:
            if active:service('stop')
            for p in touched:
                if old[p] is None:p.unlink(missing_ok=True)
                else:atomic(p,*old[p])
            if active:service('start')
        except Exception:raise RuntimeError('Rollback bot belum lengkap: '+str(backup))
        raise
    return 'Bot disinkronkan. Backup: '+str(backup)

def systemd(op):
    if op=='active':return subprocess.run(['systemctl','is-active','--quiet','kyt'],timeout=10).returncode==0
    subprocess.run(['systemctl',op,'kyt'],check=True,timeout=60)

def main():
    if os.geteuid()!=0:raise ValueError('Akses root diperlukan')
    if sys.argv[1:]==['status']:
        payload=files();changed=sum(not (Path('/')/p).is_file() or (Path('/')/p).read_bytes()!=v for p,v in payload.items());print(f'Bot plaintext: {changed} file perlu sinkronisasi; API/reseller tertutup belum terverifikasi.');return
    if sys.argv[1:]!=['apply']:raise ValueError('Gunakan status | apply')
    if not Path('/usr/bin/kyt/var.txt').is_file():raise ValueError('Bot belum terpasang; gunakan service-manager enable telegram')
    print('Sinkronisasi hanya bot Kyt plaintext. Service bot aktif dihentikan sementara; token, admin DB dan session tidak diubah.')
    Path('/run/lock').mkdir(parents=True,exist_ok=True)
    with Path('/run/lock/kizaru-modules.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        print(migrate(files(),service=systemd))
if __name__=='__main__':
    try:main()
    except (OSError,ValueError,RuntimeError,subprocess.SubprocessError,zipfile.BadZipFile) as e:
        print('KIZARU Bot: '+str(e),file=sys.stderr);sys.exit(1)
