#!/usr/bin/python3
"""KIZARU Xray 1.8.24 account backend. Keep the legacy text markers and quota files."""
import argparse
import contextlib
import datetime as dt
import fcntl
import hashlib
import ipaddress
import json
import os
import stat
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
from collections import defaultdict

MARK = {'vmess':'###','vless':'#&','trojan':'#!','shadowsocks':'#!#'}
ANCHORS = {'vmess':('#vmess','#vmessgrpc'),'vless':('#vless','#vlessgrpc'),'trojan':('#trojanws','#trojangrpc'),'shadowsocks':('#ssws','#ssgrpc')}
PROTO = {v:k for k,v in MARK.items()}
USER = re.compile(r'[A-Za-z0-9_@-][A-Za-z0-9._@-]{0,127}\Z')
ROW = re.compile(r'^(###|#&|#!#|#!) (\S+) (\d{4}-\d{2}-\d{2})\s*$')
XRAY = '/usr/local/bin/xray'
STOCK_DUMMY = '1d1c1d94-6987-4658-a4dc-8821a30fe7e0'

def rotate_stock_anchors(text):
    import uuid
    # Replace only known public placeholder lines directly before stock anchors.
    # Managed accounts and custom anchor credentials are never modified.
    candidate = str(uuid.uuid4())
    lines = text.splitlines(keepends=True)
    anchors = {a for group in ANCHORS.values() for a in group}
    for i, line in enumerate(lines):
        if line.strip() not in anchors: continue
        for j in range(i-1,max(-1,i-5),-1):
            if re.fullmatch(r'\s*"(?:id|password)"\s*:\s*"'+re.escape(STOCK_DUMMY)+r'"\s*,?\s*',lines[j]):
                lines[j]=lines[j].replace(STOCK_DUMMY,candidate); break
            if '{' in lines[j] or '}' in lines[j] or 'email' in lines[j]: break
    result=''.join(lines)
    if accounts(result)!=accounts(text): raise ValueError('Data akun berubah; rotasi ditolak')
    parse_config(result)
    return result


def run(*args, timeout=20):
    p = subprocess.run(args, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    if p.returncode: raise RuntimeError(f'{args[0]} gagal (kode {p.returncode})')
    return p.stdout


def valid_user(user):
    if not USER.fullmatch(user): raise ValueError('Username tidak valid')
    return user


def date(value):
    return dt.date.fromisoformat(value)


def parse_config(text):
    return json.loads(re.sub(r'(?m)^\s*#[^\n]*', '', text))


# Wire schema pinned to Xray-core v1.8.24 (HandlerService.AlterInbound).
# Only the four stock account types are encoded, never arbitrary user input types.
PORT_TAGS = {10001:('vless','ws'),10002:('vmess','ws'),10003:('trojan','ws'),10004:('shadowsocks','ws'),10005:('vless','grpc'),10006:('vmess','grpc'),10007:('trojan','grpc'),10008:('shadowsocks','grpc')}
RPC = '/xray.app.proxyman.command.HandlerService/AlterInbound'
SOCKET_DIR = '/run/kizaru-xray-api'
SOCKET = SOCKET_DIR+'/api.sock'
SOCKET_LISTEN = SOCKET+',0600'
UNIX_TARGET = 'unix://'+SOCKET
RUNTIME_DROPIN = '[Service]\nRuntimeDirectory=kizaru-xray-api\nRuntimeDirectoryMode=0700\nRuntimeDirectoryPreserve=no\n'

def stock_tag(inbound):
    p,net=PORT_TAGS.get(int(inbound.get('port',0)),(None,None))
    if p is None or inbound.get('protocol')!=p or inbound.get('listen')!='127.0.0.1' or inbound.get('streamSettings',{}).get('network')!=net:
        raise ValueError('Inbound bukan profil standar KIZARU')
    return 'kizaru-'+p+'-'+net

def api_safe(config, tagged=True):
    api=config.get('api',{}); inbounds=config.get('inbounds',[])
    endpoints=[i for i in inbounds if i.get('tag')=='api']
    if len(endpoints)!=1 or endpoints[0].get('protocol')!='dokodemo-door' or endpoints[0].get('settings',{}).get('address')!='127.0.0.1' or api.get('tag')!='api' or 'StatsService' not in api.get('services',[]):
        raise ValueError('Endpoint API tidak sesuai profil lokal')
    e=endpoints[0]
    private=e.get('listen')==SOCKET_LISTEN and 'port' not in e
    legacy=e.get('listen')=='127.0.0.1' and str(e.get('port'))=='10000'
    if not private and (tagged or not legacy): raise ValueError('HandlerService wajib melalui Unix socket privat')
    if set(e)-{'listen','port','protocol','settings','tag'} or e['settings']!={'address':'127.0.0.1'}: raise ValueError('Endpoint API custom ditolak')
    if api.get('listen') or any(config.get(k) for k in ('inbound','inboundDetour','reverse')) or config.get('routing',{}).get('balancers') or any(i.get('tag')=='api' for i in config.get('outbounds',[])):
        raise ValueError('Konfigurasi API/routing custom ditolak')
    routes=[r for r in config.get('routing',{}).get('rules',[]) if r.get('outboundTag')=='api']
    if routes!=[{'inboundTag':['api'],'outboundTag':'api','type':'field'}]: raise ValueError('Routing API tidak aman/berbeda')
    if tagged and config['routing']['rules'][0]!=routes[0]: raise ValueError('Rule API privat harus berada di urutan pertama')
    tags=[]
    for i in inbounds:
        if i.get('tag')=='api': continue
        tag=stock_tag(i); tags.append(tag)
        if tagged and i.get('tag')!=tag: raise ValueError('Tag inbound belum dimigrasi')
        if not tagged and i.get('tag') not in (None,tag): raise ValueError('Tag custom tidak diubah otomatis')
    if len(tags)!=len(set(tags)): raise ValueError('Inbound duplikat')
    if tagged and 'HandlerService' not in api['services']: raise ValueError('HandlerService belum aktif')

def api_blocks_safe(text):
    # Go's decoder can merge duplicate object keys. Inspect every top-level API
    # object, including the earlier duplicate present in the shipped template.
    pairs=json.loads(re.sub(r'(?m)^\s*#[^\n]*','',text),object_pairs_hook=lambda p:p)
    for key,value in pairs:
        if key=='api':
            if not isinstance(value,list) or any(k not in ('tag','services') for k,v in value):
                raise ValueError('API custom/direct TCP listener ditolak')

def prepare_dynamic(text):
    """Insert tags without reserializing legacy account markers. Reject custom layouts."""
    api_blocks_safe(text); before=parse_config(text); api_safe(before,False)
    for i in before['inbounds']:
        if i.get('tag')=='api' or i.get('tag'): continue
        port=int(i['port']); tag=stock_tag(i)
        pattern=r'(?m)^([ \t]*)"port"\s*:\s*"?'+str(port)+r'"?\s*,[ \t]*$'
        text,n=re.subn(pattern,lambda m:m[0]+'\n'+m[1]+'"tag": "'+tag+'",',text)
        if n!=1: raise ValueError('Format port custom; migrasi manual diperlukan')
    # Move the admin API off TCP: SSH forwarding can access even loopback ports.
    endpoint=next(i for i in before['inbounds'] if i.get('tag')=='api')
    if endpoint['listen']!=SOCKET_LISTEN:
        pattern=r'(?m)^(?P<indent>[ \t]*)"listen"\s*:\s*"127\.0\.0\.1"\s*,[ \t]*\n[ \t]*"port"\s*:\s*"?10000"?\s*,[ \t]*$'
        text,n=re.subn(pattern,lambda m:m['indent']+'"listen": "'+SOCKET_LISTEN+'",',text)
        if n!=1: raise ValueError('Format endpoint API custom')
        endpoint['listen']=SOCKET_LISTEN; endpoint.pop('port')
    # The original template has two api keys. The last one is effective; preserve
    # the text layout and ensure the effective services list includes HandlerService.
    if 'HandlerService' not in before['api']['services']:
        matches=list(re.finditer(r'"api"\s*:\s*\{\s*"services"\s*:\s*\[',text))
        if not matches: raise ValueError('Format API custom')
        pos=matches[-1].end(); text=text[:pos]+'"HandlerService", '+text[pos:]
    # Prioritize the dedicated private API route over the broad private-IP block.
    # All customer rules retain their original relative order.
    rules=before['routing']['rules']; route=next(r for r in rules if r.get('outboundTag')=='api')
    if rules[0]!=route:
        pattern=r'\{\s*"inboundTag"\s*:\s*\[\s*"api"\s*\]\s*,\s*"outboundTag"\s*:\s*"api"\s*,\s*"type"\s*:\s*"field"\s*\}\s*,'
        m=re.search(pattern,text)
        if not m: raise ValueError('Format rule API custom; migrasi manual diperlukan')
        block=m[0]; text=text[:m.start()]+text[m.end():]
        m=re.search(r'"routing"\s*:\s*\{\s*"rules"\s*:\s*\[',text)
        if not m: raise ValueError('Format routing custom')
        text=text[:m.end()]+'\n      '+block+'\n'+text[m.end():]
        rules.remove(route); rules.insert(0,route)
    after=parse_config(text); api_safe(after)
    expected=before
    for i in expected['inbounds']:
        if i.get('tag')!='api': i['tag']=stock_tag(i)
    if 'HandlerService' not in expected['api']['services']: expected['api']['services'].insert(0,'HandlerService')
    if after!=expected: raise ValueError('Migrasi mengubah konfigurasi lain')
    return text

def varint(n):
    if not isinstance(n,int) or n<0: raise ValueError('Invalid protobuf integer')
    result=bytearray()
    while n>127: result.append((n&127)|128); n>>=7
    result.append(n); return bytes(result)

def field(n,value):
    if isinstance(value,str): value=value.encode()
    return varint(n*8+2)+varint(len(value))+value

def integer(n,value): return varint(n*8)+varint(value)
def typed(name,value): return field(1,name)+field(2,value)

def account_wire(p,c):
    import uuid
    allowed={'email','level'}|({'id','alterId'} if p=='vmess' else {'id'} if p=='vless' else {'password','method'} if p=='shadowsocks' else {'password'})
    if set(c)-allowed or c.get('level',0)!=0 or (p=='vmess' and c.get('alterId',0)!=0) or (p=='shadowsocks' and c.get('method')!='aes-128-gcm'): raise ValueError('Akun custom memerlukan metode restart')
    valid_user(c['email'])
    secret=str(uuid.UUID(c['id'])) if p in ('vmess','vless') else c['password']
    if not isinstance(secret,str) or not secret: raise ValueError('Kredensial invalid')
    body=field(1,secret)
    if p=='vmess': body+=field(3,integer(1,2)) # SecurityType.AUTO
    if p=='shadowsocks': body+=integer(2,5) # AES_128_GCM
    return field(2,c['email'])+field(3,typed('xray.proxy.'+p+'.Account',body))

def rpc_wire(action,tag,p,c):
    if action=='add': op=typed('xray.app.proxyman.command.AddUserOperation',field(1,account_wire(p,c)))
    elif action=='remove': op=typed('xray.app.proxyman.command.RemoveUserOperation',field(1,c['email']))
    else: raise ValueError('Invalid operation')
    return field(1,tag)+field(2,op)

def dynamic_plan(old,new):
    """Return only exact managed client additions/deletions, or reject to legacy path."""
    import copy
    api_blocks_safe(old); api_blocks_safe(new)
    a,b=parse_config(old),parse_config(new); api_safe(a); api_safe(b)
    aa,bb=accounts(old),accounts(new)
    def strip(cfg):
        cfg=copy.deepcopy(cfg)
        for i in cfg['inbounds']:
            if i.get('tag')!='api': i['settings'].pop('clients',None)
        return cfg
    if strip(a)!=strip(b): raise ValueError('Perubahan bukan hanya akun')
    # Core validators can compare emails case-insensitively. Never send an ambiguous removal.
    for cfg,managed in ((a,aa),(b,bb)):
        seen={}
        for i in cfg['inbounds']:
            emails=set(); secrets=set(); p=i['protocol']
            for c in i.get('settings',{}).get('clients',[]):
                email=c.get('email',''); key=email.casefold(); secret=c.get('id',c.get('password'))
                if p in ('vmess','vless') and secret:
                    import uuid
                    secret=str(uuid.UUID(secret))
                if secret in secrets: raise ValueError('Kredensial duplikat di inbound')
                secrets.add(secret)
                if not email: continue
                if key in emails or (key in seen and seen[key]!=(p,email)): raise ValueError('Email ambigu')
                emails.add(key); seen[key]=(p,email)
    plan=[]
    for i,j in zip(a['inbounds'],b['inbounds']):
        if i.get('tag')=='api': continue
        p=i['protocol']; left=i['settings'].get('clients',[]); right=j['settings'].get('clients',[])
        for action,source,other,managed in [('remove',left,right,aa),('add',right,left,bb)]:
            other_set={json.dumps(c,sort_keys=True,separators=(',',':')) for c in other}
            for c in source:
                if json.dumps(c,sort_keys=True,separators=(',',':')) in other_set: continue
                key=p,c.get('email')
                if key not in managed or not any(item[3]==c for item in managed[key]): raise ValueError('Perubahan client tidak dikelola')
                # Validate removal too; avoid custom account semantics.
                account_wire(p,c)
                plan.append((action,i['tag'],p,c))
    if not plan: raise ValueError('Tidak ada operasi API')
    # Credential replacement in place isn't part of this stage.
    if {v[0] for v in plan}=={'add','remove'}: raise ValueError('Operasi campuran memerlukan restart')
    return plan

def stats_target(text):
    cfg=parse_config(text)
    if any(i.get('tag')=='api' and i.get('listen')==SOCKET_LISTEN for i in cfg.get('inbounds',[])):
        api_blocks_safe(text); api_safe(cfg); return UNIX_TARGET
    return '127.0.0.1:10000'

def grpc_apply(plan):
    import grpc,stat
    directory=Path(SOCKET_DIR); sock=Path(SOCKET)
    d=directory.lstat(); f=sock.lstat()
    if not stat.S_ISDIR(d.st_mode) or d.st_mode & 0o077 or not stat.S_ISSOCK(f.st_mode) or f.st_mode & 0o077 or f.st_uid!=d.st_uid:
        raise RuntimeError('Izin Unix socket API tidak privat')
    with grpc.insecure_channel(UNIX_TARGET,options=[('grpc.enable_retries',0)]) as channel:
        try:
            grpc.channel_ready_future(channel).result(timeout=5)
            call=channel.unary_unary(RPC)
            for action,tag,p,c in plan:
                if call(rpc_wire(action,tag,p,c),timeout=5)!=b'': raise RuntimeError('Respons HandlerService tidak dikenal')
        except (grpc.RpcError,grpc.FutureTimeoutError) as exc:
            # Do not expose upstream error messages containing customer data.
            raise RuntimeError('HandlerService gagal; konfigurasi akan dipulihkan') from None


def accounts(text):
    """Only accept exact managed marker + client line, never arbitrary sed ranges."""
    lines=text.splitlines(keepends=True); result=defaultdict(list)
    for i,line in enumerate(lines):
        m=ROW.fullmatch(line.rstrip('\r\n'))
        if not m: continue
        marker,user,expiry=m.groups(); valid_user(user); date(expiry)
        if i+1>=len(lines) or not lines[i+1].startswith('},{'):
            raise ValueError('Format akun Xray tidak dikenal')
        client=json.loads(lines[i+1].strip()[2:]+'}')
        if client.get('email')!=user: raise ValueError('Marker/email Xray tidak cocok')
        p=PROTO[marker]; secret=client.get('id' if p in ('vmess','vless') else 'password')
        if not isinstance(secret,str) or not secret or any(c.isspace() for c in secret): raise ValueError('Kredensial akun tidak valid')
        result[p,user].append((i,expiry,secret,client))
    for key,items in result.items():
        if len({(x[1],x[2]) for x in items})!=1: raise ValueError('Akun duplikat dengan tanggal/kredensial berbeda')
    return dict(result)


def change(text, keys, expiry=None):
    data=accounts(text); lines=text.splitlines(keepends=True)
    for key in keys:
        for i,_,_,_ in data[key]:
            if expiry is None: lines[i]=lines[i+1]=''
            else: lines[i]=f'{MARK[key[0]]} {key[1]} {expiry}\n'
    return ''.join(lines)


def add_client(text,p,u,expiry,secret):
    if not secret or any(c.isspace() for c in secret): raise ValueError('Kredensial tidak valid')
    if p in ('vmess','vless'):
        import uuid
        uuid.UUID(secret)
        client={'id':secret}
        if p=='vmess': client['alterId']=0
        client['email']=u
    else:
        client={'password':secret}
        if p=='shadowsocks': client['method']='aes-128-gcm'
        client['email']=u
    for anchor in ANCHORS[p]:
        if text.splitlines().count(anchor)!=1: raise ValueError('Inbound tidak aktif atau format anchor berbeda')
        text=text.replace(anchor+'\n',anchor+'\n'+f'{MARK[p]} {u} {expiry}\n'+'},'+json.dumps(client,separators=(',',': '))[:-1]+'\n',1)
    return text


def atomic(path, content, mode=0o600):
    path=Path(path); path.parent.mkdir(parents=True,exist_ok=True)
    if path.is_symlink(): raise ValueError('Symlink file data ditolak')
    st=path.stat() if path.exists() else None
    fd,name=tempfile.mkstemp(prefix='.kizaru-',dir=path.parent)
    try:
        with os.fdopen(fd,'wb') as f:
            os.fchmod(f.fileno(),st.st_mode & 0o777 if st else mode)
            if st: os.fchown(f.fileno(),st.st_uid,st.st_gid)
            f.write(content.encode() if isinstance(content,str) else content); f.flush(); os.fsync(f.fileno())
        os.replace(name,path)
        dfd=os.open(path.parent,os.O_RDONLY|os.O_DIRECTORY)
        try: os.fsync(dfd)
        finally: os.close(dfd)
    finally:
        if os.path.exists(name): os.unlink(name)


def read(path, default=''):
    if path.is_symlink(): raise ValueError('Symlink file data ditolak')
    try: return path.read_text()
    except FileNotFoundError: return default


def number(path,default=0):
    raw=read(path).strip()
    if not raw: return default
    if not re.fullmatch(r'[0-9]+',raw): raise ValueError(f'Nilai kuota/limit tidak valid: {path.name}')
    return int(raw)


def stat_values(raw):
    data=json.loads(raw)
    if not isinstance(data,dict) or set(data)-{'stat'} or not isinstance(data.get('stat',[]),list): raise ValueError('Respons statsquery tidak dikenal')
    result={}
    for entry in data.get('stat',[]):
        name=entry['name']; m=re.fullmatch(r'user>>>(.+)>>>traffic>>>downlink',name)
        if not m: continue
        value=entry.get('value',0)
        if isinstance(value,bool) or not re.fullmatch(r'[0-9]+',str(value)): raise ValueError('Counter tidak valid')
        if m[1] in result: raise ValueError('Counter duplikat')
        result[m[1]]=int(value)
    return result


def recent_log_lines(path,since,limit=8*1024*1024):
    """Read current log then last uncompressed rotation within one byte budget."""
    remaining=limit
    for p in (path,path.with_name(path.name+'.1')):
        if remaining<=0: break
        try:
            fd=os.open(p,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
        except (FileNotFoundError,OSError): continue
        with os.fdopen(fd,'rb') as f:
            info=os.fstat(f.fileno())
            if not stat.S_ISREG(info.st_mode): continue
            if p!=path and info.st_mtime<since.timestamp()-5: continue
            size=info.st_size; amount=min(size,remaining)
            f.seek(size-amount); chunk=f.read(amount); remaining-=len(chunk)
            if size>amount: chunk=chunk.partition(b'\n')[2]
            for line in chunk.splitlines(): yield line.decode(errors='replace')


def log_ips(lines,since=None):
    """One pass; never count loopback proxy addresses as real client IPs."""
    found=defaultdict(set)
    for line in lines:
        if since is not None:
            stamp=re.match(r'^(\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2})',line)
            if not stamp: continue
            try: when=dt.datetime.strptime(stamp[1],'%Y/%m/%d %H:%M:%S')
            except ValueError: continue
            if when<since or when>dt.datetime.now()+dt.timedelta(seconds=5): continue
        m=re.search(r'\bfrom\s+(?:tcp:|udp:)?(\S+)\s+accepted\b.*\bemail:\s*(\S+)\s*$',line)
        if not m: continue
        addr,user=m.groups()
        try:
            ip=ipaddress.ip_address(addr.rsplit(':',1)[0].strip('[]'))
            if ip.is_loopback or ip.is_unspecified: continue
            if getattr(ip,'ipv4_mapped',None): ip=ip.ipv4_mapped
            if ip.is_loopback: continue
        except ValueError: continue
        found[user].add(str(ip))
    return found


class Backend:
    def __init__(self,root=Path('/'),runner=run,rpc=grpc_apply):
        self.root=Path(root); self.run=runner; self.rpc=rpc
        self.cfg=self.path('etc/xray/config.json'); self.settings=self.path('etc/xray/.kizaru-quota-settings.json')
        self.state=self.path('etc/xray/.kizaru-quota-state.json')
        self.lock=self.path('run/lock/kizaru-xray.lock')
    def path(self,name): return self.root/name
    @contextlib.contextmanager
    def locked(self,nonblock=False):
        self.lock.parent.mkdir(parents=True,exist_ok=True)
        with self.lock.open('a') as f:
            fcntl.flock(f,fcntl.LOCK_EX | (fcntl.LOCK_NB if nonblock else 0)); yield
    def config(self):
        base=self.path('var/backups/kizaru-xray')
        if base.exists() and any(base.glob('txn-*')): raise RuntimeError('Transaksi Xray belum selesai; periksa /var/backups/kizaru-xray sebelum lanjut')
        return read(self.cfg)
    def opts(self):
        return json.loads(read(self.settings,json.dumps({'quota':list(MARK),'ip':[]})))
    def db(self,p): return self.path(f'etc/{p}/.{p}.db')
    def usage(self,p,u): return self.path(f'etc/limit/{p}/{u}')
    def cap(self,p,u): return self.path(f'etc/{p}/{u}')
    def ipcap(self,p,u): return self.path(f'etc/kyt/limit/{p}/ip/{u}')
    def get_state(self): return json.loads(read(self.state,'{}'))
    def checkpoint(self,text=None):
        text=self.config() if text is None else text; data=accounts(text)
        opts=self.opts(); wanted={key:items for key,items in data.items() if key[0] in opts['quota']}
        if not wanted: return {}
        generation=self.run('systemctl','show','-p','InvocationID','--value','xray').strip()
        if not re.fullmatch(r'[a-fA-F0-9]{32}',generation) or set(generation)=={'0'}: raise RuntimeError('Identitas proses Xray tidak tersedia')
        stats=stat_values(self.run(XRAY,'api','statsquery','--server='+stats_target(text),'-pattern','user>>>','-timeout','5',timeout=10))
        if generation!=self.run('systemctl','show','-p','InvocationID','--value','xray').strip(): raise RuntimeError('Xray berubah selama query; ulangi')
        counts=defaultdict(int)
        for _,u in data: counts[u]+=1
        managed=defaultdict(int); actual=defaultdict(int)
        for (_,u),items in data.items(): managed[u]+=len(items)
        for inbound in parse_config(text).get('inbounds',[]):
            for client in inbound.get('settings',{}).get('clients',[]):
                if client.get('email'): actual[client['email']]+=1
        previous=self.get_state(); state=dict(previous); totals={}; publish=[]
        for (p,u),items in wanted.items():
            if counts[u]!=1 or actual[u]!=managed[u]:
                print(f'Kuota ambigu (email sama lintas protokol): {p}/{u}',file=sys.stderr); continue
            key=p+'/'+u; fp=hashlib.sha256(items[0][2].encode()).hexdigest(); old=previous.get(key,{})
            file=self.usage(p,u)
            try: disk=number(file)
            except (ValueError,OSError) as e:
                print(f'Kuota {p}/{u} dilewati: {e}',file=sys.stderr); continue
            raw=stats.get(u,0)
            # First migration: old daemon reset counters; collect the uncollected tail once.
            if u not in stats and old.get('identity')==fp and old.get('generation')==generation: raw=old['raw']
            if old.get('identity')!=fp:
                total=disk+raw
            else:
                base=old['total'] if disk in (old['total'],old['previous']) else disk
                delta=raw-old['raw'] if old['generation']==generation and raw>=old['raw'] else raw
                total=base+delta
            state[key]={'identity':fp,'generation':generation,'raw':raw,'total':total,'previous':disk}
            totals[p,u]=total
            if total!=disk or not file.exists(): publish.append((file,total))
        # Persist the write-ahead snapshot before publishing legacy mirrors. No API reset.
        if state!=previous: atomic(self.state,json.dumps(state,sort_keys=True)+'\n')
        for file,total in publish: atomic(file,str(total)+'\n')
        # Finalize mirrors; distinguish a deliberate later reset from a pending write.
        if publish:
            for p,u in totals: state[p+'/'+u]['previous']=totals[p,u]
            atomic(self.state,json.dumps(state,sort_keys=True)+'\n')
        return totals
    def validate(self,text):
        parse_config(text); accounts(text)
        with tempfile.NamedTemporaryFile(mode='w',suffix='.json',dir=self.cfg.parent) as f:
            f.write(text); f.flush(); self.run(XRAY,'run','-test','-config',f.name,timeout=30)
    def generation(self):
        value=self.run('systemctl','show','-p','InvocationID','--value','xray').strip()
        if not re.fullmatch(r'[a-fA-F0-9]{32}',value) or set(value)=={'0'}: raise RuntimeError('Identitas proses Xray tidak tersedia')
        return value
    def require_dynamic(self):
        version=self.run(XRAY,'version').splitlines()[0]
        if not re.match(r'^Xray 1\.8\.24(?:\s|$)',version): raise ValueError('API dinamis hanya divalidasi untuk Xray 1.8.24')
        try: import grpc
        except ImportError: raise ValueError('Pasang python3-grpcio dari APT sebelum aktivasi API dinamis') from None
    def verify_stats(self,text):
        return stat_values(self.run(XRAY,'api','statsquery','--server='+stats_target(text),'-pattern','user>>>','-timeout','5',timeout=10))
    def enable_dynamic(self):
        self.require_dynamic(); old=self.config(); new=prepare_dynamic(old)
        if self.opts().get('dynamic') and old==new:
            self.verify_stats(old); return False
        opts=self.opts(); opts['dynamic']=True
        unit=self.run('systemctl','show','-p','ExecStart','--value','xray').strip()
        if '/usr/local/bin/xray run -config /etc/xray/config.json' not in unit or '-confdir' in unit: raise ValueError('ExecStart Xray custom; migrasi manual diperlukan')
        user=self.run('systemctl','show','-p','User','--value','xray').strip()
        if user not in ('','root','www-data'): raise ValueError('User service Xray custom; migrasi manual diperlukan')
        runtime=self.run('systemctl','show','-p','RuntimeDirectory','--value','xray').strip()
        if runtime not in ('','kizaru-xray-api'): raise ValueError('RuntimeDirectory custom; migrasi manual diperlukan')
        dropin=self.path('etc/systemd/system/xray.service.d/90-kizaru-api.conf')
        if dropin.exists() and read(dropin)!=RUNTIME_DROPIN: raise ValueError('Drop-in API custom tidak ditimpa')
        # Explicit maintenance only: load tags and service even if the disk already has them.
        self.transaction(new,{self.settings:json.dumps(opts)+'\n',dropin:RUNTIME_DROPIN},force_restart=True,strict=True,reload_units=True,verify_api=True)
        return True
    def transaction(self,text,changes,reset_keys=(),checkpoint_done=False,strict=False,force_restart=False,reload_units=False,verify_api=False):
        old=self.config(); restart=force_restart or parse_config(old)!=parse_config(text)
        if text!=old: self.validate(text)
        plan=None; generation=None
        if restart and not strict and not force_restart and self.opts().get('dynamic'):
            try:
                plan=dynamic_plan(old,text); self.require_dynamic(); generation=self.generation()
            except (ValueError,RuntimeError,ImportError,KeyError,IndexError):
                print('API dinamis tidak kompatibel untuk transaksi ini; menggunakan restart tervalidasi.',file=sys.stderr)
                plan=None
            if plan and any(op[0]=='add' and (op[2],op[3]['email']) in reset_keys for op in plan):
                # Never assign an old live counter/session to a newly-created account.
                raw=stat_values(self.run(XRAY,'api','statsquery','--server='+stats_target(old),'-pattern','user>>>','-timeout','5',timeout=10))
                revoked=self.get_state().get('__revoked__',{})
                if any(op[3]['email'].casefold() in {u.casefold() for u in raw} or revoked.get(op[3]['email'].casefold())==generation for op in plan):
                    print('Username memiliki counter/sesi generasi lama; restart tervalidasi diperlukan.',file=sys.stderr)
                    plan=None
        if restart and not checkpoint_done:
            self.checkpoint(old)
        # Retain a generation-scoped tombstone for deleted identities, including
        # accounts that never generated a traffic counter. Unlock of same account
        # keeps the previous counter baseline, unlike a newly-created account.
        if plan and generation!=self.generation(): raise RuntimeError('Xray berubah sebelum transaksi; ulangi')
        if plan and any(op[0]=='remove' for op in plan):
            state=self.get_state(); revoked={u:g for u,g in state.get('__revoked__',{}).items() if g==generation}
            for op,tag,p,c in plan: revoked[c['email'].casefold()]=generation
            state['__revoked__']=revoked
            for p,u in reset_keys: state.pop(p+'/'+u,None)
            changes[self.state]=json.dumps(state,sort_keys=True)+'\n'
            reset_keys=()
        if reset_keys:
            state=self.get_state()
            for p,u in reset_keys: state.pop(p+'/'+u,None)
            changes[self.state]=json.dumps(state,sort_keys=True)+'\n'
        if read(self.cfg)!=old: raise RuntimeError('Config berubah di luar lock; ulangi')
        if text!=old: changes={self.cfg:text,**changes}
        if any(p.is_symlink() or (p.exists() and not p.is_file()) for p in changes): raise ValueError('File transaksi bukan file reguler')
        if not changes: return False
        previous={p:(p.read_bytes() if p.exists() else None) for p in changes}
        previous_meta={p:(p.stat().st_mode & 0o777,p.stat().st_uid,p.stat().st_gid) for p in changes if p.exists()}
        # Local recovery copy survives unexpected process termination; no customer files in stdout.
        base=self.path('var/backups/kizaru-xray'); base.mkdir(parents=True,exist_ok=True); base.chmod(0o700)
        import shutil
        journal=Path(tempfile.mkdtemp(prefix='txn-',dir=base)); manifest={}
        for i,(p,content) in enumerate(previous.items()):
            name=str(i); manifest[str(p.relative_to(self.root))]={'file':name,'metadata':previous_meta[p]} if content is not None else None
            if content is not None: atomic(journal/name,content)
        atomic(journal/'manifest.json',json.dumps(manifest)+'\n')
        restarted=False
        try:
            for p,content in changes.items():
                if content is None: p.unlink(missing_ok=True)
                elif isinstance(content,str) and content==read(p) and p.exists(): continue
                else: atomic(p,content,mode=0o644 if p.parent==self.path('var/www/html') else 0o600)
            if restart:
                restarted=True
                if reload_units: self.run('systemctl','daemon-reload',timeout=45)
                if plan:
                    if generation!=self.generation(): raise RuntimeError('Xray berubah saat transaksi')
                    self.rpc(plan)
                    if read(self.cfg)!=text: raise RuntimeError('Config berubah di luar lock saat API')
                    if generation!=self.generation(): raise RuntimeError('Xray berubah saat API')
                    self.run('systemctl','is-active','--quiet','xray')
                else:
                    self.run('systemctl','restart','xray',timeout=45); self.run('systemctl','is-active','--quiet','xray')
                if verify_api: self.verify_stats(text)
        except BaseException:
            try:
                for p,content in previous.items():
                    if content is None: p.unlink(missing_ok=True)
                    else:
                        atomic(p,content); mode,uid,gid=previous_meta[p]; os.chmod(p,mode); os.chown(p,uid,gid)
                if restarted:
                    if reload_units: self.run('systemctl','daemon-reload',timeout=45)
                    self.run('systemctl','restart','xray',timeout=45); self.run('systemctl','is-active','--quiet','xray')
            except Exception:
                print(f'Rollback belum lengkap, backup: {journal}',file=sys.stderr); raise
            shutil.rmtree(journal); raise
        shutil.rmtree(journal)
        return restart and not plan
    def db_replace(self,p,u,row):
        lines=read(self.db(p)).splitlines(keepends=True)
        old=''.join(x for x in lines if not self.match_db(x,u))
        return old.rstrip('\n')+'\n'+row+'\n' if old and row else (row+'\n' if row else old)
    @staticmethod
    def match_db(line,u,casefold=False):
        parts=line.split(); return len(parts)>=2 and parts[0] in PROTO and (parts[1].casefold()==u.casefold() if casefold else parts[1]==u)
    def record(self,p,u,expiry,secret,quota,ip):
        return f'### {u} {expiry} {secret} {format(quota,"f") if hasattr(quota,"as_tuple") else quota} {ip}'
    def recorded_quota(self,p,u):
        # Preserve fractional SellVPN quotas when menu only edits expiry/IP. Keep the real byte cap authoritative.
        from decimal import Decimal, InvalidOperation
        cap=number(self.cap(p,u)); rows=[line.split() for line in read(self.db(p)).splitlines() if self.match_db(line,u)]
        if len(rows)==1 and len(rows[0])==6 and re.fullmatch(r'[0-9]+(?:\.[0-9]+)?',rows[0][4]):
            try:
                q=Decimal(rows[0][4])
                if int(q*1024**3)==cap:return q
            except (InvalidOperation,ValueError,OverflowError):pass
        return Decimal(cap)/Decimal(1024**3)
    def limit_changes(self,p,u,quota,ip):
        if not (0<=quota<=10**9 and 0<=ip<=100000): raise ValueError('Limit tidak valid')
        return {self.cap(p,u):str(int(quota*1024**3))+'\n' if quota else None,self.ipcap(p,u):str(ip)+'\n' if ip else None}
    def add(self,p,u,expiry,secret,quota,ip,recover=False,extra_changes=None):
        valid_user(u); date(expiry); text=self.config(); data=accounts(text)
        if any(str(c.get('email','')).casefold()==u.casefold() for i in parse_config(text).get('inbounds',[]) for c in i.get('settings',{}).get('clients',[])) or any(self.match_db(row,u,casefold=True) for row in read(self.path('etc/xray/.lock.db')).splitlines()): raise ValueError('Username sudah terdaftar/terkunci')
        new=add_client(text,p,u,expiry,secret)
        changes=self.limit_changes(p,u,quota,ip); changes[self.db(p)]=self.db_replace(p,u,self.record(p,u,expiry,secret,quota,ip)); changes[self.usage(p,u)]='0\n'
        # New account or recovery must not reuse previous counter baseline.
        if recover:
            path=self.path('etc/xray/.userall.db'); changes[path]=''.join(x for x in read(path).splitlines(keepends=True) if x.split()[:3]!=[MARK[p],u,secret])
        if extra_changes:
            # Only per-account legacy web export paths from the root-only adapter.
            allowed={self.path(f'var/www/html/{name}-{u}.txt') for name in ((p,) if p!='shadowsocks' else ('sodosokws','sodosokgrpc'))}
            if not set(extra_changes)<=allowed or set(extra_changes)&set(changes): raise ValueError('Export path tidak valid')
            changes.update(extra_changes)
        self.transaction(new,changes,reset_keys=[(p,u)])
    def renew(self,p,u,expected,expiry,quota=None,ip=None):
        text=self.config(); key=p,valid_user(u); data=accounts(text); date(expiry)
        if key not in data or data[key][0][1]!=expected: raise ValueError('Akun berubah; buka ulang menu')
        secret=data[key][0][2]; changes={}
        if quota is not None: changes.update(self.limit_changes(p,u,quota,ip))
        else: quota=self.recorded_quota(p,u); ip=number(self.ipcap(p,u))
        changes[self.db(p)]=self.db_replace(p,u,self.record(p,u,expiry,secret,quota,ip))
        self.transaction(change(text,[key],expiry),changes)
    def set_limit(self,p,u,kind,value):
        text=self.config(); valid_user(u); data=accounts(text); key=p,u
        if key in data: _,expiry,secret,_=data[key][0]
        else:
            rows=[x.split() for x in read(self.path('etc/xray/.lock.db')).splitlines() if x.split()[:2]==[MARK[p],u]]
            if len(rows)!=1 or len(rows[0])!=4: raise ValueError('Akun tidak ditemukan')
            _,_,expiry,secret=rows[0]
        quota=self.recorded_quota(p,u); ip=number(self.ipcap(p,u))
        if kind=='quota': quota=value
        else: ip=value
        changes=self.limit_changes(p,u,quota,ip)
        # Change only the selected cap; preserve custom byte-exact quota on IP edits.
        changes.pop(self.ipcap(p,u) if kind=='quota' else self.cap(p,u))
        changes[self.db(p)]=self.db_replace(p,u,self.record(p,u,expiry,secret,quota,ip))
        self.transaction(text,changes)
    def removable_lock(self,p,items):
        # Legacy lock database stores only credentials. Do not silently lose custom flow/level/cipher.
        for _,_,_,client in items:
            allowed={'id','email'} if p=='vless' else ({'id','email','alterId'} if p=='vmess' else ({'password','email','method'} if p=='shadowsocks' else {'password','email'}))
            if set(client)-allowed or (p=='vmess' and client.get('alterId',0)!=0) or (p=='shadowsocks' and client.get('method')!='aes-128-gcm'): return False
        return True
    def remove(self,keys,lock=False,expected=None,secret=None,checkpoint_done=False,strict=False):
        text=self.config(); data=accounts(text); keys=list(dict.fromkeys(keys))
        keys=[k for k in keys if k in data and (expected is None or data[k][0][1]==expected) and (secret is None or data[k][0][2]==secret)]
        if lock and any(not self.removable_lock(k[0],data[k]) for k in keys): raise ValueError('Akun dengan parameter custom perlu lock manual agar metadata tidak hilang')
        if not keys: return 0
        changes={}; archive=self.path('etc/xray/.lock.db' if lock else 'etc/xray/.userall.db'); content=read(archive)
        if lock and not content: content='#vmess\n#vless\n#trojan\n#shadowsocks\n'
        for p,u in keys:
            _,expiry,credential,_=data[p,u][0]
            row=f'{MARK[p]} {u} {expiry} {credential}' if lock else f'{MARK[p]} {u} {credential}'
            if row not in content.splitlines(): content=content.rstrip('\n')+'\n'+row+'\n'
            if not lock:
                db=self.db(p); changes[db]=''.join(x for x in changes.get(db,read(db)).splitlines(keepends=True) if not self.match_db(x,u))
                for path in (self.cap(p,u),self.usage(p,u),self.ipcap(p,u),self.path(f'var/www/html/{p}-{u}.txt')): changes[path]=None
                if p=='shadowsocks':
                    for name in ('sodosokws','sodosokgrpc'): changes[self.path(f'var/www/html/{name}-{u}.txt')]=None
        changes[archive]=content; self.transaction(change(text,keys),changes,reset_keys=[] if lock else keys,checkpoint_done=checkpoint_done,strict=strict); return len(keys)
    def expire_locked(self,today):
        text=self.config(); active=accounts(text); lockdb=self.path('etc/xray/.lock.db'); rows=read(lockdb).splitlines(keepends=True)
        selected=[]; counts=defaultdict(int)
        for line in rows:
            parts=line.split()
            if len(parts)>=2 and parts[0] in PROTO: counts[PROTO[parts[0]],parts[1]]+=1
        for line in rows:
            parts=line.split()
            if len(parts)!=4 or parts[0] not in PROTO or not USER.fullmatch(parts[1]): continue
            mark,u,expiry,secret=parts; p=PROTO[mark]; key=p,u
            try: date(expiry)
            except ValueError: continue
            if expiry<=today and key not in active and counts[key]==1: selected.append((line,p,u,secret))
        if not selected: return 0
        changes={lockdb:''.join(line for line in rows if line not in {r[0] for r in selected})}
        archive=self.path('etc/xray/.userall.db'); content=read(archive)
        for _,p,u,secret in selected:
            row=f'{MARK[p]} {u} {secret}'
            if row not in content.splitlines(): content=content.rstrip('\n')+'\n'+row+'\n'
            db=self.db(p); changes[db]=''.join(line for line in changes.get(db,read(db)).splitlines(keepends=True) if not self.match_db(line,u))
            for path in (self.cap(p,u),self.usage(p,u),self.ipcap(p,u),self.path(f'var/www/html/{p}-{u}.txt')): changes[path]=None
            if p=='shadowsocks':
                for name in ('sodosokws','sodosokgrpc'): changes[self.path(f'var/www/html/{name}-{u}.txt')]=None
        changes[archive]=content
        # A manually API-locked account may retain old authenticated sessions.
        # If expiry occurs in the same core generation, force strict revocation.
        revoked=self.get_state().get('__revoked__',{}); strict=False
        if any(u.casefold() in revoked for _,p,u,_ in selected):
            generation=self.generation(); strict=any(revoked.get(u.casefold())==generation for _,p,u,_ in selected)
        self.transaction(text,changes,reset_keys=[(p,u) for _,p,u,_ in selected],strict=strict,force_restart=strict); return len(selected)
    def unlock(self,p,u):
        valid_user(u); path=self.path('etc/xray/.lock.db'); content=read(path); rows=[x.split() for x in content.splitlines() if x.split()[:2]==[MARK[p],u]]
        if len(rows)!=1 or len(rows[0])!=4: raise ValueError('Data lock tidak unik')
        _,_,expiry,secret=rows[0]; date(expiry)
        if date(expiry)<=dt.date.today(): raise ValueError('Akun terkunci sudah expired')
        text=self.config()
        if any(str(c.get('email','')).casefold()==u.casefold() for i in parse_config(text).get('inbounds',[]) for c in i.get('settings',{}).get('clients',[])): raise ValueError('Username aktif sudah ada')
        self.transaction(add_client(text,p,u,expiry,secret),{path:''.join(x for x in content.splitlines(keepends=True) if x.split()[:2]!=[MARK[p],u])})
    def check(self,quota=True,ip=True):
        text=self.config(); data=accounts(text); opts=self.opts(); victims=set(); reasons={}
        if quota:
            for (p,u),total in self.checkpoint(text).items():
                try: cap=number(self.cap(p,u))
                except (ValueError,OSError) as e:
                    print(f'Limit {p}/{u} dilewati: {e}',file=sys.stderr); continue
                if cap>1 and total>cap: victims.add((p,u)); reasons[p,u]=f'QUOTA {total}/{cap}'
        if ip and any(p in opts['ip'] for p,u in data):
            path=self.path('var/log/xray/access.log')
            since=dt.datetime.now()-dt.timedelta(seconds=60)
            found=log_ips(recent_log_lines(path,since),since)
            counts=defaultdict(int)
            for _,u in data: counts[u]+=1
            for p,u in data:
                if p not in opts['ip'] or counts[u]!=1: continue
                try: cap=number(self.ipcap(p,u))
                except (ValueError,OSError) as e:
                    print(f'Limit IP {p}/{u} dilewati: {e}',file=sys.stderr); continue
                n=len(found.get(u,()))
                if cap>0 and n>cap: victims.add((p,u)); reasons[p,u]=f'IP {n}/{cap}'
        for k in list(victims):
            if not self.removable_lock(k[0],data[k]):
                victims.remove(k); print(f'Lock {k[0]}/{k[1]} dilewati: konfigurasi client custom',file=sys.stderr)
        if victims:
            # Non-destructive lock for all protocols, including SS (CLI unlock available).
            self.remove(sorted(victims),lock=True,checkpoint_done=quota,strict=True)
            for p,u in sorted(victims): print(f'Xray {p}/{u} locked: {reasons[p,u]}',flush=True)
            return [(p,u,reasons[p,u]) for p,u in sorted(victims)]
        return []


def notify(events):
    # Outside the configuration lock. One summary, optional existing bot settings.
    if not events: return
    import urllib.parse,urllib.request
    try:
        rows=[x.split() for x in Path('/etc/bot/.bot.db').read_text().splitlines() if x.startswith('#bot# ')]
        if len(rows)!=1 or len(rows[0])<3: return
        _,token,chat,*_=rows[0]
        if not re.fullmatch(r'[0-9]+:[A-Za-z0-9_-]+',token): return
        text='KIZARU STORE VPN — XRAY LIMIT\n'+'\n'.join(f'{p}/{u}: {r}' for p,u,r in events[:40])
        body=urllib.parse.urlencode({'chat_id':chat,'text':text}).encode()
        with urllib.request.urlopen('https://api.telegram.org/bot'+token+'/sendMessage',body,timeout=5): pass
    except Exception: print('Notifikasi limit gagal (penindakan tetap selesai)',file=sys.stderr)


def main():
    a=argparse.ArgumentParser(); sub=a.add_subparsers(dest='cmd',required=True)
    for name in ('daemon','once','expire','list','settings-status','dynamic-enable','dynamic-status','dynamic-disable','dynamic-check','secure-template'): sub.add_parser(name)
    s=sub.add_parser('prepare-config'); s.add_argument('file',type=Path)
    s=sub.add_parser('checkpoint'); s.add_argument('--locked',action='store_true')
    s=sub.add_parser('settings'); s.add_argument('kind',choices=['quota','ip']); s.add_argument('value',choices=['on','off'])
    s=sub.add_parser('add'); s.add_argument('protocol',choices=MARK); s.add_argument('user'); s.add_argument('expiry'); s.add_argument('secret'); s.add_argument('quota',type=int); s.add_argument('ip',type=int); s.add_argument('--recover',action='store_true')
    s=sub.add_parser('set-limit'); s.add_argument('protocol',choices=MARK); s.add_argument('user'); s.add_argument('kind',choices=['quota','ip']); s.add_argument('value',type=int)
    s=sub.add_parser('renew'); s.add_argument('protocol',choices=MARK); s.add_argument('user'); s.add_argument('expected'); s.add_argument('expiry'); s.add_argument('quota',type=int,nargs='?'); s.add_argument('ip',type=int,nargs='?')
    for name in ('delete','lock','unlock','trial-delete','trial-delete-manual'):
        s=sub.add_parser(name); s.add_argument('protocol',choices=MARK); s.add_argument('user');
        if name=='trial-delete': s.add_argument('expected',nargs='?'); s.add_argument('secret',nargs='?')
        if name in ('delete','lock'): s.add_argument('--strict',action='store_true',help='Putus semua sesi dengan restart tervalidasi')
    s=sub.add_parser('batch-delete'); s.add_argument('kind',choices=['expired','trial']); s.add_argument('file')
    args=a.parse_args(); b=Backend()
    if os.geteuid()!=0: raise ValueError('Jalankan sebagai root')
    if args.cmd=='prepare-config':
        b.require_dynamic(); atomic(args.file,prepare_dynamic(rotate_stock_anchors(read(args.file)))); return
    if args.cmd=='daemon':
        while True:
            try:
                with b.locked(nonblock=True): events=b.check()
                notify(events)
            except BlockingIOError: pass
            except Exception as e: print(f'Xray quota: {e}',file=sys.stderr,flush=True)
            time.sleep(60)
    if args.cmd=='checkpoint' and args.locked:
        b.checkpoint(); return
    with b.locked():
        if args.cmd=='once': events=b.check()
        elif args.cmd=='checkpoint': b.checkpoint(); return
        elif args.cmd=='settings-status': print(json.dumps(b.opts())); return
        elif args.cmd=='secure-template':
            old=b.config(); new=rotate_stock_anchors(old)
            if new!=old: b.transaction(new,{},strict=True)
            print('Kredensial contoh diputar jika ditemukan; akun terkelola tidak diubah.'); return
        elif args.cmd=='dynamic-status':
            if not b.opts().get('dynamic'): print('OFF — jalankan dynamic-enable saat maintenance'); return
            try: api_blocks_safe(b.config()); api_safe(parse_config(b.config())); b.require_dynamic(); print('ON (konfigurasi; RPC aktual diuji saat transaksi)')
            except (ValueError,RuntimeError,KeyError) as e: print('FALLBACK — '+str(e))
            return
        elif args.cmd=='dynamic-check':
            if not b.opts().get('dynamic'): raise ValueError('API dinamis OFF')
            text=b.config(); api_blocks_safe(text); api_safe(parse_config(text)); b.require_dynamic(); b.verify_stats(text); print('Endpoint StatsService privat merespons'); return
        elif args.cmd=='dynamic-disable':
            opts=b.opts(); opts['dynamic']=False; atomic(b.settings,json.dumps(opts)+'\n'); print('API dinamis OFF (socket privat dipertahankan)'); return
        elif args.cmd=='dynamic-enable':
            print('API dinamis aktif' if b.enable_dynamic() else 'API dinamis sudah aktif'); return
        elif args.cmd=='settings':
            opts=b.opts(); opts[args.kind]=(list(MARK) if args.kind=='quota' else ['vmess','vless','trojan']) if args.value=='on' else []; atomic(b.settings,json.dumps(opts)+'\n'); return
        elif args.cmd=='add': b.add(args.protocol,args.user,args.expiry,args.secret,args.quota,args.ip,args.recover); return
        elif args.cmd=='set-limit': b.set_limit(args.protocol,args.user,args.kind,args.value); return
        elif args.cmd=='renew': b.renew(args.protocol,args.user,args.expected,args.expiry,args.quota,args.ip); return
        elif args.cmd=='unlock': b.unlock(args.protocol,args.user); return
        elif args.cmd in ('delete','lock','trial-delete','trial-delete-manual'):
            u=valid_user(args.user)
            if args.cmd.startswith('trial-delete') and not u.lower().startswith(('trial','tri4l')): raise ValueError('Bukan akun trial')
            if args.cmd=='trial-delete' and not args.expected: raise ValueError('Trial lama tanpa tanggal; gunakan menu hapus trial')
            n=b.remove([(args.protocol,u)],lock=args.cmd=='lock',expected=getattr(args,'expected',None),secret=getattr(args,'secret',None) or None,strict=args.cmd.startswith('trial-delete') or getattr(args,'strict',False))
            if not n and not args.cmd.startswith('trial-delete'): raise ValueError('Akun tidak ditemukan')
            if n and args.cmd in ('delete','lock') and b.opts().get('dynamic') and not getattr(args,'strict',False):
                print('Catatan: penghapusan melalui API tidak menjamin sesi lama langsung terputus.',file=sys.stderr)
            return
        elif args.cmd in ('expire','batch-delete'):
            data=accounts(b.config()); keys=[]; today=dt.date.today().isoformat()
            if args.cmd=='expire': keys=[k for k,v in data.items() if v[0][1]<=today]
            else:
                for line in Path(args.file).read_text().splitlines():
                    parts=line.split(); k=tuple(parts[:2]);
                    if k not in data: continue
                    if args.kind=='expired' and len(parts)==3 and data[k][0][1]==parts[2] and parts[2]<=today: keys.append(k)
                    if args.kind=='trial' and k[1].lower().startswith(('trial','tri4l')): keys.append(k)
            n=b.remove(keys,strict=True)
            if args.cmd=='expire': n+=b.expire_locked(today)
            print(f'Xray: {n} akun dihapus'); return
        elif args.cmd=='list':
            for (p,u),v in accounts(b.config()).items(): print(p,u,v[0][1])
            return
    notify(events)

if __name__=='__main__':
    try: main()
    except (ValueError,RuntimeError,OSError,subprocess.TimeoutExpired,KeyError) as e:
        print(f'KIZARU Xray: {e}',file=sys.stderr); sys.exit(1)
