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
exec 9>/run/lock/autoscript-install.lock || exit 1
flock -n 9 || { echo "Instalasi/update lain berjalan."; exit 1; }
if [[ -e /run/autoscript-reboot-requested || -L /run/autoscript-reboot-requested ]]; then
    echo "Reboot sudah dijadwalkan; update dibatalkan."; exit 1
fi
# Keep recovery files private and available even after a reboot.
STATE_DIR=/var/lib/autoscript-update
[[ ! -L "$STATE_DIR" ]] || { echo "Direktori update tidak aman."; exit 1; }
install -d -m 700 "$STATE_DIR" || exit 1
for interrupted in "$STATE_DIR"/txn-*/IN_PROGRESS; do
    [[ ! -e "$interrupted" && ! -L "$interrupted" ]] || { echo "Transaksi lama belum tuntas: ${interrupted%/*}. Periksa salinan program sebelum update baru."; exit 1; }
done
WORK=$(mktemp -d "$STATE_DIR/txn-XXXXXXXX") || exit 1
declare -a targets units plan_paths check_paths
declare -A incoming mode owner skipped paused
declare -A present was_active was_enabled
SNAP=0
MUTATED=0
SUCCESS=0
UNCHANGED=0
CHANGED=0
SUMMARY_PRINTED=0
BOT_SCRIPTS="bot-add-ssh bot-add-vme bot-add-vle bot-add-tro bot-renew-vme bot-renew-vle bot-renew-tro bot-cek-login-ssh bot-ceklim bot-lock bot-unlock bot-lock-vm bot-unlock-vm bot-lock-vl bot-unlock-vl bot-lock-tr bot-unlock-tr bot-del-ssh bot-del-vme bot-del-vle bot-del-tro bot-renew-ssh bot-trial-ssh bot-trial-vme bot-trial-vle bot-trial-tro"
SUM=()
T_ALL=$(date +%s)

step() {
    local title="$1" fn="$2" t0 rc dt
    t0=$(date +%s)
    echo -e "\n\033[1;33m[$(date +%H:%M:%S)] ▶ ${title}\033[0m"
    shift 2
    "$fn" "$@"; rc=$?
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
    check_legacy_reboot
}
check_legacy_reboot() {
    local cron
    for cron in /etc/cron.d/daily_reboot /etc/cron.d/reboot_otomatis; do
        if [[ -L "$cron" || ( -e "$cron" && ! -f "$cron" ) ]]; then
            echo "   Jadwal reboot bukan file biasa; periksa sebelum update."
            return 1
        fi
        if [[ -f "$cron" ]] && grep -Eq '^[[:space:]]*[^#[:space:]].*[[:space:]]root[[:space:]]+(/sbin/reboot|/usr/local/bin/reboot_otomatis)([[:space:]]|$)' "$cron"; then
            echo "   PERINGATAN: jadwal reboot lama tidak memakai lock; nonaktifkan atau pilih ulang Smart Auto Reboot sebelum update."
            return 1
        fi
    done
    return 0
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
        required=('menu/menu', 'menu/boot-recovery', 'menu/autoreboot-run', 'menu/fixxray.sh', 'menu/m-ftr', 'menu/optional-features', 'menu/ssh-sessions', 'menu/ssh-monitor', 'menu/xray-account', 'menu/ssh-account-safe', 'menu/bot-account-patch', 'menu/auto-unlock', 'menu/autoscript_unlock.py', 'menu/xray-log-maintenance', 'menu/xray-proxy-ip', 'menu/autoscript-check-os', 'menu/health-monitor', 'menu/optional-lib/common.sh', 'menu/optional-lib/ss-config.py', 'menu/optional-lib/ss-template.json', 'menu/optional-lib/openvpn.sh', 'menu/optional-lib/noobzvpn.sh', 'menu/optional-lib/slowdns.sh', 'menu/optional-lib/udp-custom.sh', 'menu/optional-lib/udp-mini.sh', 'menu/optional-lib/shadowsocks.sh', 'menu/optional-lib/api.sh')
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
    echo "   $(find menu -maxdepth 1 -type f | wc -l) kandidat menu, akan dibandingkan dengan file VPS."
}

# Compare bytes and permissions; replace only changed program files.
plan_file() {
    local src="$1" dest="$2" perm="$3" identity="${4:-0:0}"
    [[ -f "$src" && ! -L "$src" ]] || return 1
    [[ ! -L "$dest" && ( ! -e "$dest" || -f "$dest" ) ]] || { echo "Target program bukan file biasa: $dest"; return 1; }
    check_paths+=("$dest"); incoming[$dest]="$src"; mode[$dest]="$perm"; owner[$dest]="$identity"
    if [[ -f "$dest" ]] && cmp -s -- "$src" "$dest" &&
       [[ $(stat -c '%a:%u:%g' "$dest") == "$perm:$identity" ]]; then
        ((UNCHANGED+=1)); return 0
    fi
    plan_paths+=("$dest")
    ((CHANGED+=1))
}
atomic_install() {
    local src="$1" dest="$2" perm="$3" identity="${4:-0:0}" tmp
    tmp=$(mktemp "$(dirname "$dest")/.autoscript-update-XXXXXXXX") || return 1
    if ! install -o "${identity%:*}" -g "${identity#*:}" -m "$perm" -- "$src" "$tmp" ||
       ! mv -fT -- "$tmp" "$dest"; then
        rm -f -- "$tmp"; return 1
    fi
}
apply_programs() {
    local path
    for path in "${plan_paths[@]}"; do
        atomic_install "${incoming[$path]}" "$path" "${mode[$path]}" "${owner[$path]}" || return 1
    done
}
verify_programs() {
    local path
    for path in "${check_paths[@]}"; do
        [[ -f "$path" && ! -L "$path" ]] &&
        cmp -s -- "${incoming[$path]}" "$path" &&
        [[ $(stat -c '%a:%u:%g' "$path") == "${mode[$path]}:${owner[$path]}" ]] || {
            echo "Verifikasi program gagal: $path"; return 1;
        }
    done
}
plan_programs() {
    local p f u perm enabled
    for p in /usr/local/sbin /usr/local/lib/autoscript-optional /etc/xray /etc/autoscript-optional; do
        [[ ! -L "$p" && ( ! -e "$p" || -d "$p" ) ]] || { echo "Direktori program tidak aman: $p"; return 1; }
    done
    for p in "$WORK/menu/"*; do
        [[ -f "$p" ]] || continue
        p="${p%/}"
        plan_file "$p" "/usr/local/sbin/${p##*/}" 755 || return 1
    done
    for p in "$WORK/menu/optional-lib/"*; do
        perm=$(stat -c %a "$p") || return 1
        plan_file "$p" "/usr/local/lib/autoscript-optional/${p##*/}" "$perm" || return 1
    done
    plan_file "$WORK/staged/Fls/limit-ip" /usr/bin/limit-ip 755 || return 1
    for f in vmess vless trojan; do
        plan_file "$WORK/staged/Fls/$f" "/etc/xray/limit.$f" 755 || return 1
    done
    for u in limitvmess limitvless limittrojan vmip vlip trip; do
        enabled=$(systemctl is-enabled "$u" 2>/dev/null || true)
        if [[ $enabled == masked* ]]; then
            skipped[$u]=1
            echo "   $u: masked oleh admin, unit dipertahankan."
            continue
        fi
        plan_file "$WORK/staged/Fls/$u.service" "/etc/systemd/system/$u.service" 644 || return 1
    done
    if [[ -d /usr/bin/kyt ]]; then
        mkdir -p "$WORK/bot-modules" || return 1
        for f in ssh vmess vless trojan; do
            p="/usr/bin/kyt/modules/$f.py"
            [[ -f "$p" && ! -L "$p" ]] || return 1
            cp -a -- "$p" "$WORK/bot-modules/" || return 1
        done
        # Validate all callbacks on staging copies, before any live worker stops.
        python3 "$WORK/menu/bot-account-patch" "$WORK/bot-modules" || return 1
        for f in ssh vmess vless trojan; do
            p="/usr/bin/kyt/modules/$f.py"
            perm=$(stat -c %a "$p") || return 1
            plan_file "$WORK/bot-modules/$f.py" "$p" "$perm" "$(stat -c %u:%g "$p")" || return 1
        done
        if [[ -f /usr/bin/bot-cekssh ]]; then
            printf '#!/bin/bash\nexec /usr/local/sbin/cek-ssh\n' > "$WORK/bot-cekssh" || return 1
            plan_file "$WORK/bot-cekssh" /usr/bin/bot-cekssh 755 || return 1
        fi
        for f in $BOT_SCRIPTS; do
            if [[ -f "/usr/bin/$f" ]]; then
                plan_file "$WORK/menu/$f" "/usr/bin/$f" 755 || return 1
            fi
        done
    fi
    echo "   Program berubah: $CHANGED | Sama: $UNCHANGED | Unit masked: ${#skipped[@]}"
    for p in "${plan_paths[@]}"; do echo "   + $p"; done
}
pasang_menu() {
    # Retain the archive compatibility marker used by older optional-update launchers.
    [[ -f "$WORK/menu/optional-features" ]] || { echo "Arsip lama, update dibatalkan"; return 1; }
    install -d -m 755 /usr/local/sbin /usr/local/lib/autoscript-optional /etc/xray || return 1
    mkdir -p /etc/limit/{vmess,vless,trojan} || return 1
    MUTATED=1
    apply_programs || return 1
    /usr/local/sbin/auto-unlock install || return 1
    if command -v logrotate >/dev/null && [[ $(systemctl show xray.service -p User --value 2>/dev/null) == www-data ]]; then
        /usr/local/sbin/xray-log-maintenance || return 1
    else
        echo "Rotasi Xray lama dipertahankan (logrotate tidak tersedia atau service custom)." >&2
    fi
    install -d -m 700 /etc/autoscript-optional || return 1
    printf '%s\n' "$REPO" >/etc/autoscript-optional/repo || return 1
    if [[ -n "$SOURCE" ]]; then printf '%s\n' "$SOURCE" >/etc/autoscript-optional/source || return 1; else rm -f /etc/autoscript-optional/source || return 1; fi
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
    local p u f need_quota=0 need_bot=0
    for p in "${plan_paths[@]}"; do
        remember "$p" || return 1
        case "$p" in
            /etc/xray/limit.*|/usr/bin/limit-ip|/etc/systemd/system/*.service|/usr/local/sbin/xray-account|/usr/local/sbin/autoscript_unlock.py|/usr/local/sbin/ssh-monitor) need_quota=1;;
        esac
        case "$p" in
            /usr/bin/kyt/modules/*|/usr/bin/bot-*|/usr/local/sbin/bot-*|/usr/local/sbin/ssh-account-safe|/usr/local/sbin/xray-account|/usr/local/sbin/autoscript_unlock.py) need_bot=1;;
        esac
    done
    for p in /etc/autoscript-optional/{repo,source} /etc/cron.d/{autoscript-auto-unlock,autoscript-xray-log,log.xray,logclean,log.nginx} /etc/autoscript-xray-logrotate.conf; do
        [[ ! -L "$p" ]] || { echo "Konfigurasi program symlink: $p"; return 1; }
        remember "$p" || return 1
    done
    # A change in an account helper can affect callbacks in flight.
    if (( need_quota )); then units+=(limitvmess limitvless limittrojan vmip vlip trip); fi
    if (( need_quota || need_bot )); then units+=(kyt); fi
    for u in "${units[@]}"; do
        if systemctl is-active --quiet "$u"; then was_active[$u]=1; else was_active[$u]=0; fi
        was_enabled[$u]=$(systemctl is-enabled "$u" 2>/dev/null || true)
    done
    for p in /var/log/xray/access.log /var/log/xray/error.log; do
        if [[ -f "$p" && ! -L "$p" ]]; then stat -c '%a %u %g %n' "$p" || return 1; fi
    done >"$WORK/log-metadata.txt" || return 1
    # Persistent recovery inventory; contains program paths and service states, not account data.
    for p in "${targets[@]}"; do printf '%s\t%s\n' "${present[$p]}" "$p"; done >"$WORK/files.tsv" || return 1
    for u in "${units[@]}"; do printf '%s\t%s\t%s\n' "$u" "${was_active[$u]}" "${was_enabled[$u]}"; done >"$WORK/services.tsv" || return 1
    touch "$WORK/IN_PROGRESS" || return 1
    SNAP=1
    sync -f "$WORK" || return 1
}
pause_workers() {
    local u
    for u in "${units[@]}"; do
        if [[ ${was_active[$u]} == 1 ]]; then
            paused[$u]=1
            systemctl stop "$u" || return 1
        fi
    done
    echo "   Worker yang dijeda: ${#paused[@]}"
}
install_limit() {
    local u need_reload=0
    local path
    for path in "${plan_paths[@]}"; do
        [[ $path == /etc/systemd/system/*.service ]] && need_reload=1
    done
    if (( need_reload )); then systemctl daemon-reload || return 1; fi
    for u in limitvmess limitvless limittrojan; do
        # Only newly provisioned units are enabled; existing OFF/disabled/masked states survive.
        if [[ ${present[/etc/systemd/system/$u.service]:-1} == 0 && -z "${skipped[$u]+x}" && ( -z "${was_enabled[$u]}" || ${was_enabled[$u]} == not-found ) ]]; then
            systemctl enable "$u" && systemctl start "$u" && systemctl is-active --quiet "$u" || return 1
        fi
    done
    for u in "${units[@]}"; do
        if [[ ${was_active[$u]} == 1 ]]; then
            systemctl start "$u" && systemctl is-active --quiet "$u" || return 1
        fi
    done
    for u in "${units[@]}"; do
        [[ ${present[/etc/systemd/system/$u.service]:-1} == 0 && $u == limit* && ( -z "${was_enabled[$u]}" || ${was_enabled[$u]} == not-found ) ]] && continue
        if [[ ${was_active[$u]} == 0 ]] && systemctl is-active --quiet "$u"; then echo "Worker $u sebelumnya OFF tetapi aktif."; return 1; fi
        [[ $(systemctl is-enabled "$u" 2>/dev/null || true) == "${was_enabled[$u]}" ]] || { echo "Status enable $u berubah."; return 1; }
    done
}
rollback() {
    local path u tmp rc=0
    echo "Update gagal; mengembalikan file program sebelumnya..." >&2
    if [[ ${MUTATED:-1} == 0 ]]; then
        # A preflight/worker-stop failure has not changed installed files.
        # Resume only workers whose stop was attempted, never rewrite healthy files.
        for u in "${!paused[@]}"; do
            systemctl start "$u" && systemctl is-active --quiet "$u" || rc=1
        done
        return "$rc"
    fi
    for u in "${units[@]}"; do
        # Only stop units that existed or were deployed by this transaction.
        if systemctl is-active --quiet "$u"; then systemctl stop "$u" || rc=1; fi
        if [[ $u != kyt && ${present[/etc/systemd/system/$u.service]:-1} == 0 && ( -z "${was_enabled[$u]}" || ${was_enabled[$u]} == not-found ) ]]; then
            if [[ -e "/etc/systemd/system/$u.service" ]]; then systemctl disable "$u" || rc=1; fi
        fi
    done
    for path in "${targets[@]}"; do
        if [[ ${present[$path]} == 1 ]]; then
            tmp=$(mktemp "$(dirname "$path")/.autoscript-rollback-XXXXXXXX") || { rc=1; continue; }
            rm -f -- "$tmp" || { rc=1; continue; }
            if ! cp -a -- "$WORK/previous$path" "$tmp" || ! mv -fT -- "$tmp" "$path"; then
                rm -f -- "$tmp"; rc=1
            fi
        else rm -f -- "$path" || rc=1; fi
    done
    if [[ -f "$WORK/log-metadata.txt" ]]; then
        local perm uid gid
        while read -r perm uid gid path; do
            if [[ -f "$path" && ! -L "$path" ]]; then
                chown "$uid:$gid" "$path" && chmod "$perm" "$path" || rc=1
            fi
        done < "$WORK/log-metadata.txt"
    fi
    if (( ${#units[@]} )); then systemctl daemon-reload || rc=1; fi
    for u in "${units[@]}"; do
        if [[ ${was_active[$u]} == 1 ]]; then systemctl start "$u" && systemctl is-active --quiet "$u" || rc=1; fi
    done
    return "$rc"
}
cleanup() {
    local rc=$?
    trap - EXIT
    if [[ $SNAP == 1 && $SUCCESS == 0 ]]; then
        if ! rollback; then
            echo "Pemulihan belum lengkap. Salinan file program tersimpan di $WORK" >&2
            touch "$WORK/IN_PROGRESS" || true
            print_summary
            exit 1
        fi
    fi
    if (( rc != 0 )); then
        print_summary
        if [[ $SNAP == 1 ]]; then echo "Update gagal; rollback file program selesai."; else echo "Update dibatalkan sebelum pemasangan."; fi
    fi
    rm -rf -- "$WORK"
    exit "$rc"
}
print_summary() {
    [[ $SUMMARY_PRINTED == 0 ]] || return 0
    SUMMARY_PRINTED=1
    local report
    report=$(mktemp /var/log/autoscript-update.XXXXXXXX.log) || report=
    {
        echo -e "\nRINGKASAN WAKTU"
        for s in "${SUM[@]}"; do echo "  $s"; done
        echo "Program kandidat: berubah $CHANGED | sama $UNCHANGED | unit masked ${#skipped[@]}"
    } | if [[ -n "$report" ]]; then tee "$report"; else cat; fi
    [[ -z "$report" ]] || echo "Ringkasan tersimpan: $report"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

clear
echo "UPDATE SCRIPT"
step "Cek kondisi VPS" cek_awal || exit 1
step "Unduh menu.zip" unduh_menu || exit 1
step "Ekstrak menu.zip" ekstrak_menu || exit 1
step "Validasi arsip menu" validate_menu || exit 1
step "Unduh dan validasi daemon kuota" stage_limit || exit 1
# Download and validate before blocking the scheduler.
exec 8>/run/lock/autoscript-auto-unlock.lock
flock -w 60 8 || { echo "Scheduler sibuk, coba lagi."; exit 1; }
exec 7>/run/lock/autoscript-optional.lock
flock -w 15 7 || { echo "Fitur opsional sedang diproses; coba lagi."; exit 1; }
exec 6>/run/lock/autoscript-ssh-enforcement.lock
flock -w 15 6 || { echo "Enforcement SSH sedang berjalan; coba lagi."; exit 1; }
exec 3>/run/lock/autoscript-reboot.lock || exit 1
flock -w 15 3 || { echo "Jadwal reboot sedang diubah; coba lagi."; exit 1; }
check_legacy_reboot || exit 1
lock_account_dir() {
    local p="$1"
    [[ ! -L "$p" ]] || return 1
    if [[ ! -d "$p" ]]; then mkdir -m 700 "$p" || return 1; fi
    [[ $(stat -c '%u:%a' "$p") == 0:700 ]] || return 1
}
lock_account_dir /run/autoscript-xray-account && lock_account_dir /run/autoscript-ssh-monitor || { echo "Direktori lock akun tidak aman."; exit 1; }
[[ ! -L /run/autoscript-xray-account/config.lock && ! -L /run/autoscript-ssh-monitor/account.lock ]] || exit 1
exec 5<>/run/autoscript-xray-account/config.lock
flock -w 20 5 || { echo "Transaksi akun Xray sedang berjalan."; exit 1; }
exec 4<>/run/autoscript-ssh-monitor/account.lock
flock -w 20 4 || { echo "Transaksi akun SSH sedang berjalan."; exit 1; }
step "Bandingkan program dan siapkan patch bot" plan_programs || exit 1
step "Simpan salinan file program" snapshot || exit 1
step "Jeda worker SSH/Xray bot dan kuota" pause_workers || exit 1
step "Pasang menu ke /usr/local/sbin" pasang_menu || exit 1
step "Verifikasi file program terpasang" verify_programs || exit 1
step "Perbarui daemon kuota inti" install_limit || exit 1
# Persist program writes before removing the recovery marker.
sync -f /etc || exit 1
if (( CHANGED )); then sync -f /usr/local/sbin && sync -f /usr/bin || exit 1; fi
rm -f "$WORK/IN_PROGRESS" || exit 1
SUCCESS=1
flock -u 4
flock -u 5
NOTIF_OK=1
if ! step "Siapkan antrean notifikasi" /usr/local/sbin/ssh-monitor prepare; then
    NOTIF_OK=0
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
print_summary
if [[ $PROXY_OK == 1 && $HEALTH_OK == 1 && $NOTIF_OK == 1 && ${#skipped[@]} == 0 ]]; then echo "Update berhasil tanpa instalasi ulang. Total: $(( $(date +%s) - T_ALL ))s"; else echo "Update program berhasil; ada pemeriksaan lanjutan atau unit masked dipertahankan. Cek ringkasan di atas."; fi
cd ~ 2>/dev/null
# Do not propagate menu's later exit status as the update result.
flock -u 3
flock -u 6
flock -u 7
flock -u 8
flock -u 9
exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&-
if [[ -t 0 ]]; then
    read -n 1 -s -r -p "Press [ Enter ] to back on menu" || true
    menu || true
fi
exit 0
