#!/usr/bin/python3
"""Explicit SellVPN module install/migrate. API only; no Xray/SSH restart or customer DB restore."""
import argparse, datetime as dt, getpass, hashlib, http.client, json, os, re, shlex, shutil, stat, subprocess, sys, tempfile, time, zipfile
from pathlib import Path, PurePosixPath

UNIT='apisellvpn.service'
APP='opt/kizaru-sellvpn'
KEY='etc/kizaru-sellvpn/auth.key'
UNIT_PATH='etc/systemd/system/'+UNIT
PATHS=(APP,KEY,UNIT_PATH)
BACKUPS='var/backups/kizaru-sellvpn'
REQUIRED={'api.js','backend.py','legacy-cli.py','reseller_ctl.py'}|{f'{a}_{p}.sh' for a in ('create','renew','delete','trial') for p in ('ssh','vmess','vless','trojan')}
UNIT_TEXT='''[Unit]
Description=KIZARU STORE VPN - API SellVPN
After=network.target
[Service]
Type=simple
User=root
WorkingDirectory=/opt/kizaru-sellvpn
ExecStart=/usr/bin/node /opt/kizaru-sellvpn/api.js
Restart=on-failure
RestartSec=5s
KillMode=mixed
TimeoutStopSec=240s
UMask=0077
[Install]
WantedBy=multi-user.target
'''

def run(*args,check=True,timeout=45):return subprocess.run(args,text=True,capture_output=True,check=check,timeout=timeout)
def digest(p):
    with p.open('rb') as f:
        h=hashlib.sha256()
        for block in iter(lambda:f.read(65536),b''):h.update(block)
    return h.hexdigest()
def ensure_plain(p):
    if p.is_symlink():raise ValueError('Symlink tidak didukung; periksa konfigurasi API lama')
    if p.exists() and not (p.is_file() or p.is_dir()):raise ValueError('Path API bukan file/direktori reguler')

def tree_hash(root):
    result={}
    for p in sorted(root.rglob('*')):
        ensure_plain(p)
        if p.is_file():result[p.relative_to(root).as_posix()]=digest(p)
    return result

def unpack(archive,dest):
    """Single root ZIP, regular files only, no traversal, no duplicates, bounded size."""
    seen=set();root=None;total=0
    with zipfile.ZipFile(archive) as z:
        if len(z.infolist())>100:raise ValueError('Arsip API terlalu banyak file')
        for m in z.infolist():
            p=PurePosixPath(m.filename);mode=m.external_attr>>16
            if p.is_absolute() or '..' in p.parts or '\\' in m.filename or not p.parts or stat.S_IFMT(mode) not in (0,stat.S_IFREG,stat.S_IFDIR) or m.flag_bits&1:raise ValueError('Anggota ZIP API tidak aman')
            if root is None:root=p.parts[0]
            if p.parts[0]!=root:raise ValueError('ZIP API harus satu folder')
            rel=PurePosixPath(*p.parts[1:])
            if str(rel)=='.':
                if not m.is_dir():raise ValueError('Root ZIP tidak valid')
                continue
            if rel in seen:raise ValueError('Anggota ZIP duplikat')
            seen.add(rel);total+=m.file_size
            if total>10*1024*1024:raise ValueError('ZIP API terlalu besar')
            out=dest.joinpath(*rel.parts)
            if m.is_dir():out.mkdir(parents=True,exist_ok=True);continue
            out.parent.mkdir(parents=True,exist_ok=True)
            with z.open(m) as src,out.open('xb') as dst:shutil.copyfileobj(src,dst)
            out.chmod(0o700 if out.suffix=='.sh' else 0o600)
    if not all((dest/n).is_file() for n in REQUIRED):raise ValueError('Paket API bukan source terintegrasi')
    if any(p.name in ('.env','auth.key') for p in dest.rglob('*')):raise ValueError('Paket API tidak boleh memuat kredensial')

class Manager:
    def __init__(self,root=Path('/'),runner=run,health=None):self.root=Path(root);self.run=runner;self.health=health or self.check_health
    def path(self,p):return self.root/p
    def system(self,*args,check=True):return self.run('systemctl',*args,check=check)
    def state(self):
        a=self.system('is-active','--quiet',UNIT,check=False).returncode==0
        state=self.system('is-enabled',UNIT,check=False).stdout.strip()
        if state not in ('enabled','disabled','not-found','static',''):
            raise ValueError('Status unit API khusus/masked; migrasi otomatis ditolak')
        return {'active':a,'enabled':state=='enabled'}
    def check_unit(self):
        drops=self.system('show','-p','DropInPaths','--value',UNIT,check=False).stdout.strip()
        if drops:raise ValueError('Unit API memiliki drop-in custom; migrasi otomatis ditolak')
        for n in PATHS:
            p=self.path(n);ensure_plain(p)
            if p.is_dir():tree_hash(p)
        if self.path(APP).exists() and not self.path(APP).is_dir():raise ValueError('Folder API tidak valid')
        if self.path(KEY).exists() and not self.path(KEY).is_file():raise ValueError('File AUTH_KEY tidak valid')
        if self.path(UNIT_PATH).exists() and not self.path(UNIT_PATH).is_file():raise ValueError('File unit tidak valid')
        for n in ('opt','etc','etc/kizaru-sellvpn','etc/systemd','etc/systemd/system','var','var/backups',BACKUPS):
            ensure_plain(self.path(n))
    def key(self):
        # Prefer running legacy service's key; never emit it or inspect unrelated processes.
        pid=self.system('show','-p','MainPID','--value',UNIT,check=False).stdout.strip()
        old=None
        if pid.isdigit() and int(pid)>1:
            try:
                data=self.path(f'proc/{pid}/environ').read_bytes().split(b'\0')
                vals=[v.split(b'=',1)[1].decode() for v in data if v.startswith(b'AUTH_KEY=')];old=vals[0] if len(vals)==1 else None
            except (OSError,UnicodeError):pass
        if not old:
            env=self.system('show','-p','Environment','--value',UNIT,check=False).stdout.strip()
            try:
                vals=[v.split('=',1)[1] for v in shlex.split(env) if v.startswith('AUTH_KEY=')];old=vals[0] if len(vals)==1 else None
            except ValueError:pass
        p=self.path(KEY)
        saved=p.read_text().rstrip('\r\n') if p.is_file() else None
        if saved and old and saved!=old:raise ValueError('AUTH_KEY aktif dan file lokal berbeda; periksa manual')
        value=old or saved
        if not value:
            if not sys.stdin.isatty():raise ValueError('AUTH_KEY lama tidak ditemukan; jalankan dari terminal dan masukkan key yang sama dengan bot')
            value=getpass.getpass('Masukkan AUTH_KEY yang sama dengan bot reseller (tidak ditampilkan): ')
            if value!=getpass.getpass('Konfirmasi AUTH_KEY: '):raise ValueError('AUTH_KEY tidak cocok')
        if not value or len(value)>4096 or any(ord(c)<32 or ord(c)==127 for c in value):raise ValueError('AUTH_KEY tidak valid')
        return value
    def save(self):
        base=self.path(BACKUPS);base.mkdir(parents=True,exist_ok=True);base.chmod(0o700)
        d=Path(tempfile.mkdtemp(prefix=dt.datetime.now(dt.timezone.utc).strftime('%Y%m%dT%H%M%SZ-'),dir=base));d.chmod(0o700)
        files=d/'files';files.mkdir(mode=0o700);present=[]
        state=self.state()
        for n in PATHS:
            p=self.path(n)
            if p.exists():
                present.append(n);target=files/n;target.parent.mkdir(parents=True,exist_ok=True)
                if p.is_dir():shutil.copytree(p,target)
                else:shutil.copy2(p,target)
        m={'present':present,'state':state,'sha256':tree_hash(files)}
        (d/'manifest.json').write_text(json.dumps(m,sort_keys=True)+'\n');(d/'manifest.json').chmod(0o600)
        (d/'manifest.sha256').write_text(digest(d/'manifest.json')+'\n');(d/'manifest.sha256').chmod(0o600)
        return d
    def verify(self,d):
        if d.parent!=self.path(BACKUPS) or not re.fullmatch(r'\d{8}T\d{6}Z-[A-Za-z0-9_]+',d.name):raise ValueError('ID backup tidak valid')
        ensure_plain(d);ensure_plain(d/'manifest.json');ensure_plain(d/'manifest.sha256');ensure_plain(d/'files')
        if digest(d/'manifest.json')!=(d/'manifest.sha256').read_text().strip():raise ValueError('Manifest backup rusak')
        m=json.loads((d/'manifest.json').read_text());present=m['present'];state=m['state']
        if len(set(present))!=len(present) or not set(present)<=set(PATHS) or set(state)!={'active','enabled'} or any(type(v)!=bool for v in state.values()):raise ValueError('Manifest backup tidak valid')
        if tree_hash(d/'files')!=m['sha256'] or any(not (d/'files'/n).exists() for n in present):raise ValueError('Backup API tidak lengkap/rusak')
        if any(not any(f==n or f.startswith(n+'/') for n in present) for f in m['sha256']):raise ValueError('Path backup di luar cakupan')
        return m
    def stop(self):
        if self.system('is-active','--quiet',UNIT,check=False).returncode==0:self.run('systemctl','stop',UNIT,timeout=260)
        if self.system('is-active','--quiet',UNIT,check=False).returncode==0:raise RuntimeError('API lama belum berhenti')
    def restore(self,d):
        m=self.verify(d);self.stop()
        # Remove enable link for new unit before restoring former unit; no other service touched.
        self.system('disable',UNIT,check=False)
        for n in PATHS:
            p=self.path(n);ensure_plain(p)
            if p.is_dir():shutil.rmtree(p)
            elif p.exists():p.unlink()
            if n in m['present']:
                src=d/'files'/n;p.parent.mkdir(parents=True,exist_ok=True)
                if src.is_dir():shutil.copytree(src,p)
                else:shutil.copy2(src,p)
        self.system('daemon-reload')
        if m['state']['enabled']:self.system('enable',UNIT)
        if m['state']['active']:
            self.system('start',UNIT);self.system('is-active','--quiet',UNIT)
    def check_health(self,key):
        for _ in range(20):
            try:
                c=http.client.HTTPConnection('127.0.0.1',5888,timeout=2)
                try:
                    c.request('GET','/health',headers={'Authorization':'Bearer '+key});r=c.getresponse();data=json.loads(r.read(8192))
                    if r.status==200 and data.get('status')=='success':return
                finally:c.close()
            except (OSError,ValueError,http.client.HTTPException):pass
            time.sleep(.5)
        raise RuntimeError('Health check API gagal')
    def install(self,archive,expected):
        if not re.fullmatch(r'[a-fA-F0-9]{64}',expected) or digest(archive)!=expected.lower():raise ValueError('SHA-256 ZIP API tidak cocok')
        self.check_unit();key=self.key()
        with tempfile.TemporaryDirectory(prefix='sellvpn-') as tmp:
            src=Path(tmp)/'payload';src.mkdir(mode=0o700);unpack(archive,src)
            if not self.path('usr/bin/node').is_file():self.run('apt-get','install','-y','nodejs',timeout=300)
            self.run('/usr/bin/node','--check',str(src/'api.js'))
            for p in src.glob('*.py'):compile(p.read_text(),str(p),'exec')
            # Require the verified shared backend before touching the old API.
            for rel in ('Modules/account-api.py','Modules/bot-ssh.py','Fls/xray-backend.py'):
                if not self.path('opt/kizaru-modules/'+rel).is_file():raise ValueError('Backend autoscript belum terpasang')
            d=self.save();print('Backup API: '+d.name,flush=True)
            try:
                self.stop();app=self.path(APP);app.parent.mkdir(parents=True,exist_ok=True)
                if app.exists():shutil.rmtree(app)
                shutil.copytree(src,app);app.chmod(0o700)
                k=self.path(KEY);k.parent.mkdir(parents=True,exist_ok=True);k.parent.chmod(0o700)
                k.write_text(key+'\n');k.chmod(0o600)
                unit=self.path(UNIT_PATH);unit.parent.mkdir(parents=True,exist_ok=True);unit.write_text(UNIT_TEXT);unit.chmod(0o644)
                self.system('daemon-reload');self.system('enable','--now',UNIT);self.system('is-active','--quiet',UNIT);self.health(key)
            except BaseException:
                try:self.restore(d)
                except Exception:print('Rollback belum lengkap; backup '+d.name,file=sys.stderr);raise
                raise
            print('API SellVPN aktif; port 5888 dan AUTH_KEY dipertahankan.')
    def rollback(self,id):
        self.check_unit();d=self.path(BACKUPS)/id;self.verify(d);current=self.save()
        try:self.restore(d)
        except BaseException:
            try:self.restore(current)
            except Exception:print('Rollback belum lengkap; backup '+current.name,file=sys.stderr);raise
            raise
        print('Rollback API selesai; backup versi sebelumnya: '+current.name)

def main():
    if os.geteuid()!=0:raise ValueError('Jalankan sebagai root')
    p=argparse.ArgumentParser();s=p.add_subparsers(dest='action',required=True);a=s.add_parser('install');a.add_argument('archive');a.add_argument('--sha256',required=True);a=s.add_parser('rollback');a.add_argument('id');s.add_parser('list');args=p.parse_args();m=Manager()
    if args.action=='install':m.install(Path(args.archive),args.sha256)
    elif args.action=='rollback':m.rollback(args.id)
    else:
        for d in sorted(m.path(BACKUPS).glob('*')):
            try:m.verify(d);print(d.name)
            except (ValueError,OSError,KeyError):pass
if __name__=='__main__':
    try:main()
    except (ValueError,RuntimeError,OSError,subprocess.SubprocessError,zipfile.BadZipFile) as e:
        print('API SellVPN: '+(str(e) if isinstance(e,ValueError) else 'operasi gagal; periksa status service dan backup.'),file=sys.stderr);sys.exit(1)
