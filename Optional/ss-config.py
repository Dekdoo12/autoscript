#!/usr/bin/env python3
"""Edit only Shadowsocks fragments, preserving the account comment markers in Xray."""
import json, re, sys, os, tempfile
from pathlib import Path

TOKEN = re.compile(r'"(?:\\.|[^"\\])*"|//[^\n]*|\#[^\n]*|/\*[\s\S]*?\*/|[{}\[\],:]')
def tokens(s, start=0):
    return (m for m in TOKEN.finditer(s,start) if not m[0].startswith(('#','//','/*')))
def bounds(s):
    m=re.search(r'"inbounds"\s*:\s*\[',s)
    if not m: raise ValueError('inbounds tidak ditemukan')
    start=m.end(); depth=0; spans=[]; a=None
    for t in tokens(s,start):
        c=t[0]
        if c=='{' and depth==0: a=t.start()
        if c in ('{','['): depth+=1
        elif c in ('}',']'):
            if c==']' and depth==0: return start,t.start(),spans
            depth-=1
            if c=='}' and depth==0:
                if a is None: raise ValueError('inbound invalid')
                spans.append(s[a:t.end()]); a=None
    raise ValueError('inbounds tidak lengkap')
def is_ss(s): return bool(re.search(r'"protocol"\s*:\s*"shadowsocks"',s))
def split_xray(s):
    a,b,parts=bounds(s)
    return s[:a]+'\n'+',\n'.join(p for p in parts if not is_ss(p))+'\n'+s[b:], [p for p in parts if is_ss(p)]
def add_xray(s,parts):
    a,b,old=bounds(s)
    if any(map(is_ss,old)): raise ValueError('Shadowsocks sudah ada')
    return s[:a]+'\n'+',\n'.join(old+parts)+'\n'+s[b:]
def nginx_blocks(s):
    matches=[]
    for m in re.finditer(r'(?m)^\s*location\s+~\s+/ss-(ws|grpc)\s*\{',s):
        d=1
        for t in re.finditer(r'[{}]',s[m.end():]):
            d += 1 if t[0]=='{' else -1
            if d==0:
                end=m.end()+t.end(); matches.append((m.start(),end,m[1],s[m.start():end]));break
        else: raise ValueError('location Nginx tidak lengkap')
    return matches
def split_nginx(s):
    blocks=nginx_blocks(s); parts={k:v for _,_,k,v in blocks}
    for a,b,_,_ in reversed(blocks): s=s[:a]+s[b:]
    return s,parts
def add_nginx(s,parts):
    # Match the core proxy's source variable, including older saved SS locations.
    header='$autoscript_source_ip' if '# AUTOSCRIPT TRUSTED SOURCE V1' in s else '$http_x_forwarded_for'
    parts={k:v.replace('$http_x_forwarded_for',header).replace('$autoscript_source_ip',header) for k,v in parts.items()}
    if nginx_blocks(s): raise ValueError('location Shadowsocks sudah ada')
    for k, anchor in [('ws',r'(?m)^\s*location\s+~\s+/\s*\{'),('grpc',r'(?m)^\s*location\s+~\s+/trojan-grpc\s*\{')]:
        m=re.search(anchor,s)
        if not m or k not in parts: raise ValueError('anchor Nginx tidak ditemukan: '+k)
        s=s[:m.start()]+'\n'+parts[k]+'\n'+s[m.start():]
    return s
def write(p,s):
    p=Path(p); p.parent.mkdir(parents=True,exist_ok=True)
    mode=p.stat().st_mode & 0o777 if p.exists() else 0o600
    fd,t=tempfile.mkstemp(dir=p.parent); os.fchmod(fd,mode)
    with os.fdopen(fd,'w') as f:f.write(s)
    if p.exists(): os.chown(t,p.stat().st_uid,p.stat().st_gid)
    os.replace(t,p)
def main():
    if sys.argv[1]=='merge-restore':
        current,backup=map(Path,sys.argv[2:4]); _,live=split_xray(current.read_text()); core,_=split_xray(backup.read_text()); write(backup,add_xray(core,live) if live else core); return 0
    action,x,n,store=sys.argv[1:5]; x,n,store=map(Path,(x,n,store))
    xs=x.read_text(); stripped,parts=split_xray(xs)
    if action=='present': return 0 if parts else 1
    ns=n.read_text(); clean,loc=split_nginx(ns)
    if action=='strip':
        write(x,stripped);write(n,clean);return 0
    if action=='disable':
        if parts:
            if not loc or set(loc)!= {'ws','grpc'}: raise ValueError('location Shadowsocks tidak lengkap')
            write(store,json.dumps({'inbounds':parts,'nginx':loc}));write(x,stripped);write(n,clean)
        elif not store.exists(): raise ValueError('Shadowsocks tidak terpasang')
        return 0
    if action=='enable':
        if parts:
            if set(loc)!= {'ws','grpc'}: raise ValueError('location Shadowsocks tidak lengkap')
            return 0
        data=json.loads(store.read_text()); newx=add_xray(xs,data['inbounds']); newn=add_nginx(ns,data['nginx']);write(x,newx);write(n,newn);return 0
    raise ValueError(action)
if __name__=='__main__':
    try: sys.exit(main())
    except (OSError, ValueError, KeyError) as e: print('Shadowsocks:',e,file=sys.stderr);sys.exit(2)
