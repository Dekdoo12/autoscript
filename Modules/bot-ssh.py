#!/usr/bin/python3
"""Non-interactive SSH bot adapter; uses existing Linux accounts, SSH DB and stage-2 safety filter."""
import datetime as dt
import fcntl
import hashlib
import importlib.util
import os
from pathlib import Path
import pwd
import re
import secrets
import shlex
import subprocess
import sys

HERE=Path(__file__).resolve().parent
ROOT=HERE.parent if (HERE.parent/'Fls/ssh-sessions.py').is_file() else Path('/opt/kizaru-modules')
def load(name,path):
    spec=importlib.util.spec_from_file_location(name,path);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m
x=load('xray_backend',ROOT/'Fls/xray-backend.py')
ssh=load('ssh_sessions',ROOT/'Fls/ssh-sessions.py')
info=load('kizaru_info',ROOT/'Modules/info.py')
DB=Path('/etc/ssh/.ssh.db'); LIMIT=Path('/etc/kyt/limit/ssh/ip'); WEB=Path('/var/www/html')

def cmd(*args,input=None):
    return subprocess.run(args,input=input,text=True,capture_output=True,timeout=30,check=True).stdout

def user_name(u):
    if not re.fullmatch(r'[a-zA-Z_][a-zA-Z0-9_.-]{0,31}',u): raise ValueError('Username SSH tidak valid')
    return u

def number(n,low,high):
    if not re.fullmatch(r'[0-9]{1,6}',n) or not low<=int(n)<=high: raise ValueError('Angka tidak valid')
    return int(n)

def records(u):return [line.split() for line in x.read(DB).splitlines() if line.split()[:2]==['#ssh#',u]]
def replace(u,row=None):
    lines=[line for line in x.read(DB).splitlines() if line.split()[:2]!=['#ssh#',u]]
    if row: lines.append(' '.join(row))
    x.atomic(DB,'\n'.join(lines)+'\n')

def managed(u):
    if u not in ssh.account_map():raise ValueError('Akun SSH pelanggan tidak ditemukan (admin dilindungi)')
    return ssh.account_map()[u]

def fingerprint(u):
    s=cmd('/usr/bin/getent','shadow',u).split(':')
    return hashlib.sha256((s[1]+':'+s[7]).encode()).hexdigest()

def details(u,password,expiry):
    domain=x.read(Path('/etc/xray/domain')).strip()
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9.-]{0,252}',domain):raise ValueError('Domain tidak valid')
    return f'KIZARU STORE VPN\nUsername: {u}\nPassword: {password}\nHost: {domain}\nSSH WS: {domain}:80@{u}:{password}\nSSH SSL: {domain}:443@{u}:{password}\nOpenSSH: 22 | Dropbear: 109, 143\nExpiry: {expiry}\n'

def delete(u,trial=False):
    uid=managed(u)
    if trial:
        # Only the verified generated trial identity; no daemon restart.
        subprocess.run(['/usr/bin/pkill','-TERM','-u',str(uid)],capture_output=True,timeout=10)
        cmd('/usr/sbin/userdel','-f',u)
    else:cmd('/usr/sbin/userdel',u)
    replace(u)
    for p in (LIMIT/u,Path('/etc/ssh')/u,Path('/etc/limit/ssh')/u,WEB/f'ssh-{u}.txt'):p.unlink(missing_ok=True)

def create(u,password,ip,days,minutes=None):
    user_name(u)
    try:pwd.getpwnam(u)
    except KeyError:pass
    else:raise ValueError('Username sudah ada')
    if not re.fullmatch(r'[^\s:\x00-\x1f\x7f]{1,128}',password):raise ValueError('Password tidak valid (tanpa spasi/titik dua)')
    if records(u) or (LIMIT/u).exists() or (WEB/f'ssh-{u}.txt').exists():raise ValueError('Data akun lama masih ada; periksa manual')
    expiry=dt.date.today()+dt.timedelta(days=days); output=details(u,password,expiry.isoformat());created=False
    try:
        cmd('/usr/sbin/useradd','-e',expiry.isoformat(),'-s','/bin/false','-M',u);created=True
        cmd('/usr/sbin/chpasswd',input=u+':'+password+'\n')
        replace(u,['#ssh#',u,password,'0',str(ip),expiry.strftime('%d %b, %Y')])
        if ip:x.atomic(LIMIT/u,str(ip)+'\n')
        x.atomic(WEB/f'ssh-{u}.txt',output,mode=0o644)
        if minutes:
            uid=managed(u);mark=fingerprint(u)
            cmd('/usr/bin/at','now','+',str(minutes),'minutes',input=shlex.join(['/usr/local/sbin/kizaru-bot-ssh','expire',u,str(uid),mark])+'\n')
            output+=f'Trial: {minutes} menit\n'
    except BaseException:
        if created:
            try:cmd('/usr/sbin/userdel',u);replace(u);(LIMIT/u).unlink(missing_ok=True);(WEB/f'ssh-{u}.txt').unlink(missing_ok=True)
            except Exception:print('Rollback akun SSH belum lengkap; periksa manual.',file=sys.stderr)
        raise
    return output

def main():
    if os.geteuid()!=0:raise ValueError('Akses root diperlukan')
    op=sys.argv[1] if len(sys.argv)>1 else ''
    if op=='expire':
        if len(sys.argv)!=5:raise ValueError('Argumen trial salah')
        u=user_name(sys.argv[2]);uid=number(sys.argv[3],1000,65533);mark=sys.argv[4]
        args=[]
    else:
        raw=sys.stdin.read(4097)
        if len(raw)>4096:raise ValueError('Input terlalu panjang')
        args=raw.splitlines();arity={'bot-add-ssh':4,'bot-trial-ssh':1,'bot-del-ssh':1,'bot-lock':1,'bot-unlock':1,'bot-renew-ssh':2,'bot-ganti-ip-ssh':2,'bot-user-ssh':1,'bot-member-ssh':0}
        if op not in arity or len(args)!=arity[op]:raise ValueError('Argumen bot tidak valid')
    if op in ('bot-add-ssh','bot-trial-ssh') and not info.authorized(info.Cache().license()):raise ValueError('Izin script expired')
    lock=Path('/run/lock/kizaru-bot-ssh.lock');lock.parent.mkdir(parents=True,exist_ok=True)
    with lock.open('a') as f:
        fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB)
        if op=='expire':
            if not (u.startswith('Trial-') or re.fullmatch(r'TrialSSH[0-9]{3}',u)) or managed(u)!=uid or fingerprint(u)!=mark:return
            delete(u,True);return
        if op=='bot-trial-ssh':print(create('Trial-'+secrets.token_hex(5),secrets.token_urlsafe(12),10,1,number(args[0],1,1440)));return
        if op=='bot-member-ssh':
            for name in sorted(ssh.account_map()):
                rows=records(name)
                if len(rows)==1:print(name+' '+ ' '.join(rows[0][5:]))
            return
        u=user_name(args[0])
        if op=='bot-add-ssh':print(create(u,args[1],number(args[2],0,100000),number(args[3],1,3650)));return
        managed(u);rows=records(u)
        if op=='bot-del-ssh':delete(u)
        elif op in ('bot-lock','bot-unlock'):cmd('/usr/bin/passwd','-l' if op=='bot-lock' else '-u',u)
        elif op=='bot-renew-ssh':
            if len(rows)!=1 or len(rows[0])<6:raise ValueError('DB akun tidak unik')
            expiry=dt.date.today()+dt.timedelta(days=number(args[1],1,3650)) # legacy SSH renew from today
            cmd('/usr/sbin/usermod','-e',expiry.isoformat(),u); replace(u,rows[0][:5]+[expiry.strftime('%d %b, %Y')]);print('Expires: '+expiry.isoformat())
        elif op=='bot-ganti-ip-ssh':
            if len(rows)!=1 or len(rows[0])<6:raise ValueError('DB akun tidak unik')
            n=number(args[1],0,100000)
            if n:x.atomic(LIMIT/u,str(n)+'\n')
            else:(LIMIT/u).unlink(missing_ok=True)
            row=rows[0];row[4]=str(n);replace(u,row)
        elif op=='bot-user-ssh':
            if len(rows)!=1 or len(rows[0])<6:raise ValueError('DB akun tidak unik')
            print(details(u,rows[0][2],' '.join(rows[0][5:])));return
        print('OK '+u)
if __name__=='__main__':
    try:main()
    except (OSError,ValueError,RuntimeError,subprocess.SubprocessError,KeyError) as e:
        print('KIZARU SSH: operasi gagal; periksa status akun.',file=sys.stderr);sys.exit(1)
