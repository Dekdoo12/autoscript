#!/bin/bash
# UPDATE SCRIPT - versi verbose: tiap langkah tampil + lama waktunya
REPO="${AUTOSCRIPT_REPO:-$(cat /etc/autoscript-optional/repo 2>/dev/null)}"
REPO="${REPO:-https://raw.githubusercontent.com/Dekdoo12/autoscript/main}"; REPO=${REPO%/}
SOURCE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [[ ${AUTOSCRIPT_UPDATE_LOCAL:-0} != 1 ]]; then SOURCE=;
elif [[ ! -d "$SOURCE/Optional" || ! -d "$SOURCE/Fls" || ! -f "$SOURCE/Cdy/menu.zip" ]]; then echo "Checkout lokal tidak lengkap."; exit 1; fi
PASS="HeyHeyMauDecryptYaAwokawok"
WGET="wget --timeout=20 --tries=3 -q --show-progress"
[[ $EUID == 0 ]] || { echo "Jalankan sebagai root."; exit 1; }
umask 077
command -v flock >/dev/null && command -v python3 >/dev/null || { echo "flock dan python3 diperlukan."; exit 1; }
timeout 8 systemctl show -p Version --value >/dev/null 2>&1 || { echo "systemd tidak dapat diakses; update dibatalkan."; exit 1; }
mkdir -p /run/lock || exit 1
exec 9>/run/lock/autoscript-install.lock
flock -n 9 || { echo "Instalasi/update lain berjalan."; exit 1; }
WORK=$(mktemp -d) || exit 1
declare -a targets units
declare -A present was_active was_enabled
SNAP=0
SUCCESS=0
BOT_SCRIPTS="bot-add-ssh bot-add-vme bot-add-vle bot-add-tro bot-renew-vme bot-renew-vle bot-renew-tro bot-cek-login-ssh bot-ceklim bot-lock bot-unlock bot-lock-vm bot-unlock-vm bot-lock-vl bot-unlock-vl bot-lock-tr bot-unlock-tr bot-del-ssh bot-del-vme bot-del-vle bot-del-tro bot-renew-ssh bot-trial-ssh bot-trial-vme bot-trial-vle bot-trial-tro"
SUM=()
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
    fi
    return $rc
}

cek_service_inti() { /usr/local/sbin/autoscript-check-os --core; }

cek_awal() {
    local n
    n=$(grep -cE '^(###|#&|#!) ' /etc/xray/config.json 2>/dev/null)
    echo "   Akun xray terdaftar : ${n:-0}"
    echo "   Load average        : $(cut -d' ' -f1-3 /proc/loadavg)  (CPU: $(nproc) core)"
    echo "   Disk / bebas        : $(df -h / | awk 'NR==2{print $4}')"
}

unduh_menu() {
    cd "$WORK" || return 1
    if [[ -n "$SOURCE" && -f "$SOURCE/Cdy/menu.zip" ]]; then
        cp -- "$SOURCE/Cdy/menu.zip" menu.zip || return 1
    else
        $WGET -O menu.zip "$REPO/Cdy/menu.zip" || return 1
    fi
    [[ -s menu.zip ]] || { echo "   menu.zip kosong"; return 1; }
    echo "   ukuran menu.zip: $(du -h menu.zip | cut -f1)"
}

check_menu_archive() {
    python3 - "$1" <<'PYARCHIVE'
import stat, sys, zipfile
try:
    with zipfile.ZipFile(sys.argv[1]) as z:
        infos=z.infolist()
        if len(infos)>512 or sum(i.file_size for i in infos)>64*1024*1024:
            raise ValueError("Arsip menu terlalu besar")
        seen=set()
        for i in infos:
            name=i.filename.rstrip('/')
            parts=name.split('/')
            mode=(i.external_attr>>16)&0o170000
            if (not name or chr(92) in name or any(ord(c)<32 or ord(c)==127 for c in name) or
                any(p in ('','.','..') for p in parts) or parts[0]!='menu' or name in seen or
                len(parts)>3 or (len(parts)==3 and parts[1]!='optional-lib') or
                (i.is_dir() and name not in ('menu','menu/optional-lib')) or
                (not i.is_dir() and name in ('menu','menu/optional-lib')) or
                mode not in (0,stat.S_IFDIR if i.is_dir() else stat.S_IFREG) or
                i.file_size>16*1024*1024):
                raise ValueError("Path/jenis entri menu tidak valid")
            seen.add(name)
        required=('menu/menu', 'menu/m-ftr', 'menu/optional-features', 'menu/ssh-sessions', 'menu/ssh-monitor', 'menu/xray-account', 'menu/ssh-account-safe', 'menu/bot-account-patch', 'menu/auto-unlock', 'menu/autoscript_unlock.py', 'menu/xray-log-maintenance', 'menu/xray-proxy-ip', 'menu/autoscript-check-os', 'menu/health-monitor', 'menu/optional-lib/common.sh', 'menu/optional-lib/ss-config.py', 'menu/optional-lib/ss-template.json', 'menu/optional-lib/openvpn.sh', 'menu/optional-lib/noobzvpn.sh', 'menu/optional-lib/slowdns.sh', 'menu/optional-lib/udp-custom.sh', 'menu/optional-lib/udp-mini.sh', 'menu/optional-lib/shadowsocks.sh', 'menu/optional-lib/api.sh')
        files={i.filename:i for i in infos if not i.is_dir()}
        if any(name not in files or files[name].file_size==0 for name in required):
            raise ValueError("Arsip menu tidak lengkap atau file wajib kosong")
        z.setpassword(b"HeyHeyMauDecryptYaAwokawok")
        if z.testzip() is not None: raise ValueError("CRC arsip tidak valid")
except (OSError,ValueError,RuntimeError,NotImplementedError,zipfile.BadZipFile) as e:
    print("Arsip ditolak: "+str(e),file=sys.stderr)
    sys.exit(1)
PYARCHIVE
}

ekstrak_menu() {
    cd "$WORK" || return 1
    check_menu_archive menu.zip || return 1
    if command -v unzip >/dev/null; then
        unzip -oq -P "$PASS" menu.zip || return 1
    elif command -v 7z >/dev/null; then
        7z x -y -bd -p"$PASS" menu.zip >/dev/null || return 1
    elif command -v 7zz >/dev/null; then
        7zz x -y -bd -p"$PASS" menu.zip >/dev/null || return 1
    else
        echo "unzip/7z/7zz diperlukan; tidak ada paket yang diinstal oleh update."
        return 1
    fi
    [[ -d menu ]] || { echo "   folder menu tidak ditemukan"; return 1; }
    echo "   $(ls menu | wc -l) file menu akan diperbarui:"
    ls -1 menu | paste -sd' ' | fold -s -w 76 | sed 's/^/     /'
}

pasang_menu() {
    cd "$WORK" || return 1
    [[ -f menu/optional-features && -f menu/optional-lib/common.sh && -f menu/ssh-sessions && -f menu/ssh-monitor && -f menu/xray-account && -f menu/ssh-account-safe && -f menu/bot-account-patch && -f menu/auto-unlock && -f menu/autoscript_unlock.py && -f menu/xray-log-maintenance && -f menu/autoscript-check-os && -f menu/health-monitor ]] || { echo "Arsip lama, update dibatalkan"; return 1; }
    command -v python3 >/dev/null || { echo "python3 diperlukan"; return 1; }
    install -d -m 755 /usr/local/sbin /usr/local/lib/autoscript-optional || return 1
    cp -a menu/optional-lib/. /usr/local/lib/autoscript-optional/ || return 1
    rm -rf menu/optional-lib
    chmod +x menu/* && cp -a menu/. /usr/local/sbin/ || return 1
    /usr/local/sbin/auto-unlock install || return 1
    if command -v logrotate >/dev/null && [[ $(systemctl show xray.service -p User --value 2>/dev/null) == www-data ]]; then
        /usr/local/sbin/xray-log-maintenance || return 1
    else
        echo "Rotasi Xray lama dipertahankan (logrotate tidak tersedia atau service custom)." >&2
    fi
    install -d -m 700 /etc/autoscript-optional || return 1
    printf '%s\n' "$REPO" >/etc/autoscript-optional/repo || return 1
    if [[ -n "$SOURCE" ]]; then printf '%s\n' "$SOURCE" >/etc/autoscript-optional/source || return 1; else rm -f /etc/autoscript-optional/source || return 1; fi
    if [[ -d /usr/bin/kyt ]]; then
        if [[ -f /usr/bin/bot-cekssh ]]; then
            printf '#!/bin/bash\nexec /usr/local/sbin/cek-ssh\n' > /usr/bin/bot-cekssh
        fi
        # The menu archive carries the Telegram-specific renderer for existing bots.
        for login_script in $BOT_SCRIPTS; do
            if [[ -f "/usr/bin/$login_script" ]]; then
                install -m 755 "/usr/local/sbin/$login_script" "/usr/bin/$login_script" || return 1
            fi
        done
        # Only patch known account callbacks. Do not touch token, backup or bot sessions.
        local bot_changed
        bot_changed=$(/usr/local/sbin/bot-account-patch) || { echo "Callback bot belum diperbarui; cek pesan patch di atas."; return 1; }
        if [[ "$bot_changed" == changed ]] && systemctl is-active --quiet kyt.service; then
            systemctl restart kyt.service || return 1
        fi
    fi
    echo "Menu diperbarui tanpa menginstal fitur opsional."
}
# Download every dependency before touching installed files.
stage_limit() {
    mkdir -p "$WORK/staged/Fls" || return 1
    local f
    for f in limit-ip vmess vless trojan limitvmess.service limitvless.service limittrojan.service vmip.service vlip.service trip.service; do
        if [[ -n "$SOURCE" && -f "$SOURCE/Fls/$f" ]]; then
            cp "$SOURCE/Fls/$f" "$WORK/staged/Fls/$f" || return 1
        else
            $WGET -O "$WORK/staged/Fls/$f" "$REPO/Fls/$f" || return 1
        fi
        [[ -s "$WORK/staged/Fls/$f" ]] || return 1
        sed -i 's/\r$//' "$WORK/staged/Fls/$f" || return 1
        case "$f" in
          *.service) grep -q '^ExecStart=' "$WORK/staged/Fls/$f" || return 1;;
          *) bash -n "$WORK/staged/Fls/$f" || return 1;;
        esac
    done
    for f in vmess vless trojan; do grep -q "quota-check $f" "$WORK/staged/Fls/$f" || return 1; done
}
validate_menu() {
    [[ -f "$WORK/menu/xray-account" && -f "$WORK/menu/ssh-account-safe" && -f "$WORK/menu/xray-proxy-ip" && -f "$WORK/menu/autoscript-check-os" && -f "$WORK/menu/health-monitor" ]] || return 1
    grep -q 'expire-due-trials' "$WORK/menu/xray-account" && grep -q 'expire-due-trials' "$WORK/menu/ssh-account-safe" || return 1
    python3 - "$WORK/menu" <<'PYVALID'
import ast, pathlib, subprocess, sys
root=pathlib.Path(sys.argv[1])
for p in root.rglob('*'):
    if p.is_symlink() or (not p.is_file() and not p.is_dir()):
        raise SystemExit("Arsip berisi target tidak aman")
    if p.is_dir():
        if p != root/'optional-lib': raise SystemExit("Direktori arsip tidak dikenal")
        continue
    if p.parent not in (root,root/'optional-lib'): raise SystemExit("Path arsip tidak valid")
    data=p.read_bytes()
    first=data.splitlines()[0] if data else b''
    if b'python' in first or p.suffix=='.py': ast.parse(data,filename=str(p))
    elif b'bash' in first or first==b'#!/bin/sh' or p.suffix=='.sh':
        subprocess.run(['bash','-n',str(p)],check=True)
PYVALID
}
remember() {
    local path="$1"
    [[ -z "${present[$path]+x}" ]] || return 0
    targets+=("$path")
    if [[ -e "$path" || -L "$path" ]]; then
        [[ ! -d "$path" || -L "$path" ]] || return 1
        mkdir -p "$WORK/previous$(dirname "$path")" || return 1
        cp -a -- "$path" "$WORK/previous$path" || return 1
        present[$path]=1
    else present[$path]=0; fi
}
snapshot() {
    local p f unit
    for p in "$WORK/menu/"*; do
        [[ -f "$p" ]] || continue
        remember "/usr/local/sbin/${p##*/}" || return 1
    done
    for p in "$WORK/menu/optional-lib/"*; do remember "/usr/local/lib/autoscript-optional/${p##*/}" || return 1; done
    for p in /etc/autoscript-optional/{repo,source} /etc/cron.d/{autoscript-auto-unlock,autoscript-xray-log,log.xray,logclean,log.nginx} /etc/autoscript-xray-logrotate.conf /usr/bin/limit-ip; do remember "$p" || return 1; done
    if [[ -d /usr/bin/kyt ]]; then
        for f in $BOT_SCRIPTS bot-cekssh; do
            [[ ! -e "/usr/bin/$f" ]] || remember "/usr/bin/$f" || return 1
        done
        for f in ssh vmess vless trojan; do remember "/usr/bin/kyt/modules/$f.py" || return 1; done
    fi
    for f in vmess vless trojan; do remember "/etc/xray/limit.$f" || return 1; done
    units=(limitvmess limitvless limittrojan vmip vlip trip kyt)
    for unit in "${units[@]}"; do
        if [[ $unit != kyt ]]; then remember "/etc/systemd/system/$unit.service" || return 1; fi
        if systemctl is-active --quiet "$unit"; then was_active[$unit]=1; else was_active[$unit]=0; fi
        was_enabled[$unit]=$(systemctl is-enabled "$unit" 2>/dev/null || true)
    done
    SNAP=1
}
pause_workers() {
    local u
    for u in "${units[@]}"; do
        if [[ ${was_active[$u]} == 1 ]]; then systemctl stop "$u" || return 1; fi
    done
}
install_limit() {
    local f u
    install -d -m 755 /etc/xray || return 1
    mkdir -p /etc/limit/{vmess,vless,trojan} || return 1
    install -m 755 "$WORK/staged/Fls/limit-ip" /usr/bin/limit-ip || return 1
    for f in vmess vless trojan; do install -m 755 "$WORK/staged/Fls/$f" "/etc/xray/limit.$f" || return 1; done
    for u in limitvmess limitvless limittrojan vmip vlip trip; do
        install -m 644 "$WORK/staged/Fls/$u.service" "/etc/systemd/system/$u.service" || return 1
    done
    systemctl daemon-reload || return 1
    for u in limitvmess limitvless limittrojan; do
        if [[ ${present[/etc/systemd/system/$u.service]} == 0 ]]; then systemctl enable "$u" && systemctl start "$u" || return 1; fi
    done
    for u in "${units[@]}"; do
        if [[ ${was_active[$u]} == 1 ]]; then
            systemctl start "$u" && systemctl is-active --quiet "$u" || return 1
        fi
    done
}
rollback() {
    local path u rc=0
    echo "Update gagal; mengembalikan file program sebelumnya..." >&2
    for u in "${units[@]}"; do
        # Only stop units that existed or were deployed by this transaction.
        if systemctl is-active --quiet "$u"; then systemctl stop "$u" || rc=1; fi
        if [[ $u != kyt && ${present[/etc/systemd/system/$u.service]} == 0 ]]; then
            if [[ -e "/etc/systemd/system/$u.service" ]]; then systemctl disable "$u" || rc=1; fi
        fi
    done
    for path in "${targets[@]}"; do
        if [[ ${present[$path]} == 1 ]]; then
            rm -f -- "$path" && cp -a -- "$WORK/previous$path" "$path" || rc=1
        else rm -f -- "$path" || rc=1; fi
    done
    systemctl daemon-reload || rc=1
    for u in "${units[@]}"; do
        if [[ ${was_active[$u]} == 1 ]]; then systemctl start "$u" || rc=1; fi
    done
    return "$rc"
}
cleanup() {
    local rc=$?
    trap - EXIT
    if [[ $SNAP == 1 && $SUCCESS == 0 ]]; then
        if ! rollback; then
            echo "Pemulihan belum lengkap. Salinan file program tersimpan di $WORK" >&2
            exit 1
        fi
    fi
    rm -rf -- "$WORK"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

clear
echo "UPDATE SCRIPT"
# Serialize with auto-unlock/trial tick while swapping programs.
exec 8>/run/lock/autoscript-auto-unlock.lock
flock -w 60 8 || { echo "Scheduler sibuk, coba lagi."; exit 1; }
step "Cek kondisi VPS" cek_awal || exit 1
step "Unduh menu.zip" unduh_menu || exit 1
step "Ekstrak menu.zip" ekstrak_menu || exit 1
step "Validasi arsip menu" validate_menu || exit 1
step "Unduh dan validasi daemon kuota" stage_limit || exit 1
exec 7>/run/lock/autoscript-optional.lock
flock -w 15 7 || { echo "Fitur opsional sedang diproses; coba lagi."; exit 1; }
exec 6>/run/lock/autoscript-ssh-enforcement.lock
flock -w 15 6 || { echo "Enforcement SSH sedang berjalan; coba lagi."; exit 1; }
step "Simpan salinan file program" snapshot || exit 1
step "Jeda worker SSH/Xray bot dan kuota" pause_workers || exit 1
step "Pasang menu ke /usr/local/sbin" pasang_menu || exit 1
step "Perbarui daemon kuota inti" install_limit || exit 1
SUCCESS=1
if ! /usr/local/sbin/ssh-monitor prepare; then
    echo "Update program selesai; migrasi antrean notifikasi akan diperiksa scheduler." >&2
fi
PROXY_OK=1
if ! step "Migrasi sumber IP proxy" /usr/local/sbin/xray-proxy-ip; then
    PROXY_OK=0
    echo "Update program selesai, tetapi migrasi proxy dilewati/gagal. Auto Lock Xray menunggu konfigurasi IP terverifikasi." >&2
fi
HEALTH_OK=1
if ! step "Cek service inti (read-only)" cek_service_inti; then
    HEALTH_OK=0
    echo "Update file berhasil, tetapi ada service inti belum sehat. Jalankan autoscript-check-os." >&2
fi
echo -e "\nRINGKASAN WAKTU"
for s in "${SUM[@]}"; do echo "  $s"; done
if [[ $PROXY_OK == 1 && $HEALTH_OK == 1 ]]; then echo "Update berhasil tanpa instalasi ulang. Total: $(( $(date +%s) - T_ALL ))s"; else echo "Update program berhasil; ada pemeriksaan lanjutan. Cek ringkasan di atas."; fi
cd ~ 2>/dev/null
# Do not propagate menu's later exit status as the update result.
flock -u 6
flock -u 7
flock -u 8
flock -u 9
if [[ -t 0 ]]; then
    read -n 1 -s -r -p "Press [ Enter ] to back on menu" || true
    menu || true
fi
exit 0
