#!/usr/bin/env python3
"""Stage 5: explicit, conservative network changes. Never rewrite account config."""
import argparse
import contextlib
import importlib.util
import fcntl
import os
from pathlib import Path
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile

PROXIES = ('/etc/nginx/nginx.conf', '/etc/nginx/conf.d/xray.conf', '/etc/haproxy/haproxy.cfg')
SYSCTL = '/etc/sysctl.conf'
PROFILE = '/etc/sysctl.d/90-kizaru-network.conf'
# Exact values from old installer. No route, forwarding, IPv6, ARP, VM or PID changes on migration.
LEGACY = {
    'net.core.netdev_budget': {'50000'}, 'net.core.netdev_budget_usecs': {'5000'},
    'net.core.rmem_max': {'67108864'}, 'net.core.wmem_max': {'67108864'},
    'net.core.rmem_default': {'67108864'}, 'net.core.wmem_default': {'67108864'},
    'net.core.optmem_max': {'65536'}, 'net.core.somaxconn': {'10000'},
    'net.ipv4.tcp_rmem': {'4096 87380 67108864'}, 'net.ipv4.tcp_wmem': {'4096 65536 67108864'},
    'net.ipv4.tcp_max_tw_buckets': {'2000000'}, 'net.ipv4.tcp_max_syn_backlog': {'30000','262144'},
    'net.ipv4.tcp_fin_timeout': {'15'}, 'net.ipv4.tcp_synack_retries': {'2'},
    'net.ipv4.tcp_notsent_lowat': {'16384'}, 'net.ipv4.tcp_autocorking': {'0'},
    'net.ipv4.tcp_slow_start_after_idle': {'0'}, 'net.ipv4.tcp_no_metrics_save': {'1'},
    'net.ipv4.tcp_frto': {'0'}, 'net.ipv4.tcp_tw_reuse': {'1'},
    'net.ipv4.udp_rmem_min': {'8192'}, 'net.ipv4.udp_wmem_min': {'8192'},
    'net.ipv4.ip_local_port_range': {'1024 65535'},
    'net.netfilter.nf_conntrack_max': {'262144'}, 'net.nf_conntrack_max': {'262144'},
    'net.netfilter.nf_conntrack_tcp_timeout_time_wait': {'30'},
    'fs.file-max': {'51200','65535'},
}
ASSIGN = re.compile(r'^\s*([\w.]+)\s*=\s*([^#;\n]+?)\s*(?:[#;].*)?$')

def assignments(text):
    for line in text.splitlines():
        m = ASSIGN.fullmatch(line)
        if m:
            yield m[1], ' '.join(m[2].split())

def legacy_cleanup(text):
    values = {}
    for k,v in assignments(text):
        values.setdefault(k,set()).add(v)
    eligible = {k for k,vs in values.items() if k in LEGACY and vs <= LEGACY[k]}
    # Leave conflicting custom definitions untouched, including all duplicates.
    out=[]
    for line in text.splitlines(keepends=True):
        m=ASSIGN.fullmatch(line.rstrip('\n'))
        if m and m[1] in eligible:
            out.append('# KIZARU stage5 retired: '+line)
        elif m and m[1]=='net.ipv4.tcp_syncookies' and values[m[1]] <= {'0','1'} and m[2].strip()=='0':
            out.append(line.replace(m[2], '1', 1))
        else:
            out.append(line)
    return ''.join(out), sorted(eligible)


def proxy_transform(text, kind):
    if kind == 'nginx.conf':
        replacements={'autoindex on;':'autoindex off;', 'client_header_buffer_size 8m;':'client_header_buffer_size 2k;',
          'large_client_header_buffers 8 8m;':'large_client_header_buffers 4 8k;',
          'fastcgi_buffer_size 8m;':'fastcgi_buffer_size 16k;',
          'fastcgi_buffers 8 8m;':'fastcgi_buffers 8 16k;',
          'fastcgi_read_timeout 600;':'fastcgi_read_timeout 60s;'}
        for a,b in replacements.items():
            text=re.sub(r'(?m)^([ \t]*)'+re.escape(a)+r'([ \t]*)$',r'\g<1>'+b+r'\g<2>',text)
    elif kind == 'xray.conf':
        # Also edit commented optional OpenVPN blocks so re-enable uses new settings.
        def change(m):
            prefix=m[1]
            return '\n'.join(prefix+x for x in ('client_header_timeout 30s;', 'proxy_connect_timeout 10s;', 'proxy_read_timeout 3600s;', 'proxy_send_timeout 3600s;', 'grpc_connect_timeout 10s;', 'grpc_read_timeout 3600s;', 'grpc_send_timeout 3600s;'))
        if re.search(r'(?m)^\s*(?:# module-ovpn-off\s+)?(?:proxy|grpc)_(?:connect|read|send)_timeout\s',text) and '86400000m' in text:
            raise ValueError('xray.conf has custom tunnel timeouts; edit manually')
        text=re.sub(r'(?m)^([ \t]*(?:# module-ovpn-off )?[ \t]*)client_header_timeout 86400000m;[ \t]*$',change,text)
        text=re.sub(r'(?m)^([ \t]*(?:# module-ovpn-off )?[ \t]*)keepalive_timeout 86400000m;[ \t]*$',r'\g<1>keepalive_timeout 65s;',text)
        text=re.sub(r'(?m)^([ \t]*(?:# module-ovpn-off )?[ \t]*)large_client_header_buffers 3 1k;[ \t]*$',r'\g<1>large_client_header_buffers 4 8k;',text)
    elif kind == 'haproxy.cfg':
        text=re.sub(r'(?m)^([ \t]*)tune\.h2\.initial-window-size\s+2147483647[ \t]*$',r'\g<1># Use HAProxy default HTTP/2 flow control',text)
        text=re.sub(r'(?m)^([ \t]*)stats timeout 1d[ \t]*$',r'\g<1>stats timeout 30s',text)
        text=re.sub(r'(?m)^([ \t]*)timeout connect 60s(?:[ \t]+#.*)?[ \t]*$',r'\g<1>timeout connect 10s',text)
        text=re.sub(r'(?m)^([ \t]*)timeout (client|server)[ \t]+300s[ \t]*$',r'\g<1>timeout \2 3600s',text)
        text=re.sub(r'(?m)^([ \t]*server (?:dropbear_server|ws_server|grpc_server) 127\.0\.0\.1:(?:2223|1010|1013) check)[ \t]*$',r'\g<1> inter 5s',text)
    else:
        raise ValueError('unknown proxy')
    return text


def run(*args, check=True):
    return subprocess.run(args, check=check, text=True, timeout=60, stdout=subprocess.PIPE, stderr=subprocess.PIPE)

def read_file(path, optional=False):
    p=Path(path)
    if p.is_symlink(): raise ValueError(f'Symlink ditolak: {p}')
    if optional and not p.exists(): return None
    s=p.stat()
    if not stat.S_ISREG(s.st_mode) or s.st_uid!=0: raise ValueError(f'File tidak aman: {p}')
    return p.read_text()

def atomic(path, text):
    p=Path(path)
    if text is None:
        p.unlink(missing_ok=True); return
    s=p.stat() if p.exists() else None
    fd,tmp=tempfile.mkstemp(prefix='.kizaru-network-',dir=p.parent)
    try:
        with os.fdopen(fd,'w') as f:
            f.write(text); f.flush(); os.fsync(f.fileno())
            os.fchmod(f.fileno(), (0o600 if p.suffix=='.pem' else (stat.S_IMODE(s.st_mode) if s else 0o644)))
            if s: os.fchown(f.fileno(),s.st_uid,s.st_gid)
        os.replace(tmp,p)
    finally:
        if os.path.exists(tmp): os.unlink(tmp)

def transaction(changes, validate, apply, recover, label):
    if not changes:
        print('Tidak ada perubahan konfigurasi.'); return
    for p,(old,new) in changes.items():
        if read_file(p,optional=True)!=old: raise ValueError(f'File berubah: {p}')
    # Existing verified stage-1 backup manager; no account DB restore.
    backup = ('kizaru-backup',) if shutil.which('kizaru-backup') else ('bash',str(Path(__file__).resolve().parents[1]/'Security/backup-manager'))
    result=run(*backup,'create',label,*[p.lstrip('/') for p in changes])
    print('Backup:',result.stdout.strip(),flush=True)
    written=[]; applied=False
    try:
        for p,(old,new) in changes.items():
            atomic(p,new); written.append(p)
        validate()
        applied=True
        apply()
    except BaseException:
        errors=[]
        for p in reversed(written):
            try: atomic(p,changes[p][0])
            except Exception as e: errors.append(str(e))
        if applied:
            try: recover()
            except Exception as e: errors.append(str(e))
        if errors: print('ROLLBACK tidak lengkap: '+ '; '.join(errors),file=sys.stderr)
        else: print('Konfigurasi lama dipulihkan.',file=sys.stderr)
        raise


def proxy_plan():
    changes={}
    for path in PROXIES:
        old=read_file(path)
        new=proxy_transform(old,Path(path).name)
        if old!=new: changes[path]=(old,new)
    return changes

def repair_plan(domain):
    root=Path('/opt/kizaru-modules')
    subprocess.run(['sha256sum','--strict','--quiet','-c','Security/SHA256SUMS'],cwd=root,check=True,timeout=60)
    if not re.fullmatch(r'(?=.{1,253}$)[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?',domain) or '..' in domain:
        raise ValueError('Domain tidak valid')
    if read_file('/etc/xray/domain').strip()!=domain:
        raise ValueError('Gunakan Change Domain untuk perubahan domain; repair tidak mengubah domain akun.')
    spec=importlib.util.spec_from_file_location('kizaru_module_config',root/'Modules/config.py')
    mod=importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
    xray=read_file('/etc/xray/config.json')
    ss=any(o.get('protocol')=='shadowsocks' for o,_ in mod.inbounds(xray)[2])
    ovpn=run('service-manager','active','openvpn',check=False).returncode==0
    candidates={}
    for path in PROXIES:
        new=(root/'Cfg'/Path(path).name).read_text()
        if path!=PROXIES[0]: new=new.replace('xxx',domain)
        if path==PROXIES[1]: new=mod.nginx_optional(mod.nginx_optional(new,'shadowsocks',ss),'openvpn',ovpn)
        old=read_file(path,optional=True)
        if old!=new: candidates[path]=(old,new)
    pem='/etc/haproxy/hap.pem'
    cert=read_file('/etc/xray/xray.crt'); key=read_file('/etc/xray/xray.key')
    if not cert.strip() or not key.strip(): raise ValueError('Sertifikat atau kunci kosong')
    old=read_file(pem,optional=True); new=cert.rstrip()+'\n'+key.rstrip()+'\n'
    if old!=new: candidates[pem]=(old,new)
    return candidates


def validate_proxies():
    run('nginx','-t'); run('haproxy','-c','-f',PROXIES[-1])

def active_units():
    return [u for u in ('nginx','haproxy') if run('systemctl','is-active','--quiet',u,check=False).returncode==0]

def affected_units(changes):
    return [u for u in active_units() if (u=='nginx' and any(p in changes for p in PROXIES[:2])) or (u=='haproxy' and any(p in changes for p in (PROXIES[-1],'/etc/haproxy/hap.pem')))]


def apply_proxies(units, recovery=False):
    for unit in units:
        action='reload'
        if recovery and run('systemctl','is-active','--quiet',unit,check=False).returncode!=0:
            action='start'
        run('systemctl',action,unit)
        run('systemctl','is-active','--quiet',unit)


def get_sys(key):
    r=run('sysctl','-n',key,check=False)
    return r.stdout.strip() if r.returncode==0 else None

def kernel_profile():
    values={}
    if get_sys('net.ipv4.tcp_syncookies') is not None and os.access('/proc/sys/net/ipv4/tcp_syncookies',os.W_OK): values['net.ipv4.tcp_syncookies']='1'
    available=(get_sys('net.ipv4.tcp_available_congestion_control') or '').split()
    if 'bbr' in available and get_sys('net.core.default_qdisc') is not None and all(os.access('/proc/sys/'+k,os.W_OK) for k in ('net/core/default_qdisc','net/ipv4/tcp_congestion_control')):
        values.update({'net.core.default_qdisc':'fq','net.ipv4.tcp_congestion_control':'bbr'})
    else: print('BBR belum tersedia; algoritma kernel dipertahankan.',file=sys.stderr)
    return values

def sysctl_plan(migrate):
    values=kernel_profile()
    old=read_file(SYSCTL,optional=True)
    new,removed=legacy_cleanup(old or '') if migrate else (old or '',[])
    # Avoid writing keys explicitly overridden by admin in sysctl.conf or other drop-ins.
    others=dict(assignments(new))
    for folder in ('/etc/sysctl.d','/run/sysctl.d','/usr/local/lib/sysctl.d'):
        for p in sorted(Path(folder).glob('*.conf')):
            if str(p)==PROFILE or p.resolve()==Path(SYSCTL).resolve(): continue
            try:
                for k,v in assignments(p.read_text()): others[k]=v
            except OSError: raise ValueError(f'Cannot inspect {p}')
    for k,v in list(values.items()):
        # Distro defaults for qdisc/CC may be present; don't override differing policy.
        if k in others and others[k]!=v:
            print(f'Pertahankan override {k}={others[k]}',file=sys.stderr); values.pop(k)
    if ('net.core.default_qdisc' in values)!=('net.ipv4.tcp_congestion_control' in values):
        values.pop('net.core.default_qdisc',None); values.pop('net.ipv4.tcp_congestion_control',None)
    previous=read_file(PROFILE,optional=True)
    if previous is not None and not previous.startswith('# KIZARU STORE VPN - network stage5\n'):
        raise ValueError('Profile custom: '+PROFILE)
    profile='# KIZARU STORE VPN - network stage5\n'+''.join(f'{k} = {v}\n' for k,v in values.items())
    changes={}
    if old is not None and old!=new: changes[SYSCTL]=(old,new)
    if previous!=profile: changes[PROFILE]=(previous,profile)
    return changes,values,removed

def apply_kernel(migrate):
    # Module loading is separate from persistent settings and optional on restricted VPS.
    if shutil.which('modprobe'): run('modprobe','tcp_bbr',check=False); run('modprobe','sch_fq',check=False)
    changes,values,removed=sysctl_plan(migrate)
    previous={k:get_sys(k) for k in values}
    def apply():
        for k,v in values.items():
            run('sysctl','-w',f'{k}={v}')
            if get_sys(k)!=v: raise ValueError('sysctl verification failed: '+k)
    def recover():
        for k,v in reversed(list(previous.items())):
            if v is not None: run('sysctl','-w',f'{k}={v}')
    if not changes and any(previous[k]!=v for k,v in values.items()):
        current=read_file(PROFILE,optional=True)
        changes[PROFILE]=(current,current)
    if changes: transaction(changes,lambda:None,apply,recover,'network-kernel')
    else: print('Profil kernel sudah sesuai.')
    if removed: print('Tuning lama dinonaktifkan pada file; reboot maintenance diperlukan untuk default kernel: '+', '.join(removed))


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action',choices=['status','plan','apply-proxy','apply-kernel','fresh-kernel','repair-proxy'])
    parser.add_argument('--domain')
    args=parser.parse_args()
    if os.geteuid()!=0: raise ValueError('Jalankan sebagai root')
    with contextlib.ExitStack() as stack:
        for path in ('/run/lock/kizaru-modules.lock','/run/lock/kizaru-network.lock'):
            f=stack.enter_context(open(path,'a')); fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB)
        if args.action=='status':
            for key in ('net.ipv4.tcp_congestion_control','net.core.default_qdisc','net.ipv4.tcp_syncookies','net.core.rmem_default','net.core.wmem_default','net.core.netdev_budget','net.ipv4.tcp_rmem','net.ipv4.tcp_wmem','net.ipv4.ip_forward','net.ipv6.conf.all.disable_ipv6'):
                print(f'{key} = {get_sys(key)}')
        elif args.action=='plan':
            for p in proxy_plan(): print('Proxy kandidat:',p)
            changes,values,removed=sysctl_plan(True)
            print('Kernel kandidat:',', '.join(changes)); print('Tuning lama:',', '.join(removed)); print('Live profile:',values)
            print('Firewall, routing, IPv6 dan akun VPS lama tidak diubah otomatis.')
        elif args.action=='repair-proxy':
            if not args.domain: raise ValueError('--domain wajib untuk repair')
            changes=repair_plan(args.domain)
            units=affected_units(changes)
            # Explicit repair may replace already-invalid files; leave inactive units inactive.
            transaction(changes,validate_proxies,lambda:apply_proxies(units),lambda:apply_proxies(units,True),'network-proxy')
            print('Repair selesai. Service yang sebelumnya OFF tetap OFF.')
        elif args.action=='apply-proxy':
            changes=proxy_plan()
            if changes: validate_proxies()
            units=affected_units(changes)
            transaction(changes,validate_proxies,lambda:apply_proxies(units),lambda:apply_proxies(units,True),'network-proxy')
        else: apply_kernel(args.action=='apply-kernel')

if __name__=='__main__':
    def interrupted(signum, frame):
        raise KeyboardInterrupt('Operasi dibatalkan oleh sinyal')
    signal.signal(signal.SIGTERM,interrupted)
    try: main()
    except (OSError,ValueError,subprocess.SubprocessError,KeyboardInterrupt) as e:
        print('Network: '+str(e),file=sys.stderr)
        if getattr(e,'stderr',None): print(e.stderr,file=sys.stderr)
        sys.exit(1)
