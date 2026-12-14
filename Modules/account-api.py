#!/usr/bin/python3
"""Root-only local JSON/legacy bot adapter. Uses the same Xray transaction lock.
No TCP listener, no authentication bypass, no raw configuration or shell commands.
"""
import base64
import datetime as dt
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import quote
import uuid

HERE=Path(__file__).resolve().parent
BASE=HERE.parent if (HERE.parent/'Fls/xray-backend.py').is_file() else Path('/opt/kizaru-modules')
spec=importlib.util.spec_from_file_location('xray_backend',BASE/'Fls/xray-backend.py')
x=importlib.util.module_from_spec(spec);spec.loader.exec_module(x)
info_spec=importlib.util.spec_from_file_location('kizaru_info',BASE/'Modules/info.py')
info=importlib.util.module_from_spec(info_spec);info_spec.loader.exec_module(info)
TEMPLATES=json.loads((BASE/'Modules/account-templates.json').read_text())


def integer(value,minval,maxval):
    if isinstance(value,bool) or not isinstance(value,(int,str)) or not re.fullmatch(r'[0-9]{1,12}',str(value)): raise ValueError('Input angka tidak valid')
    value=int(value)
    if not minval<=value<=maxval: raise ValueError('Angka di luar batas')
    return value

def domain_for(b):
    d=x.read(b.path('etc/xray/domain')).strip()
    if not re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9.-]{0,251}[A-Za-z0-9])?',d) or '..' in d: raise ValueError('Domain VPS tidak valid')
    return d

def links(p,u,secret,d):
    raw_user=u; u=quote(u,safe=''); sec=quote(secret,safe='')
    if p=='vmess':
        def vm(port,tls,net,path):
            z={'v':'2','ps':raw_user,'add':d,'port':str(port),'id':secret,'aid':'0','net':net,'path':path,'type':'none' if net=='ws' else 'gun','host':d,'tls':tls,'sni':d if tls else ''}
            return 'vmess://'+base64.b64encode(json.dumps(z,separators=(',',':')).encode()).decode()
        return [vm(443,'tls','ws','/vmess'),vm(80,'','ws','/vmess'),vm(443,'tls','grpc','vmess-grpc')]
    if p=='shadowsocks':
        enc=base64.b64encode(('aes-128-gcm:'+secret).encode()).decode()
        return [f'ss://{enc}@{d}:443?plugin=xray-plugin;mux=0;path=/ss-ws;host={d};tls#{u}',f'ss://{enc}@{d}:443?plugin=xray-plugin;mux=0;serviceName=ss-grpc;host={d};tls#{u}']
    path='/vless' if p=='vless' else '/trojan-ws'; prefix=f'{p}://{sec}@{d}'
    ws=lambda port,tls:f'{prefix}:{port}?path={quote(path,safe="")}&security={tls}&host={d}&type=ws'+('&encryption=none' if p=='vless' else '')+(f'&sni={d}' if tls=='tls' else '')+f'#{u}'
    grpc=f'{prefix}:443?mode=gun&security=tls&type=grpc&serviceName={p}-grpc&sni={d}'+('&encryption=none' if p=='vless' else '')+f'#{u}'
    return [ws(443,'tls'),ws(80,'none'),grpc]

def render(b,p,u,secret,expiry,days):
    d=domain_for(b); result=links(p,u,secret,d); today=dt.date.today()
    # Templates from menu; only explicit placeholders replaced, never evaluated.
    values=dict(user=u,uuid=secret,domain=d,nama='KIZARU STORE VPN',masaaktif=str(days),expe=expiry,tnggl=today.isoformat(),cipher='aes-128-gcm')
    if p in ('vmess','vless'): values.update({p+'link'+str(i+1):v for i,v in enumerate(result)})
    if p=='trojan': values.update(trojanlink=result[0],trojanlink1=result[2],trojanlink2=result[1])
    files={}
    for name,template in TEMPLATES[p].items():
        sub=lambda m:values[m.group(1) or m.group(2)]
        name=re.sub(r'\$\{(\w+)\}|\$(\w+)',sub,name)
        text=re.sub(r'\$\{(\w+)\}|\$(\w+)',sub,template)
        files[b.path('var/www/html')/name]=text
    return result,files

# All callers including bot and external adapters pass the same schema.
SCHEMA={
 'add':({'user','days','quota','ip'},{'secret'}), 'recover':({'user','days','quota','ip'},set()),
 'trial':({'minutes'},set()), 'renew':({'user','days'},{'quota','ip'}),
 'delete':({'user'},{'strict'}), 'lock':({'user'},{'strict'}), 'unlock':({'user'},set()),
 'set-limit':({'user','kind','value'},set()),'list':(set(),set()),'online':(set(),set())}

def dispatch(b,req,authorize=None,schedule=None):
    if not isinstance(req,dict): raise ValueError('JSON object diperlukan')
    act=req.get('action'); p=req.get('protocol')
    if act not in SCHEMA or p not in x.MARK: raise ValueError('Action/protocol tidak didukung')
    must,optional=SCHEMA[act];keys=set(req)-{'action','protocol'}
    if not must<=keys<=must|optional: raise ValueError('Field request tidak valid')
    if act in ('add','recover','trial') and authorize: authorize()
    if 'strict' in req and not isinstance(req['strict'],bool): raise ValueError('strict harus boolean')
    with b.locked(nonblock=True):
        if p=='shadowsocks' and not all(a in b.config().splitlines() for a in x.ANCHORS[p]): raise ValueError('Shadowsocks OFF; aktifkan modul terlebih dahulu')
        data=x.accounts(b.config()); u=x.valid_user(req['user']) if 'user' in req else None
        if act=='list': return {'accounts':[{'user':k[1],'expiry':v[0][1]} for k,v in data.items() if k[0]==p]}
        if act=='online':
            # Same bounded time-window semantics as the limit worker, not actual device count.
            import time
            since=dt.datetime.now()-dt.timedelta(seconds=60)
            found=x.log_ips(x.recent_log_lines(b.path('var/log/xray/access.log'),since),since)
            return {'recent':[{'user':k[1],'ip_count':len(found[k[1]])} for k in data if k[0]==p and k[1] in found]}
        if act in ('add','trial','recover'):
            days=1 if act=='trial' else integer(req['days'],1,3650)
            if act=='trial':
                minutes=integer(req['minutes'],1,1440); u='Trial'+uuid.uuid4().hex[:10]; quota=1; ip=10
            else: quota=integer(req['quota'],0,10**9);ip=integer(req['ip'],0,100000)
            if act=='recover':
                rows=[v.split() for v in x.read(b.path('etc/xray/.userall.db')).splitlines() if v.split()[:2]==[x.MARK[p],u]]
                if len(rows)!=1 or len(rows[0])!=3: raise ValueError('Data recovery tidak unik')
                secret=rows[0][2]
            else: secret=req.get('secret',str(uuid.uuid4()))
            # UUIDs generated by original scripts; allow legacy safe password characters on recovery.
            if not isinstance(secret,str) or not re.fullmatch(r'[A-Za-z0-9._~!@+%=-]{1,128}',secret): raise ValueError('Kredensial tidak didukung')
            expiry=(dt.date.today()+dt.timedelta(days=days)).isoformat()
            result,files=render(b,p,u,secret,expiry,days)
            b.add(p,u,expiry,secret,quota,ip,act=='recover',extra_changes=files)
            if act=='trial':
                try: schedule(p,u,expiry,secret,minutes)
                except (OSError,subprocess.SubprocessError,RuntimeError):
                    b.remove([(p,u)],expected=expiry,secret=secret,strict=True);raise RuntimeError('Jadwal trial gagal; akun dibatalkan')
            return {'user':u,'expiry':expiry,'quota':quota,'ip':ip,'links':result}
        if act=='renew':
            if (p,u) not in data: raise ValueError('Akun aktif tidak ditemukan')
            old=data[p,u][0][1]; new=(x.date(old)+dt.timedelta(days=integer(req['days'],1,3650))).isoformat()
            if ('quota' in req)!=('ip' in req): raise ValueError('quota dan ip harus diberikan bersama')
            q=integer(req['quota'],0,10**9) if 'quota' in req else None;i=integer(req['ip'],0,100000) if 'ip' in req else None
            b.renew(p,u,old,new,q,i);return {'user':u,'expiry':new}
        if act=='set-limit':
            kind=req['kind'];
            if kind not in ('ip','quota'): raise ValueError('Jenis limit tidak valid')
            b.set_limit(p,u,kind,integer(req['value'],0,100000 if kind=='ip' else 10**9));return {'user':u}
        if act=='unlock': b.unlock(p,u)
        elif not b.remove([(p,u)],lock=act=='lock',strict=req.get('strict',False)): raise ValueError('Akun tidak ditemukan')
        return {'user':u}

def authorize():
    if not info.authorized(info.Cache().license()): raise ValueError('Izin script expired')

def schedule(p,u,expiry,secret,minutes):
    # Only validated generated trial credentials and names are allowed into at jobs.
    import shlex
    subprocess.run(['/usr/bin/at','now','+',str(minutes),'minutes'],input=shlex.join(['/usr/local/sbin/expire-trial',p,u,expiry,secret])+'\n',text=True,capture_output=True,check=True,timeout=15)

LEGACY={}
for suffix,p,short in [('vme','vmess','vm'),('vle','vless','vl'),('tro','trojan','tr')]:
    for cmd,act in [('add','add'),('trial','trial'),('renew','renew'),('del','delete'),('cek','online'),('member','list')]: LEGACY[f'bot-{cmd}-{suffix}']=(act,p)
    for cmd in ('lock','unlock','recover'): LEGACY[f'bot-{cmd}-{short}']=(cmd,p)
    LEGACY['bot-ganti-ip-'+p]=('set-limit',p)
LEGACY.update({'bot-add-ss':('add','shadowsocks'),'bot-trial-ss':('trial','shadowsocks'),'bot-del-ss':('delete','shadowsocks'),'bot-cek-ss':('online','shadowsocks'),'bot-member-ss':('list','shadowsocks'),'bot-renew-ss':('renew','shadowsocks'),'bot-lock-ss':('lock','shadowsocks'),'bot-unlock-ss':('unlock','shadowsocks'),'bot-cek-vless':('online','vless'),'bot-cek-tr':('online','trojan'),'bot-cek-ws':('online','vmess')})

def legacy_request(name,lines):
    act,p=LEGACY[name];r={'action':act,'protocol':p}
    fields={'add':('user','quota','ip','days'),'recover':('user','days','quota','ip'),'renew':('user','days','quota','ip'),'trial':('minutes',),'delete':('user',),'lock':('user',),'unlock':('user',),'set-limit':('user','value'),'online':(),'list':()}[act]
    if len(lines)!=len(fields): raise ValueError('Jumlah input bot tidak valid')
    r.update(zip(fields,lines))
    if act=='set-limit':r['kind']='ip'
    return r

def legacy_output(result,protocol=None):
    if 'links' in result:
        v=result['links']; return '\n'.join([v[0],v[2],v[1]] if protocol=='trojan' else v)
    if 'accounts' in result: return '\n'.join(f'{v["user"]} {v["expiry"]}' for v in result['accounts']) or 'Tidak ada akun'
    if 'recent' in result: return '\n'.join(f'{v["user"]}: {v["ip_count"]} IP (60 detik terakhir)' for v in result['recent']) or 'Tidak ada aktivitas tercatat'
    return 'OK '+result.get('user','')+(' '+result['expiry'] if 'expiry' in result else '')

def main():
    if os.geteuid()!=0: raise ValueError('Akses root diperlukan')
    raw=sys.stdin.read(65537)
    if len(raw)>65536: raise ValueError('Input terlalu besar')
    legacy=len(sys.argv)==3 and sys.argv[1]=='--legacy' and sys.argv[2] in LEGACY
    if not legacy and sys.argv[1:]!=['json']: raise ValueError('Gunakan kizaru-account-api json atau adapter bot resmi')
    req=legacy_request(sys.argv[2],raw.splitlines()) if legacy else json.loads(raw)
    result=dispatch(x.Backend(),req,authorize,schedule)
    print(legacy_output(result,req['protocol']) if legacy else json.dumps({'ok':True,**result},ensure_ascii=False))
if __name__=='__main__':
    try:main()
    except (ValueError,RuntimeError,OSError,KeyError,TypeError,subprocess.SubprocessError) as e:
        # No traceback or credentials in stdout on failure.
        print('KIZARU account: '+str(e),file=sys.stderr);sys.exit(1)
