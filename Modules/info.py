#!/usr/bin/python3
"""On-demand IP/license cache and lightweight local monitoring; no background task."""
import datetime as dt
import fcntl
import ipaddress
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

IP_URL='https://ipv4.icanhazip.com'
LICENSE_URL='https://raw.githubusercontent.com/kizaruvpn/izinsc/main/ip'
UNITS=('ssh','dropbear','ws','nginx','haproxy','xray','xray-quota','vnstat','chrony','kyt','sellvpn','apisellvpn','noobzvpns','udp-custom','udp-mini-1','udp-mini-2','udp-mini-3','slowdns','openvpn-server@server-tcp','openvpn-server@server-udp')

def fetch(url):
    p=subprocess.run(['/usr/bin/curl','-q','-fsSL','--proto','=https','--proto-redir','=https','--connect-timeout','3','--max-time','6','--max-filesize','1048576',url],capture_output=True,text=True,timeout=8,check=True)
    if len(p.stdout)>1048576: raise ValueError('Respons terlalu besar')
    return p.stdout

def public_ip(raw):
    ip=ipaddress.IPv4Address(raw.strip())
    if not ip.is_global: raise ValueError('IP publik tidak valid')
    return str(ip)

def license_row(raw,ip):
    rows=[x.split() for x in raw.splitlines() if len(x.split())>=4 and ip in x.split() and (x.split()[0]==ip or ip in x.split()[3:])]
    if len(rows)!=1 or len(rows[0])<4: raise ValueError('Izin IP tidak ditemukan/tidak unik')
    name,expiry=rows[0][1:3]
    if not re.fullmatch(r'[\w.@-]{1,128}',name): raise ValueError('Nama izin tidak valid')
    if expiry!='Lifetime': dt.date.fromisoformat(expiry)
    return {'name':name,'expiry':expiry}

def authorized(row,today=None):
    return row['expiry']=='Lifetime' or dt.date.fromisoformat(row['expiry'])>(today or dt.date.today())

class Cache:
    def __init__(self,root=Path('/run/kizaru-info'),downloader=fetch,clock=time.time):
        self.root=root; self.download=downloader; self.clock=clock
    def get(self,key,ttl,loader):
        self.root.mkdir(mode=0o700,parents=True,exist_ok=True)
        if self.root.is_symlink() or self.root.stat().st_uid!=os.geteuid() or self.root.stat().st_mode&0o077: raise RuntimeError('Direktori cache tidak privat')
        with (self.root/'lock').open('a') as lock:
            # bounded wait, never block menu indefinitely behind a failed fetch
            end=time.monotonic()+9
            while True:
                try: fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB); break
                except BlockingIOError:
                    if time.monotonic()>=end: raise RuntimeError('Cache sedang diperbarui')
                    time.sleep(.05)
            path=self.root/(key+'.json'); now=self.clock()
            try:
                entry=json.loads(path.read_text()); age=now-entry['time']
                if 0<=age<15 and entry.get('failed'): raise RuntimeError('Unduhan sebelumnya gagal; coba lagi setelah 15 detik')
                if not entry.get('failed') and 0<=age<ttl: return entry['value']
            except (OSError,ValueError,KeyError,TypeError): pass
            try: value=loader(); failed=False
            except (OSError,ValueError,RuntimeError,subprocess.SubprocessError): value=None; failed=True
            with tempfile.NamedTemporaryFile(mode='w',dir=self.root,delete=False) as f:
                tmp=f.name; json.dump({'time':self.clock(),'value':value,'failed':failed},f)
            os.replace(tmp,path)
            if failed: raise RuntimeError("Unduhan/verifikasi data gagal")
            return value
    def ip(self): return self.get('ip',300,lambda:public_ip(self.download(IP_URL)))
    def license(self):
        ip=self.ip()
        return self.get('license-'+ip,60,lambda:license_row(self.download(LICENSE_URL),ip))

def meminfo(root=Path('/')):
    data={}
    for line in (root/'proc/meminfo').read_text().splitlines():
        k,v=line.split(':',1); data[k]=int(v.split()[0])*1024
    return {'ram_total':data['MemTotal'],'ram_available':data.get('MemAvailable',data['MemFree']),'swap_total':data['SwapTotal'],'swap_used':data['SwapTotal']-data['SwapFree']}

def cpu_ticks(root=Path('/')):
    fields=list(map(int,(root/'proc/stat').read_text().splitlines()[0].split()[1:9]));return sum(fields),fields[3]+fields[4]

def cpu_usage(a,b):
    total=b[0]-a[0]; idle=b[1]-a[1]
    return round(100*(total-idle)/total,1) if total>0 and 0<=idle<=total else None

def service_states():
    # systemctl show can return nonzero for uninstalled optional units.
    p=subprocess.run(['systemctl','show','--property=Id,ActiveState,LoadState','--',*[u+'.service' for u in UNITS]],capture_output=True,text=True,timeout=5)
    out={u:'unknown' for u in UNITS}
    for block in p.stdout.split('\n\n'):
        d=dict(line.split('=',1) for line in block.splitlines() if '=' in line); unit=d.get('Id','').removesuffix('.service') if sys.version_info>=(3,9) else d.get('Id','').replace('.service','')
        if unit in out: out[unit]='not-installed' if d.get('LoadState')=='not-found' else d.get('ActiveState','unknown')
    return out

def monitor(root=Path('/'),services=service_states):
    a=cpu_ticks(root); time.sleep(.2); b=cpu_ticks(root)
    disk=os.statvfs(root); mem=meminfo(root)
    net={}
    for line in (root/'proc/net/dev').read_text().splitlines()[2:]:
        if ':' not in line: continue
        iface,vals=line.split(':',1); v=vals.split(); net[iface.strip()]={'rx_bytes':int(v[0]),'tx_bytes':int(v[8])}
    sock={}
    for name in ('sockstat','sockstat6'):
        try:
            for line in (root/'proc/net'/name).read_text().splitlines():
                fields=line.split(); sock[fields[0].rstrip(':')]=dict(zip(fields[1::2],map(int,fields[2::2])))
        except (OSError,ValueError): pass
    try: states=services()
    except (OSError,subprocess.SubprocessError): states={u:'unknown' for u in UNITS}
    return dict(mem,cpu_percent=cpu_usage(a,b),cpu_count=os.cpu_count(),load=(root/'proc/loadavg').read_text().split()[:3],uptime_seconds=int(float((root/'proc/uptime').read_text().split()[0])),disk_total=disk.f_blocks*disk.f_frsize,disk_available=disk.f_bavail*disk.f_frsize,network=net,sockets=sock,services=states)

def display(m):
    mib=lambda n:f'{n/1048576:.0f} MiB'
    lines=['KIZARU STORE VPN | PERFORMANCE MONITOR',f'CPU: {m["cpu_percent"]}% | Load: {" / ".join(m["load"])} | vCPU: {m["cpu_count"]}',f'RAM: {mib(m["ram_total"]-m["ram_available"])} / {mib(m["ram_total"])} | Swap: {mib(m["swap_used"])} / {mib(m["swap_total"])}',f'Disk / available: {mib(m["disk_available"])} / {mib(m["disk_total"])} | Uptime: {m["uptime_seconds"]//60} menit']
    lines+=['TCP inuse: '+str(m['sockets'].get('TCP',{}).get('inuse','?'))+' | UDP inuse: '+str(m['sockets'].get('UDP',{}).get('inuse','?')),'Network counters (sejak interface aktif):']
    lines += [f' {k}: RX {mib(v["rx_bytes"])} | TX {mib(v["tx_bytes"])}' for k,v in m['network'].items() if k!='lo']
    lines+=['Service:']+[f' {k}: {v}' for k,v in m['services'].items()]
    return '\n'.join(lines)

def main():
    if os.geteuid()!=0: raise ValueError('Jalankan sebagai root')
    args=sys.argv[1:]; cache=Cache()
    if args==['ip']: print(cache.ip())
    elif args==['license']: 
        row=cache.license();print(row['name'],row['expiry'])
    elif args==['authorize']:
        if not authorized(cache.license()): raise ValueError('Izin script expired')
    elif args in (['monitor'],['monitor','--json']):
        m=monitor();print(json.dumps(m) if len(args)>1 else display(m))
    else: raise ValueError('Gunakan ip | license | authorize | monitor [--json]')
if __name__=='__main__':
    try: main()
    except (OSError,ValueError,RuntimeError,subprocess.SubprocessError) as e:
        print('KIZARU: '+str(e),file=sys.stderr);sys.exit(1)
