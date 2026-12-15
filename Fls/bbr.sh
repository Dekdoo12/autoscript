#!/bin/bash
# Edition : Stable Edition V3.0
# Auther  : NEWBIE STORE
# (C) Copyright 2023
# =========================================

# AUTOSCRIPT ADAPTIVE BBR V1
adaptive_profile() {
python3 - "$1" <<'PYADAPTIVE'
import os, sys, re, stat, shutil, tempfile, subprocess, fcntl, json
from pathlib import Path

# AUTOSCRIPT ADAPTIVE BBR V1. Change to legacy in GitHub for profile rollback.
POLICY = 'adaptive'
KEYS = ('net.core.rmem_max','net.core.wmem_max','net.core.rmem_default','net.core.wmem_default','net.ipv4.tcp_rmem','net.ipv4.tcp_wmem','net.core.somaxconn','net.ipv4.tcp_max_syn_backlog','net.ipv4.tcp_syncookies')
def values(maximum, default, backlog, syn, cookies):
    return dict(zip(KEYS, map(str, (maximum,maximum,default,default,f'4096 87380 {maximum}',f'4096 65536 {maximum}',backlog,syn,cookies))))
LEGACY = values(67108864,67108864,10000,262144,0)
PROFILES = {'low':values(16777216,262144,4096,8192,1),'balanced':values(33554432,524288,8192,16384,1),'performance':values(67108864,1048576,10000,32768,1),'legacy':LEGACY}
KNOWN = {k:{p[k] for p in PROFILES.values()} for k in KEYS}
KNOWN['net.ipv4.tcp_max_syn_backlog'].add('30000')
HEADER = '# Managed by autoscript adaptive BBR v1\n'

def norm(s): return ' '.join(s.split())
def read_mem():
    mem = int(re.search(r'^MemTotal:\s+(\d+)\s+kB',Path('/proc/meminfo').read_text(),re.M)[1])*1024
    # Containers may report host RAM. Honor any visible cgroup limits, including ancestors.
    for line in Path('/proc/self/cgroup').read_text().splitlines():
        _, controllers, rel = line.split(':',2)
        if not controllers: root, name = Path('/sys/fs/cgroup'), 'memory.max'
        elif 'memory' in controllers.split(','): root, name = Path('/sys/fs/cgroup/memory'), 'memory.limit_in_bytes'
        else: continue
        p = root / rel.lstrip('/')
        if not p.is_dir(): p = root
        while p == root or root in p.parents:
            try:
                v = (p/name).read_text().strip()
                if v.isdigit() and int(v)>0: mem = min(mem,int(v))
            except OSError: pass
            if p == root: break
            p = p.parent
    return mem

def select(mem):
    if POLICY == 'legacy': return 'legacy'
    if POLICY != 'adaptive' or mem <= 0: raise ValueError('invalid profile policy/RAM')
    return 'low' if mem <= 1024**3 else 'balanced' if mem <= 2*1024**3 else 'performance'

def assignments(data):
    for i,line in enumerate(data.splitlines(keepends=True)):
        s = line.split('#',1)[0].split(';',1)[0].strip()
        if not s or '=' not in s: continue
        key,val = s.split('=',1)
        key = key.strip().lstrip('-').replace('/','.')
        if key in KEYS: yield i,key,norm(val)

def atomic(path, data, template=None):
    fd,tmp=tempfile.mkstemp(prefix='.'+path.name+'.',dir=path.parent)
    try:
        with os.fdopen(fd,'wb') as f:
            f.write(data); f.flush(); os.fsync(f.fileno())
        if template is not None:
            st=template.stat(); os.chown(tmp,st.st_uid,st.st_gid); shutil.copystat(template,tmp)
        else: os.chmod(tmp,0o644)
        os.replace(tmp,path)
    finally:
        if os.path.exists(tmp): os.unlink(tmp)

def get(k):
    return norm(subprocess.check_output(['sysctl','-n',k],text=True,stderr=subprocess.DEVNULL,timeout=10))
def put(k,v):
    subprocess.run(['sysctl','-w',f'{k}={v}'],check=True,stdout=subprocess.DEVNULL,timeout=10)
    if get(k)!=v: raise RuntimeError(f'kernel did not accept {k}')

def ordered(current,target):
    # Raise ceilings before defaults; lower defaults/TCP vectors before ceilings.
    maxkeys=KEYS[:2]
    return [k for k in maxkeys if int(target[k])>int(current[k])] + [k for k in KEYS if k not in maxkeys] + [k for k in maxkeys if int(target[k])<=int(current[k])]

def migrate(mode, etc=Path('/etc'), run=Path('/run'), backups=Path('/var/backups/autoscript-bbr'), mem=None):
    main=etc/'sysctl.conf'; drop=etc/'sysctl.d'/'99-autoscript-bbr.conf'
    if not main.is_file() or main.is_symlink() or drop.is_symlink() or (drop.exists() and not drop.is_file()):
        print('SKIP: konfigurasi tidak reguler'); return 0
    original=main.read_bytes(); old_drop=drop.read_bytes() if drop.exists() else None
    text=original.decode('utf-8',errors='surrogateescape'); rows=list(assignments(text))
    if any(v not in KNOWN[k] for _,k,v in rows): print('SKIP: sysctl.conf kustom'); return 0
    installed={}
    if old_drop is not None:
        d=old_drop.decode('utf-8',errors='surrogateescape'); dr=list(assignments(d)); installed={k:v for _,k,v in dr}
        # Require exact generated content, not just a matching header.
        if not any(d==render(name) for name in PROFILES): print('SKIP: profil terkelola telah dikustomisasi'); return 0
        if rows: print('SKIP: duplikasi profil dengan sysctl.conf'); return 0
    elif mode=='update' and set(k for _,k,_ in rows)!=set(KEYS):
        print('SKIP: profil legacy tidak lengkap/tidak dikenal'); return 0
    # Do not override admin/runtime drop-ins, including aliases to other files.
    for folder in (etc/'sysctl.d', run/'sysctl.d'):
        for f in sorted(folder.glob('*.conf')):
            if f==drop or f.resolve()==main.resolve(): continue
            if f.is_symlink() and f.resolve()==Path('/dev/null'): continue
            if list(assignments(f.read_text(errors='surrogateescape'))):
                print(f'SKIP: konflik konfigurasi {f}'); return 0
    if etc == Path('/etc'):
        for folder in (Path('/usr/local/lib/sysctl.d'), Path('/usr/lib/sysctl.d'), Path('/lib/sysctl.d')):
            for f in folder.glob('*.conf'):
                if f.name <= drop.name or any((d/f.name).exists() or (d/f.name).is_symlink() for d in (etc/'sysctl.d',run/'sysctl.d')): continue
                if list(assignments(f.read_text(errors='surrogateescape'))):
                    print(f'SKIP: konflik vendor {f}'); return 0
    profile=select(read_mem() if mem is None else mem); target=PROFILES[profile]
    # Unsupported/read-only containers: no persistent config written unless all runtime writes succeed.
    try: current={k:get(k) for k in KEYS}
    except (OSError,subprocess.SubprocessError) as e:
        print(f'SKIP: sysctl tidak tersedia: {e}'); return 0
    # On existing VPS, require known runtime values too: do not overwrite
    # runtime-only custom tuning or a legacy profile that was never applied.
    if mode=='update' and any(current[k] not in KNOWN[k] for k in KEYS):
        print('SKIP: sysctl runtime kustom'); return 0
    # Preserve inline comments from legacy lines, as standalone comments.
    indices={i for i,_,_ in rows}; lines=text.splitlines(keepends=True)
    cleaned=''.join(line if i not in indices else ('#'+line.split('#',1)[1] if '#' in line else ';'+line.split(';',1)[1] if ';' in line else '') for i,line in enumerate(lines)).encode('utf-8',errors='surrogateescape')
    desired=render(profile).encode()
    if original==cleaned and old_drop==desired and current==target:
        print(f'Profil {profile} sudah aktif'); return 0
    # backup before any writes; no service restart.
    backups.mkdir(mode=0o700,parents=True,exist_ok=True)
    saved=Path(tempfile.mkdtemp(prefix='backup.',dir=backups)); shutil.copy2(main,saved/'sysctl.conf')
    if old_drop is not None: shutil.copy2(drop,saved/drop.name)
    (saved/'runtime.json').write_text(json.dumps(current,indent=2)+'\n')
    changed=[]; main_written=drop_written=False
    def unchanged(): return main.read_bytes()==original and (drop.read_bytes() if drop.exists() else None)==old_drop and not main.is_symlink() and not drop.is_symlink()
    try:
        if not unchanged(): raise RuntimeError('config changed during audit')
        for k in ordered(current,target):
            if current[k]==target[k]: continue
            changed.append(k); put(k,target[k])
        if not unchanged(): raise RuntimeError('config changed during apply')
        drop.parent.mkdir(parents=True,exist_ok=True)
        if old_drop!=desired: atomic(drop,desired,drop if old_drop is not None else None); drop_written=True
        if cleaned!=original: atomic(main,cleaned,main); main_written=True
    except Exception as e:
        print(f'GAGAL: {e}; backup {saved}',file=sys.stderr)
        ok=True
        for path,written,expected,prior in ((main,main_written,cleaned,original),(drop,drop_written,desired,old_drop)):
            if not written: continue
            try:
                if path.is_symlink() or path.read_bytes()!=expected: raise RuntimeError('config changed externally')
                if prior is None: path.unlink()
                else: atomic(path,prior,saved/path.name)
            except Exception as ex: ok=False; print(f'Rollback file gagal: {ex}',file=sys.stderr)
        for k in reversed(changed):
            try:
                if get(k)!=current[k]: put(k,current[k])
            except Exception as ex: ok=False; print(f'Rollback runtime gagal: {k}: {ex}',file=sys.stderr)
        print('Rollback berhasil' if ok else 'Rollback tidak lengkap; periksa backup',file=sys.stderr)
        return 1
    print(f'Profil {profile} aktif; backup: {saved}'); return 0

def render(name):
    return HEADER+f'# Profile: {name}\n'+''.join(f'{k} = {v}\n' for k,v in PROFILES[name].items())

if __name__=='__main__':
    if os.geteuid()!=0: sys.exit('Root diperlukan')
    try:
        with open('/run/autoscript-bbr.lock','a') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX)
            sys.exit(migrate(sys.argv[1]))
    except Exception as e: sys.exit(f'GAGAL adaptive BBR: {e}')
PYADAPTIVE
}
case "${1:-}" in
    --update) adaptive_profile update; exit $? ;;
    '') ;;
    *) echo 'Argumen tidak dikenal' >&2; exit 2 ;;
esac

red='\e[1;31m'
green='\e[0;32m'
purple='\e[0;35m'
orange='\e[0;33m'
NC='\e[0m'
clear
#if [[ -e /usr/local/sbin/bbr ]]; then
     echo ""
#     echo -e "${green}TCP BBR Already Install${NC}"
     echo ""
#	 read -n1 -r -p "Press any key to continue..."
#	 menu
#else

echo -e "Installing TCP BBR Mod By NEWBIE STORE VPN"
echo -e "Please Wait BBR Installation Will Starting . . ."
sleep 5
clear

touch /usr/local/sbin/bbr

Add_To_New_Line(){
	if [ "$(tail -n1 $1 | wc -l)" == "0"  ];then
		echo "" >> "$1"
	fi
	echo "$2" >> "$1"
}

Check_And_Add_Line(){
	if [ -z "$(cat "$1" | grep "$2")" ];then
		Add_To_New_Line "$1" "$2"
	fi
}

Install_BBR(){
    # Fresh install only. Built-in BBR does not need to appear in lsmod.
    modprobe tcp_bbr 2>/dev/null || true
    if sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null | grep -qw bbr; then
        if sysctl -w net.ipv4.tcp_congestion_control=bbr >/dev/null; then
            Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_congestion_control = bbr"
            if [[ -d /sys/module/tcp_bbr ]]; then
                mkdir -p /etc/modules-load.d
                Check_And_Add_Line "/etc/modules-load.d/modules.conf" "tcp_bbr"
            fi
            modprobe sch_fq 2>/dev/null || true
            if sysctl -w net.core.default_qdisc=fq >/dev/null; then
                Check_And_Add_Line "/etc/sysctl.conf" "net.core.default_qdisc = fq"
                if [[ -d /sys/module/sch_fq ]]; then
                    mkdir -p /etc/modules-load.d
                    Check_And_Add_Line "/etc/modules-load.d/modules.conf" "sch_fq"
                fi
            fi
        fi
    else
        echo 'BBR tidak tersedia; congestion control kernel dipertahankan.'
    fi
}

Optimize_Parameters(){
echo -e "\e[32;1m================================\e[0m"
echo -e "\e[32;1mOptimize Parameters...\e[0m"
modprobe ip_conntrack
Check_And_Add_Line "/etc/security/limits.conf" "* soft nofile 65535"
Check_And_Add_Line "/etc/security/limits.conf" "* hard nofile 65535"
Check_And_Add_Line "/etc/security/limits.conf" "root soft nofile 51200"
Check_And_Add_Line "/etc/security/limits.conf" "root hard nofile 51200"
################################
##############################
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.all.route_localnet=1"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.ip_forward = 1"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.all.forwarding = 1"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.default.forwarding = 1"
################################
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv6.conf.all.forwarding = 1"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv6.conf.default.forwarding = 1"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv6.conf.lo.forwarding = 1"
################################
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv6.conf.all.disable_ipv6 = 1"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv6.conf.default.disable_ipv6 = 1"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv6.conf.lo.disable_ipv6 = 1"
################################
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv6.conf.all.accept_ra = 2"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv6.conf.default.accept_ra = 2"
################################
Check_And_Add_Line "/etc/sysctl.conf" "net.core.netdev_budget = 50000"
Check_And_Add_Line "/etc/sysctl.conf" "net.core.netdev_budget_usecs = 5000"
Check_And_Add_Line "/etc/sysctl.conf" "fs.file-max = 51200"
Check_And_Add_Line "/etc/sysctl.conf" "net.netfilter.nf_conntrack_max=262144"
Check_And_Add_Line "/etc/sysctl.conf" "net.netfilter.nf_conntrack_tcp_timeout_time_wait=30"
Check_And_Add_Line "/etc/sysctl.conf" "net.core.optmem_max = 65536"
################################
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.icmp_echo_ignore_all = 0"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.icmp_echo_ignore_broadcasts = 1"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.icmp_ignore_bogus_error_responses = 1"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.all.accept_redirects = 0"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.default.accept_redirects = 0"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.all.secure_redirects = 0"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.default.secure_redirects = 0"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.all.send_redirects = 0"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.default.send_redirects = 0"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.default.rp_filter = 0"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.all.rp_filter = 0"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_keepalive_time = 1200"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_keepalive_intvl = 15"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_keepalive_probes = 5"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_synack_retries = 2"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_rfc1337 = 0"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_timestamps = 1"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_tw_reuse = 1"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_fin_timeout = 15"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.ip_local_port_range = 1024 65535"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_max_tw_buckets = 2000000"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_fastopen = 3"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.udp_rmem_min = 8192"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.udp_wmem_min = 8192"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_mtu_probing = 0"
##############################
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.all.arp_ignore = 2"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.default.arp_ignore = 2"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.all.arp_announce = 2"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.conf.default.arp_announce = 2"
##############################
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_autocorking = 0"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_slow_start_after_idle = 0"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_notsent_lowat = 16384"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_no_metrics_save = 1"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_ecn = 2"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_ecn_fallback = 1"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.tcp_frto = 0"
##############################
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv6.conf.all.accept_redirects = 0"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv6.conf.default.accept_redirects = 0"
Check_And_Add_Line "/etc/sysctl.conf" "vm.swappiness = 1"
Check_And_Add_Line "/etc/sysctl.conf" "vm.overcommit_memory = 1"
Check_And_Add_Line "/etc/sysctl.conf" "#vm.nr_hugepages=1280"
Check_And_Add_Line "/etc/sysctl.conf" "kernel.pid_max=64000"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.neigh.default.gc_thresh3=8192"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.neigh.default.gc_thresh2=4096"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv4.neigh.default.gc_thresh1=2048"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv6.neigh.default.gc_thresh3=8192"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv6.neigh.default.gc_thresh2=4096"
Check_And_Add_Line "/etc/sysctl.conf" "net.ipv6.neigh.default.gc_thresh1=2048"
Check_And_Add_Line "/etc/sysctl.conf" "net.netfilter.nf_conntrack_max = 262144"
Check_And_Add_Line "/etc/sysctl.conf" "net.nf_conntrack_max = 262144"

##############################
##############################
Check_And_Add_Line "/etc/systemd/system.conf" "DefaultTimeoutStopSec=30s"
Check_And_Add_Line "/etc/systemd/system.conf" "DefaultLimitCORE=infinity"
Check_And_Add_Line "/etc/systemd/system.conf" "DefaultLimitNOFILE=65535"
echo -e "\e[0;32mSuccesfully Optimize Parameters.\e[0m"
echo -e "\e[32;1m================================\e[0m"
}
Install_BBR
Optimize_Parameters
adaptive_profile install || { echo "Adaptive tuning gagal; periksa pesan/backup" >&2; exit 1; }
echo -e '\e[32;1m============================================================\e[0m'
echo -e '\e[0;32m                  Installation Success!                     \e[0m'
echo -e '\e[32;1m============================================================\e[0m'
sleep 3