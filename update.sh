#!/bin/bash
# UPDATE SCRIPT - versi verbose: tiap langkah tampil + lama waktunya
REPO="${AUTOSCRIPT_REPO:-$(cat /etc/autoscript-optional/repo 2>/dev/null)}"
REPO="${REPO:-https://raw.githubusercontent.com/Dekdoo12/autoscript/main}"; REPO=${REPO%/}
SOURCE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
[[ -d "$SOURCE/Optional" ]] || SOURCE=$(cat /etc/autoscript-optional/source 2>/dev/null)
CONFIGURED_SOURCE="$SOURCE"
RELEASE_COMMIT=local
V5_LOCAL_MENU="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/Cdy/menu.zip"
PASS="HeyHeyMauDecryptYaAwokawok"
WGET="wget --timeout=20 --tries=3 -q --show-progress"
WORK=$(mktemp -d) || exit 1
SUM=()
UPDATE_FAILURES=0
T_ALL=$(date +%s)

step() {
    local title="$1" fn="$2" t0 rc dt
    t0=$(date +%s)
    echo -e "\n\033[1;33m[$(date +%H:%M:%S)] ▶ ${title}\033[0m"
    "$fn"; rc=$?
    dt=$(( $(date +%s) - t0 ))
    if [[ $rc -eq 0 ]]; then
        echo -e "\033[1;32m   ✔ OK (${dt}s)\033[0m"
        SUM+=("$(printf '%-44s %5ss  OK' "$title" "$dt")")
    else
        echo -e "\033[1;31m   ✘ GAGAL kode ${rc} (${dt}s)\033[0m"
        SUM+=("$(printf '%-44s %5ss  GAGAL' "$title" "$dt")")
        UPDATE_FAILURES=$((UPDATE_FAILURES+1))
    fi
    return $rc
}

# Prepare one coherent source tree before modifying any live file.
# Remote raw.githubusercontent.com repository references are resolved through Git.
prepare_release() {
    local owner repo ref target actual
    if [[ -n "$SOURCE" && -d "$SOURCE/Optional" ]]; then
        echo '   Menggunakan source lokal yang sudah dikonfigurasi'
    else
        [[ "$REPO" =~ ^https://raw\.githubusercontent\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/([A-Za-z0-9_./-]+)$ ]] || { echo 'URL repo tidak didukung untuk staging Git' >&2; return 1; }
        owner=${BASH_REMATCH[1]}; repo=${BASH_REMATCH[2]}; ref=${BASH_REMATCH[3]}
        [[ $owner != . && $owner != .. && $repo != . && $repo != .. ]] || return 1
        if [[ $ref =~ ^[0-9a-f]{40}$ ]]; then target=$ref
        else
            git check-ref-format "refs/heads/$ref" >/dev/null || return 1
            target="refs/heads/$ref"
        fi
        install -d -m 700 "$WORK/release" || return 1
        git -C "$WORK/release" init -q || return 1
        # No execution of downloaded files until the fetched tree is checked.
        GIT_TERMINAL_PROMPT=0 timeout 120 git -C "$WORK/release" -c transfer.fsckObjects=true fetch -q --depth=1 --no-tags "https://github.com/$owner/$repo.git" "$target" || return 1
        actual=$(git -C "$WORK/release" rev-parse --verify FETCH_HEAD) || return 1
        [[ $actual =~ ^[0-9a-f]{40}$ ]] || return 1
        if [[ $target =~ ^[0-9a-f]{40}$ && $target != "$actual" ]]; then return 1; fi
        git -C "$WORK/release" -c core.hooksPath=/dev/null checkout -q --detach "$actual" || return 1
        SOURCE="$WORK/release"; RELEASE_COMMIT=$actual
        echo "   Commit: $RELEASE_COMMIT"
    fi
    local rel
    for rel in Cdy/menu.zip Cfg/nginx.conf Fls/limit.sh Fls/limit-ip Fls/vmess Fls/vless Fls/trojan Fls/shadowsocks Fls/limitvmess.service Fls/limitvless.service Fls/limittrojan.service Fls/limitshadowsocks.service Fls/vmip.service Fls/vlip.service Fls/trip.service Fls/bbr.sh Fls/log-management.sh Fls/health-management.sh; do
        [[ -f "$SOURCE/$rel" && ! -L "$SOURCE/$rel" && -s "$SOURCE/$rel" ]] || { echo "   Asset tidak valid: $rel" >&2; return 1; }
        case "$rel" in Fls/*.sh|Fls/limit-ip|Fls/vmess|Fls/vless|Fls/trojan|Fls/shadowsocks) bash -n "$SOURCE/$rel" || return 1;; esac
    done
    if [[ ( -e /etc/autoscript-optional/require-release-manifest || -L /etc/autoscript-optional/require-release-manifest ) && ! -s "$SOURCE/release-manifest.json" ]]; then
        echo 'Manifest wajib tetapi tidak tersedia' >&2; return 1
    fi
    # Legacy releases without a manifest remain usable for GitHub rollback,
    # unless an administrator has provisioned an independent trusted hash.
    python3 - "$SOURCE" /etc/autoscript-optional/release-manifest.sha256 <<'PYMANIFEST' || return 1
import hashlib, json, os, re, stat, sys
from pathlib import Path, PurePosixPath
root, pin = map(Path, sys.argv[1:])
manifest = root/'release-manifest.json'
def digest(path):
    h=hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda:f.read(1024*1024),b''): h.update(chunk)
    return h.hexdigest()
def regular(path):
    return path.is_file() and not path.is_symlink()
if pin.exists() or pin.is_symlink():
    st=pin.lstat()
    if not stat.S_ISREG(st.st_mode) or st.st_uid != os.geteuid() or st.st_mode & 0o077:
        raise SystemExit('Manifest pin lokal tidak aman')
    expected=pin.read_text().strip()
    if not re.fullmatch(r'[0-9a-f]{64}',expected) or not regular(manifest) or digest(manifest)!=expected:
        raise SystemExit('Manifest tidak cocok dengan pin lokal')
if not manifest.exists() and not manifest.is_symlink():
    print('   PERINGATAN: release legacy tanpa manifest; validasi Git/syntax saja');sys.exit(0)
if not regular(manifest): raise SystemExit('Manifest bukan file biasa')
def unique_pairs(pairs):
    result={}
    for k,v in pairs:
        if k in result: raise ValueError('Duplicate manifest key')
        result[k]=v
    return result
obj=json.loads(manifest.read_text(),object_pairs_hook=unique_pairs)
files=obj.get('files') if isinstance(obj,dict) else None
if obj.get('schema')!=1 or not isinstance(files,dict) or not files: raise SystemExit('Manifest tidak valid')
# Required executable assets must be included, not merely present in the tree.
required={'v5.sh','update.sh','Bot/bot.zip','Cdy/menu.zip','Cfg/nginx.conf','Fls/limit.sh','Fls/limit-ip','Fls/vmess','Fls/vless','Fls/trojan','Fls/shadowsocks','Fls/bbr.sh','Fls/log-management.sh','Fls/health-management.sh'}
required.update('Fls/'+u+'.service' for u in ('limitvmess','limitvless','limittrojan','limitshadowsocks','vmip','vlip','trip'))
if not required.issubset(files): raise SystemExit('Manifest tidak mencakup asset wajib')
# Every regular file in the staged release must be covered, not merely the
# minimum list. Refuse symlink directories and unlisted executable/assets.
actual=set()
for directory, dirs, names in os.walk(root, followlinks=False):
    directory=Path(directory)
    for d in list(dirs):
        path=directory/d
        if path.is_symlink(): raise SystemExit('Symlink direktori ditolak')
        if directory==root and d=='.git': dirs.remove(d)
    for n in names:
        path=directory/n
        if path==manifest: continue
        if not regular(path): raise SystemExit('Asset bukan file biasa')
        actual.add(path.relative_to(root).as_posix())
if actual != set(files): raise SystemExit('Cakupan manifest tidak sama dengan pohon release')
for name,expected in files.items():
    parts=name.split('/')
    if any(x in ('','.','..','.git') for x in parts) or '\\' in name or name=='release-manifest.json': raise SystemExit('Path manifest tidak aman')
    path=root
    for part in parts:
        path=path/part
        if path.is_symlink(): raise SystemExit('Symlink asset ditolak')
    if not isinstance(expected,str) or not re.fullmatch(r'[0-9a-f]{64}',expected) or not regular(path) or digest(path)!=expected:
        raise SystemExit('Hash asset tidak cocok: '+name)
print('   Manifest SHA256 valid ('+str(len(files))+' file); autentikasi independen hanya bila pin lokal tersedia')
PYMANIFEST
    return 0
}

cek_awal() {
    local n
    n=$(grep -cE '^(###|#&|#!) ' /etc/xray/config.json 2>/dev/null)
    echo "   Akun xray terdaftar : ${n:-0}"
    echo "   Load average        : $(cut -d' ' -f1-3 /proc/loadavg)  (CPU: $(nproc) core)"
    echo "   Disk / bebas        : $(df -h / | awk 'NR==2{print $4}')"
}

stop_limit() {
    systemctl stop limitvmess limitvless limittrojan >/dev/null 2>&1
    echo "   daemon kuota dihentikan sementara (counter xray tetap tersimpan, akan dinyalakan lagi di langkah akhir)"
}

unduh_menu() {
    cd "$WORK" || return 1
    if [[ -n "$SOURCE" && -f "$SOURCE/Cdy/menu.zip" ]]; then
        cp -- "$SOURCE/Cdy/menu.zip" menu.zip || return 1
    elif [[ -f "$V5_LOCAL_MENU" ]]; then
        cp -- "$V5_LOCAL_MENU" menu.zip || return 1
    else
        $WGET -O menu.zip "$REPO/Cdy/menu.zip" || return 1
    fi
    [[ -s menu.zip ]] || { echo "   menu.zip kosong"; return 1; }
    echo "   ukuran menu.zip: $(du -h menu.zip | cut -f1)"
}

ekstrak_menu() {
    cd "$WORK" || return 1
    python3 - menu.zip <<'PYMENUPREFLIGHT' || return 1
import stat, sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    names=set(); total=0
    for item in z.infolist():
        n=item.filename.rstrip('/'); parts=n.split('/'); mode=stat.S_IFMT(item.external_attr>>16)
        if (not parts or parts[0]!='menu' or any(x in ('','.','..') for x in parts) or '\\' in n or any(ord(c)<32 for c in n)
                or n in names or mode not in (0,stat.S_IFREG,stat.S_IFDIR)
                or (item.is_dir() and n not in ('menu','menu/optional-lib'))
                or (not item.is_dir() and not (len(parts)==2 or (len(parts)==3 and parts[1]=='optional-lib')))):
            raise SystemExit('Unsafe menu archive entry')
        names.add(n);total+=item.file_size
        if total>64*1024*1024: raise SystemExit('Menu archive too large')
PYMENUPREFLIGHT
    7z x -y -bd -p"$PASS" menu.zip >/dev/null 2>&1 || { echo "   gagal ekstrak menu.zip (7z)"; return 1; }
    [[ -d menu && -f menu/optional-features && -f menu/optional-lib/common.sh ]] || { echo "   folder menu tidak valid"; return 1; }
    local f first
    while IFS= read -r -d '' f; do
        IFS= read -r first < "$f" || :
        case "$first" in '#!'*bash*|'#!'*/sh*) bash -n "$f" || return 1;; esac
    done < <(find menu -type f -print0)
    echo "   $(ls menu | wc -l) file menu akan diperbarui:"
    ls -1 menu | paste -sd' ' | fold -s -w 76 | sed 's/^/     /'
}

pasang_menu() {
    cd "$WORK" || return 1
    [[ -f menu/optional-features && -f menu/optional-lib/common.sh ]] || { echo "Arsip lama, update dibatalkan"; return 1; }
    install -d -m 755 /usr/local/sbin /usr/local/lib/autoscript-optional || return 1
    # Stage and back up all affected files before replacing any. The backup
    # directory is private and retained for recovery, even if rollback fails.
    python3 - "$WORK/menu" /usr/local/sbin /usr/local/lib/autoscript-optional /var/backups/autoscript-menu <<'PYMENU' || return 1
import os, shutil, stat, sys, tempfile
from pathlib import Path
source, sbin, lib, backup_root = map(Path, sys.argv[1:])
def safe_regular(path):
    mode = path.lstat().st_mode
    if not stat.S_ISREG(mode): raise OSError('not a regular file: '+str(path))
def install(source, dest, mode, owner=None):
    fd, temp = tempfile.mkstemp(prefix='.autoscript-menu-', dir=dest.parent)
    os.close(fd)
    try:
        shutil.copyfile(source,temp)
        if owner is not None: os.chown(temp,*owner)
        os.chmod(temp,mode)
        os.replace(temp,dest)
    finally:
        if os.path.exists(temp): os.unlink(temp)
backup_root.mkdir(mode=0o700,parents=True,exist_ok=True)
if backup_root.is_symlink() or backup_root.stat().st_uid != os.geteuid() or backup_root.stat().st_mode & 0o077:
    raise OSError('unsafe menu backup directory')
backup=Path(tempfile.mkdtemp(prefix='before.',dir=backup_root))
plan=[]; changed=[]
try:
    for base,dest,label in ((source,sbin,'sbin'),(source/'optional-lib',lib,'lib')):
        if base.is_symlink() or dest.is_symlink(): raise OSError('symlink directory')
        for f in sorted(base.iterdir()):
            if base == source and f.name == 'optional-lib': continue
            safe_regular(f)
            target=dest/f.name
            before=None
            if target.exists() or target.is_symlink():
                safe_regular(target)
                st=target.stat(); saved=backup/label/f.name
                saved.parent.mkdir(mode=0o700,exist_ok=True)
                shutil.copyfile(target,saved); os.chmod(saved,0o600)
                before=(saved,stat.S_IMODE(st.st_mode),(st.st_uid,st.st_gid))
            mode=stat.S_IMODE(f.stat().st_mode)
            if label=='sbin': mode |= 0o111
            plan.append((f,target,mode,before))
    for f,target,mode,before in plan:
        install(f,target,mode)
        changed.append((target,before))
except BaseException:
    failed=False
    for target,before in reversed(changed):
        try:
            if before is None: target.unlink()
            else: install(before[0],target,before[1],before[2])
        except OSError: failed=True
    if failed: print('Rollback menu incomplete; backup: '+str(backup),file=sys.stderr)
    raise
print('Backup menu: '+str(backup))
PYMENU
    install -d -m 700 /etc/autoscript-optional || return 1
    printf '%s\n' "$REPO" >/etc/autoscript-optional/repo || return 1
    [[ -z "$CONFIGURED_SOURCE" || ! -d "$CONFIGURED_SOURCE/Optional" ]] || printf '%s\n' "$CONFIGURED_SOURCE" >/etc/autoscript-optional/source
    echo "Menu diperbarui tanpa menginstal fitur opsional."
}
# Existing bot shell helpers only: no bot install, no service activation.
update_bot_helpers() {
    [[ -n "$SOURCE" && -f "$SOURCE/Bot/bot.zip" ]] || { echo 'Bot legacy: source archive unavailable; skipped'; return 0; }
    python3 - "$SOURCE/Bot/bot.zip" /usr/bin /var/backups/autoscript-bot <<'PYBOTUPDATE'
import hashlib, os, stat, shutil, subprocess, sys, tempfile, zipfile
from pathlib import Path
archive, target, backup_root = map(Path, sys.argv[1:])
known = {'bot-lock-vl': ['93210eaa22b60b5898dff1bffbd63d996deee8b35dea8bcb3f2d984cc016fe46', 'cf2131d84b5a44eecd2a48f331d02c41e7cba24f6a7a2f84dbe9fe634c645875'], 'bot-unlock-tr': ['ff1642af8b9f548a377bd502224d913a7df13b8e1a2e6ad0587d815f65d80324', 'ee40f4010ddd93cf115d6c09be8bf656db554a52b640071eb6aaabfb46837975'], 'bot-backup': ['5ac1cd79695e9b73382d43a72deb3d1388543e137dadcaaf48ae8a7aef50d537', '7ef79086125f33365f7856707ef9443930c1007abd95af3b37049626a8e28a8d'], 'bot-lock-vm': ['266308e930b6a1cb12e3ec214621a210b0fdc77f20526c826af7c873a91f5b9e', 'c1591ea9826e18a95fd9975b309233c57fdd89ef3655fb9b24f68bb03624eda9'], 'bot-lock-tr': ['52b1f1e1e63f37310e484323c6ed11f2130ccb725355a7aee29e577f72597b95', '1fc34f332ce97fc443e7a7bdaeec37ed18c031748cf1d184c00f041220e38500'], 'bot-unlock-vl': ['5f3c06a26870ae8df21ae9c5d09dbf3a6c3e33d1814662abe5e5912ba5589998', 'adcad417540fd0a141cb265df569e2e08343f8ae7d42ead827c4fd98d6837ef7'], 'bot-restore': ['29ee3ab50a68c9c5850ac7175fc951ef0cde76317d3a0d591971592e83b62c30', '7fb4ae227fbe3c6726275f9c5172eda97498435198563bd5c6a1a2a57f80c10a'], 'bot-unlock-vm': ['fbb74b2a5c689cbbd80d1360c4a9d337efd5c121121d72da5afa2ad4a33fff4e', '0c878f8cea2745f1b6bbae0bf02bfedaf3d5d4e4e9fc23e1a8ff6c6e6e6fd236']}
def write(path,data,mode,owner):
    fd,tmp=tempfile.mkstemp(prefix='.autoscript-bot-',dir=path.parent)
    try:
        with os.fdopen(fd,'wb') as f:
            os.fchown(f.fileno(),*owner); os.fchmod(f.fileno(),mode); f.write(data); f.flush(); os.fsync(f.fileno())
        os.replace(tmp,path)
    finally:
        if os.path.exists(tmp):os.unlink(tmp)
plan=[]
with zipfile.ZipFile(archive) as z:
    for name, hashes in known.items():
        dst=target/name
        if not dst.exists() and not dst.is_symlink():continue
        st=dst.lstat()
        if not stat.S_ISREG(st.st_mode) or st.st_uid!=os.geteuid() or st.st_mode&0o022:
            print('Bot helper custom/unsafe preserved: '+name); continue
        old=dst.read_bytes(); new=z.read('bot/'+name)
        if hashlib.sha256(old).hexdigest() not in hashes:
            print('Bot helper custom preserved: '+name); continue
        if hashlib.sha256(new).hexdigest() not in hashes: raise SystemExit('Bot helper source version unknown: '+name)
        if old==new:continue
        if subprocess.run(['bash','-n'],input=new,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode:raise SystemExit('Invalid bot helper syntax: '+name)
        plan.append((dst,old,new,stat.S_IMODE(st.st_mode),(st.st_uid,st.st_gid)))
if not plan:sys.exit(0)
backup_root.mkdir(mode=0o700,parents=True,exist_ok=True)
if backup_root.is_symlink() or backup_root.stat().st_uid!=os.geteuid() or backup_root.stat().st_mode&0o077:raise SystemExit('Unsafe bot backup directory')
backup=Path(tempfile.mkdtemp(prefix='before.',dir=backup_root));changed=[]
for dst,old,new,mode,owner in plan:
    write(backup/dst.name,old,0o600,owner)
try:
    for dst,old,new,mode,owner in plan:
        if dst.is_symlink() or dst.read_bytes()!=old:raise OSError('Concurrent bot helper change')
        write(dst,new,mode,owner);changed.append((dst,old,mode,owner))
except BaseException:
    for dst,old,mode,owner in reversed(changed):
        try:write(dst,old,mode,owner)
        except OSError:print('Rollback bot incomplete; see '+str(backup),file=sys.stderr)
    raise
print('Bot helper backup: '+str(backup))
PYBOTUPDATE
}

# If both known stock schedules exist, prefer the admin's menu schedule.
# An absent menu schedule is ambiguous: never remove the sole default on update.
reconcile_reboot_schedule() {
    local daily=/etc/cron.d/daily_reboot chosen=/etc/cron.d/reboot_otomatis backup_dir
    [[ -f "$daily" && ! -L "$daily" && -f "$chosen" && ! -L "$chosen" ]] || return 0
    cmp -s "$daily" <(printf '%s\n' 'SHELL=/bin/sh' 'PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin' '0 3 * * * root /sbin/reboot') || { echo '   Jadwal daily_reboot custom dipertahankan'; return 0; }
    case "$(cat -- "$chosen")" in
        '59 * * * * root /usr/local/bin/reboot_otomatis'|'10 */6 * * * root /usr/local/bin/reboot_otomatis'|'10 */12 * * * root /usr/local/bin/reboot_otomatis'|'0 0 * * * root /usr/local/bin/reboot_otomatis'|'10 0 */7 * * root /usr/local/bin/reboot_otomatis'|'10 0 1 * * root /usr/local/bin/reboot_otomatis') ;;
        *) echo '   Jadwal menu custom dipertahankan'; return 0;;
    esac
    (umask 077; install -d -m 700 /var/backups/autoscript-reboot && backup_dir=$(mktemp -d /var/backups/autoscript-reboot/before.XXXXXX) && cp -a -- "$daily" "$chosen" "$backup_dir/" && rm -f -- "$daily") || return 1
    echo '   Jadwal menu admin dipertahankan; duplikasi default dihapus'
}

update_limit() {
    if [[ -n "$SOURCE" && -f "$SOURCE/Fls/limit.sh" ]]; then cp "$SOURCE/Fls/limit.sh" "$WORK/limit.sh" || return 1
    else $WGET -O "$WORK/limit.sh" "$REPO/Fls/limit.sh" || return 1; fi
    # Reject the old installer which automatically installed Shadowsocks.
    grep -q 'Core quota only' "$WORK/limit.sh" || { echo 'limit.sh versi lama, dilewati'; return 1; }
    AUTOSCRIPT_LIMIT_MODE=update AUTOSCRIPT_REPO="$REPO" AUTOSCRIPT_SOURCE="$SOURCE" bash "$WORK/limit.sh"
}


# Migrate only the four known global buffer directives. Keep the installed
# domain, virtual hosts, optional Shadowsocks locations and custom settings.
# Both stock profiles are accepted so a GitHub template revert is reversible.
update_nginx_buffers() (
    local live=/etc/nginx/nginx.conf backup_root=/var/backups/autoscript-nginx
    local candidate snapshot saved rc=0
    if [[ ! -f "$live" || -L "$live" ]]; then
        echo '   nginx.conf tidak tersedia/berupa symlink; dilewati'; return 0
    fi
    if [[ -n "$SOURCE" && -f "$SOURCE/Cfg/nginx.conf" ]]; then
        cp -- "$SOURCE/Cfg/nginx.conf" "$WORK/nginx-template.conf" || return 1
    else
        $WGET -O "$WORK/nginx-template.conf" "$REPO/Cfg/nginx.conf" || return 1
    fi
    candidate=$(mktemp "${live}.autoscript.XXXXXX") || return 1
    snapshot=$(mktemp "$WORK/nginx-before.XXXXXX") || { rm -f -- "$candidate"; return 1; }
    trap 'rm -f -- "$candidate" "$snapshot"' EXIT
    cp -a -- "$live" "$snapshot" && cp -a -- "$snapshot" "$candidate" || return 1
    python3 - "$WORK/nginx-template.conf" "$snapshot" "$candidate" <<'PYBUFFER' || rc=$?
import re, sys
from pathlib import Path
names = (b'client_header_buffer_size', b'large_client_header_buffers', b'fastcgi_buffer_size', b'fastcgi_buffers')
old = (b'8m', b'8 8m', b'8m', b'8 8m')
new = (b'4k', b'4 32k', b'32k', b'8 32k')
# Accept only one occurrence of each directive on its own line, grouped
# exactly as in the shipped main template. Skip ambiguous/custom profiles.
patterns = [re.compile(rb'(?m)^([ \t]*'+n+rb'[ \t]+)([^;\r\n]+)(;[^\r\n]*)(?=\r?$)') for n in names]
def profile(data):
    matches = [list(p.finditer(data)) for p in patterns]
    if any(len(m) != 1 for m in matches):
        return None, []
    ms = [m[0] for m in matches]
    if any(data[a.end():b.start()] not in (b'\n', b'\r\n') for a,b in zip(ms,ms[1:])):
        return None, []
    # Reject nested or ambiguous blocks: the stock http block is top level.
    # The complete prefix up to the buffer group must match the shipped
    # structural shape (no server/location block before the directives).
    prefix = data[:ms[0].start()]
    # Require the actual http opening and no subsequent block delimiters.
    # Conservative: comments with braces before this group also cause skip.
    opens = list(re.finditer(rb'(?m)^\s*http\s*\{', prefix))
    if len(opens) != 1 or prefix[:opens[0].start()].count(b'{') != prefix[:opens[0].start()].count(b'}'):
        return None, []
    if re.search(rb'[{}]', prefix[opens[0].end():]):
        return None, []
    return tuple(b' '.join(m[2].split()) for m in ms), ms
src, before, out = map(Path, sys.argv[1:])
target, _ = profile(src.read_bytes())
if target not in (old, new):
    sys.exit('Template buffer repo tidak dikenal; tidak mengubah konfigurasi')
data = before.read_bytes()
current, matches = profile(data)
if current not in (old, new):
    sys.exit(10)
if current == target:
    sys.exit(11)
for m, val in reversed(list(zip(matches, target))):
    data = data[:m.start(2)] + val + data[m.end(2):]
out.write_bytes(data)
PYBUFFER
    case $rc in
        10) echo '   Buffer kustom/struktur berbeda; tidak ditimpa'; return 0 ;;
        11) echo '   Buffer sudah sesuai repository'; return 0 ;;
        0) ;;
        *) return 1 ;;
    esac
    nginx -t -c "$candidate" || return 1
    if [[ -L "$live" ]] || ! cmp -s -- "$live" "$snapshot"; then
        echo '   nginx.conf berubah saat update; dibatalkan' >&2; return 1
    fi
    install -d -m 700 "$backup_root" || return 1
    saved=$(mktemp -d "$backup_root/backup.XXXXXX") || return 1
    cp -a -- "$snapshot" "$saved/nginx.conf" || return 1
    cp -a -- "$candidate" "$WORK/nginx-expected.conf" || return 1
    mv -fT -- "$candidate" "$live" || return 1
    # No restart, no Xray action. Never start a deliberately inactive Nginx.
    if systemctl is-active --quiet nginx; then
        if ! systemctl reload nginx; then
            echo '   Reload gagal; memulihkan nginx.conf lama' >&2
            if cmp -s -- "$live" "$WORK/nginx-expected.conf" &&
               cp -a -- "$saved/nginx.conf" "$candidate" &&
               mv -fT -- "$candidate" "$live"; then
                nginx -t && systemctl reload nginx || echo "   Reload pemulihan gagal; backup: $saved" >&2
            else
                echo "   Pemulihan otomatis gagal/konfigurasi berubah; backup: $saved" >&2
            fi
            return 1
        fi
    fi
    echo "   Buffer Nginx diperbarui; backup: $saved"
)

# Existing GitHub update path; update-only mode never runs the fresh BBR installer.
update_kernel_bbr() {
    if [[ -n "$SOURCE" && -f "$SOURCE/Fls/bbr.sh" ]]; then
        cp -- "$SOURCE/Fls/bbr.sh" "$WORK/bbr.sh" || return 1
    else
        $WGET -O "$WORK/bbr.sh" "$REPO/Fls/bbr.sh" || return 1
    fi
    grep -qx '# AUTOSCRIPT ADAPTIVE BBR V1' "$WORK/bbr.sh" || { echo '   bbr.sh legacy; tuning dilewati'; return 1; }
    bash -n "$WORK/bbr.sh" && bash "$WORK/bbr.sh" --update
}

# Existing GitHub update path; no separate updater or service restart.
update_log_management() {
    if [[ -n "$SOURCE" && -f "$SOURCE/Fls/log-management.sh" ]]; then
        cp -- "$SOURCE/Fls/log-management.sh" "$WORK/log-management.sh" || return 1
    else
        $WGET -O "$WORK/log-management.sh" "$REPO/Fls/log-management.sh" || return 1
    fi
    grep -qx '# AUTOSCRIPT LOG MANAGEMENT V1' "$WORK/log-management.sh" || return 1
    bash -n "$WORK/log-management.sh" && bash "$WORK/log-management.sh" --update
}

update_health_management() {
    if [[ -n "$SOURCE" && -f "$SOURCE/Fls/health-management.sh" ]]; then
        cp -- "$SOURCE/Fls/health-management.sh" "$WORK/health-management.sh" || return 1
    else
        $WGET -O "$WORK/health-management.sh" "$REPO/Fls/health-management.sh" || return 1
    fi
    grep -qx '# AUTOSCRIPT SERVICE HEALTH V1' "$WORK/health-management.sh" || return 1
    bash -n "$WORK/health-management.sh" && bash "$WORK/health-management.sh" --update
}

if ! { mkdir -p /run/lock && exec {HEALTH_MAINT_FD}>/run/autoscript-health-maintenance.lock && flock -w 120 "$HEALTH_MAINT_FD"; }; then
    echo 'Health scan/maintenance lock unavailable; update dibatalkan, coba kembali.' >&2
    rm -rf "$WORK"
    exit 1
fi
clear
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e " \e[1;97;101m          UPDATE SCRIPT        \e[0m"
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"

step "Cek kondisi VPS" cek_awal
if step "Siapkan source release" prepare_release && step "Unduh menu.zip" unduh_menu; then
    if step "Ekstrak menu.zip" ekstrak_menu; then
        if step "Perbarui daemon kuota inti" update_limit && step "Pasang menu ke /usr/local/sbin" pasang_menu; then
            step "Perbarui helper bot yang sudah terpasang" update_bot_helpers
            step "Rekonsiliasi jadwal reboot" reconcile_reboot_schedule
            step "Optimasi buffer Nginx" update_nginx_buffers
            step "Optimasi Kernel & BBR" update_kernel_bbr
            step "Optimasi manajemen log" update_log_management
            step "Optimasi health check service" update_health_management
        fi
    fi
else
    echo -e "\033[1;31m   menu lama TIDAK diubah karena unduhan gagal\033[0m"
fi

flock -u "$HEALTH_MAINT_FD"
exec {HEALTH_MAINT_FD}>&-
rm -rf "$WORK"
cd ~ 2>/dev/null
echo -e "\n\033[1;36m━━━━━━━━━━━━━━ RINGKASAN WAKTU ━━━━━━━━━━━━━━\033[0m"
for s in "${SUM[@]}"; do echo "  $s"; done
echo "  Total: $(( $(date +%s) - T_ALL ))s | Load sekarang: $(cut -d' ' -f1-3 /proc/loadavg)"
if (( UPDATE_FAILURES )); then
    UPDATE_RESULT='UPDATE INCOMPLETE - periksa komponen gagal; rollback per komponen'
else
    UPDATE_RESULT='UPDATE COMPLETED - periksa status service'
fi
printf '%s\n' "$UPDATE_RESULT"
# Keep a root-only summary across reboot; never capture command arguments.
if ( umask 077; install -d -m 700 /var/log/autoscript &&
     [[ ! -L /var/log/autoscript ]] &&
     summary=$(mktemp /var/log/autoscript/update-summary.XXXXXX) &&
     { date -Is; printf 'Commit: %s\n' "$RELEASE_COMMIT"; printf 'Status: %s\n' "$UPDATE_RESULT"; printf '%s\n' "${SUM[@]}"; } > "$summary" &&
     mv -fT -- "$summary" /var/log/autoscript/update-summary.log ); then
    echo 'Laporan: /var/log/autoscript/update-summary.log'
else
    echo 'Gagal menyimpan laporan update' >&2
fi
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo ""
read -n 1 -s -r -p "Press [ Enter ] to back on menu"
menu
# Preserve the original menu return flow but never report a failed update as success.
(( UPDATE_FAILURES == 0 ))
