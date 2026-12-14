#!/bin/bash
# UPDATE SCRIPT - versi verbose: tiap langkah tampil + lama waktunya
REPO="https://raw.githubusercontent.com/Dekdoo12/autoscript/main"
# Stage 4: GitHub entrypoint; standalone invocation fetches the complete release.
V5_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [[ ! -f "$V5_ROOT/v5.sh" || ! -f "$V5_ROOT/update.sh" || ! -s "$V5_ROOT/Modules/deploy.sh" || ! -s "$V5_ROOT/Cdy/menu.zip" || ! -s "$V5_ROOT/Fls/limit.sh" || ! -s "$V5_ROOT/Security/SHA256SUMS" ]]; then
    (
        set -e
        umask 077
        V5_FETCH_DIR=$(mktemp -d /tmp/kizaru-stage4.XXXXXXXX)
        trap 'rm -rf -- "$V5_FETCH_DIR"' EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM
        V5_ARCHIVE_URL="https://github.com/Dekdoo12/autoscript/archive/refs/heads/main.tar.gz"
        echo "Mengunduh paket lengkap KIZARU STORE VPN dari GitHub..."
        if command -v wget >/dev/null 2>&1; then
            wget --https-only --timeout=30 --tries=3 -q --show-progress -O "$V5_FETCH_DIR/source.tar.gz" "$V5_ARCHIVE_URL"
        elif command -v curl >/dev/null 2>&1; then
            curl --proto '=https' --proto-redir '=https' -fL --connect-timeout 15 --max-time 300 --retry 2 -o "$V5_FETCH_DIR/source.tar.gz" "$V5_ARCHIVE_URL"
        else
            echo "wget atau curl diperlukan." >&2; exit 1
        fi
        mkdir "$V5_FETCH_DIR/source"
        python3 - "$V5_FETCH_DIR/source.tar.gz" <<'PYSAFE'
import sys, tarfile, pathlib
with tarfile.open(sys.argv[1], 'r:gz') as t:
    seen=set(); roots=set(); total=0
    for m in t.getmembers():
        p=pathlib.PurePosixPath(m.name)
        if p.is_absolute() or '..' in p.parts or not p.parts or not (m.isdir() or m.isfile()) or p in seen:
            raise SystemExit('Arsip GitHub tidak aman')
        if len(p.parts)==1 and not m.isdir(): raise SystemExit('Invalid archive root')
        seen.add(p); roots.add(p.parts[0]); total+=m.size
    if len(roots)!=1 or total>1024**3: raise SystemExit('Invalid archive size/root')
PYSAFE
        tar -xzf "$V5_FETCH_DIR/source.tar.gz" -C "$V5_FETCH_DIR/source" --strip-components=1 --no-same-owner --no-same-permissions
        for f in v5.sh update.sh Security/SHA256SUMS Security/verify.sh Security/upstream-auto.sh Security/acme.allowed_signers Security/upstream.sha256 Security/backup-manager Security/safe-archive.py Security/legacy-zip.py Modules/install-recovery.py Modules/xray-start.sh Modules/network.py Modules/firewall.sh Modules/resource.py Cfg/nginx.conf Cfg/haproxy.cfg Fls/bbr.sh Modules/deploy.sh Modules/service-manager Modules/config.py Modules/account-status.sh Cdy/menu.zip Cfg/config.json Cfg/xray.conf Cfg/tun.conf Cfg/slowdns.sh Cfg/m-noobz Fls/ssh-sessions.py Fls/ssh-profile.py Fls/ssh-ws-repair Fls/ws Fls/ws.service Fls/limit.sh Fls/xray-backend.py Fls/xray-quota.service Fls/limit-ip Fls/vmess Fls/vless Fls/trojan Fls/shadowsocks Fls/udp-mini Fls/udp-mini-1.service Fls/udp-mini-2.service Fls/udp-mini-3.service Fls/limitvmess.service Fls/limitvless.service Fls/limittrojan.service Fls/limitshadowsocks.service Vpn/openvpn Vpn/vpn.zip Bot/kyt.sh Bot/bot.zip Bot/kyt.zip; do
            if [[ ! -s "$V5_FETCH_DIR/source/$f" ]]; then
                echo "Paket GitHub tidak lengkap: $f. Operasi dibatalkan." >&2; exit 1
            fi
            if [[ $f != Security/SHA256SUMS ]]; then
                awk -v f="$f" '$2==f {n++} END {exit(n!=1)}' "$V5_FETCH_DIR/source/Security/SHA256SUMS" || { echo "Manifest tidak mencakup $f" >&2; exit 1; }
            fi
        done
        (cd "$V5_FETCH_DIR/source" && sha256sum --strict --quiet -c Security/SHA256SUMS)
        bash -n "$V5_FETCH_DIR/source/update.sh"
        # Download workspace remains private; installed service paths use normal distro permissions.
        umask 022
        bash "$V5_FETCH_DIR/source/update.sh" "$@"
    )
    exit $?
fi
# Stage 1: verify release before any system changes.
(cd "$V5_ROOT" && sha256sum --strict --quiet -c Security/SHA256SUMS) || { echo 'Integritas paket gagal.' >&2; exit 1; }
source "$V5_ROOT/Security/verify.sh" || exit 1
[[ $EUID == 0 ]] || { echo 'Jalankan sebagai root.' >&2; exit 1; }
V5_LOCAL_MENU="$V5_ROOT/Cdy/menu.zip"
# This is a selective rollback build, not an automatic downgrade from stage 7/RC1.
if [[ -e /usr/local/sbin/kizaru-account-api || -e /usr/local/sbin/kizaru-bot-sync || -e /usr/local/sbin/kizaru-info ]]; then
    echo 'Tahap 7 sudah terpasang; downgrade otomatis tidak didukung. Gunakan VPS testing bersih atau snapshot pra-tahap-7.' >&2; exit 1
fi
if [[ -e /var/lib/kizaru-install/in-progress && ! -e /var/lib/kizaru-install/complete ]] || [[ ! -s /etc/xray/config.json ]] || ! command -v menu >/dev/null 2>&1; then
    echo 'Instalasi belum lengkap; updater tidak dapat dipakai untuk melanjutkan installer gagal.' >&2; exit 1
fi
PASS="HeyHeyMauDecryptYaAwokawok"
WGET="wget --timeout=20 --tries=3 -q --show-progress"
WORK=$(mktemp -d /tmp/kizaru-update.XXXXXXXX) || exit 1
chmod 700 "$WORK"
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

cek_awal() {
    local n
    n=$(grep -cE '^(###|#&|#!) ' /etc/xray/config.json 2>/dev/null)
    echo "   Akun xray terdaftar : ${n:-0}"
    echo "   Load average        : $(cut -d' ' -f1-3 /proc/loadavg)  (CPU: $(nproc) core)"
    echo "   Disk / bebas        : $(df -h / | awk 'NR==2{print $4}')"
}

stop_limit() {
    local u
    for u in "${units[@]}"; do
        if systemctl is-active --quiet "$u"; then systemctl stop "$u" || return 1; fi
    done
    echo "   daemon kuota dihentikan sementara (counter xray tetap tersimpan, akan dinyalakan lagi di langkah akhir)"
}

unduh_menu() {
    cd "$WORK" || return 1
    if [[ -f "$V5_LOCAL_MENU" ]]; then
        cp -- "$V5_LOCAL_MENU" menu.zip || return 1
    else
        echo "Paket menu tahap 4 tidak ditemukan" >&2; return 1
    fi
    [[ -s menu.zip ]] || { echo "   menu.zip kosong"; return 1; }
    echo "   ukuran menu.zip: $(du -h menu.zip | cut -f1)"
}

ekstrak_menu() {
    cd "$WORK" || return 1
    7z x -y -bd -p"$PASS" menu.zip >/dev/null 2>&1 || { echo "   gagal ekstrak menu.zip (7z)"; return 1; }
    [[ -d menu && ! -L menu ]] || { echo "   folder menu tidak ditemukan"; return 1; }
    if find menu -mindepth 1 -maxdepth 1 ! -type f | grep -q .; then echo "File menu tidak valid" >&2; return 1; fi
    echo "   $(ls menu | wc -l) file menu akan diperbarui:"
    ls -1 menu | paste -sd' ' | fold -s -w 76 | sed 's/^/     /'
}

pasang_menu() {
    cd "$WORK" || return 1
    chmod +x menu/* || return 1
    mkdir -p /usr/local/sbin || return 1
    local f tmp
    bash "$V5_ROOT/Modules/deploy.sh" || return 1
    for f in menu/*; do
        tmp=$(mktemp /usr/local/sbin/.kizaru-update.XXXXXXXX) || return 1
        if ! install -m 755 "$f" "$tmp" || ! mv -fT -- "$tmp" "/usr/local/sbin/${f##*/}"; then rm -f -- "$tmp"; return 1; fi
    done
    install -m 755 "$V5_ROOT/Cfg/m-noobz" /usr/local/sbin/m-noobz || return 1
    echo "   terpasang di /usr/local/sbin"
}

cek_slowdns() {
    echo "   Status SlowDNS: $(service-manager status slowdns 2>/dev/null || echo UNKNOWN); update tidak memasang atau menyalakan modul."
}

update_limit() {
    KIZARU_PREVIOUS_UNITS="$WORK/unit-state" bash "$V5_ROOT/Fls/limit.sh"
}

# No configuration reload or firewall mutation during the update itself.
mkdir -p /run/lock
exec 9>/run/lock/kizaru-modules.lock
flock -n 9 || { echo 'Update/modul lain sedang berjalan.' >&2; rm -rf "$WORK"; exit 1; }
exec 7>/run/lock/kizaru-xray.lock
flock -n 7 || { echo "Perubahan akun Xray sedang berjalan." >&2; rm -rf "$WORK"; exit 1; }
backup_id=; committed=0
units=(limitvmess limitvless limittrojan limitshadowsocks vmip vlip trip ssip xray-quota)
declare -A was_active was_enabled
rollback_update() {
    local rc=$? u failed=0
    trap - EXIT INT TERM
    if [[ -n $backup_id && $committed == 0 ]]; then
        echo "Update gagal: rollback $backup_id" >&2
        for u in "${units[@]}"; do
            if systemctl is-active --quiet "$u"; then systemctl stop "$u" >/dev/null 2>&1 || failed=1; fi
            case ${was_enabled[$u]} in disabled|not-found|'') systemctl disable "$u" >/dev/null 2>&1 || true;; esac
        done
        if ((failed==0)); then bash "$V5_ROOT/Security/backup-manager" restore-update "$backup_id" || failed=1; fi
        if ((failed==0)); then
            systemctl daemon-reload || failed=1
            for u in "${units[@]}"; do
                case ${was_enabled[$u]} in enabled) systemctl enable "$u" || failed=1;; enabled-runtime) systemctl enable --runtime "$u" || failed=1;; disabled|not-found) systemctl disable "$u" >/dev/null 2>&1 || true;; esac
                if [[ ${was_active[$u]} == active ]]; then systemctl start "$u" || failed=1; fi
            done
        fi
        if ((failed)); then echo "ROLLBACK belum lengkap. Gunakan backup $backup_id dan console VPS." >&2; else echo 'Rollback file updater selesai.'; fi
        ((rc != 0)) || rc=1
    fi
    rm -rf -- "$WORK"
    exit "$rc"
}
trap rollback_update EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
clear
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e " \e[1;97;101m          UPDATE SCRIPT        \e[0m"
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
step "Cek kondisi VPS" cek_awal || exit 1
step "Unduh menu.zip" unduh_menu || exit 1
step "Ekstrak menu.zip" ekstrak_menu || exit 1
# Capture only paths this updater writes. Never automatically restore account DBs.
paths=(opt/kizaru-modules usr/local/sbin/m-noobz usr/local/sbin/service-manager usr/local/sbin/kizaru-backup usr/local/sbin/kizaru-ssh-sessions usr/local/sbin/kizaru-ssh-ws-repair usr/local/sbin/kizaru-xray usr/local/sbin/kizaru-network usr/local/sbin/kizaru-firewall usr/local/sbin/kizaru-resource usr/bin/limit-ip etc/xray/.kizaru-quota-settings.json etc/systemd/system/xray-quota.service)
# Only stock profile is eligible; custom/symlink profiles are untouched.
if python3 "$V5_ROOT/Fls/ssh-profile.py" --check; then paths+=(root/.profile); migrate_profile=1; else migrate_profile=0; fi
for f in "$WORK"/menu/*; do paths+=("usr/local/sbin/${f##*/}"); done
for u in "${units[@]}"; do
    case $u in limit*) paths+=("etc/systemd/system/$u.service" "etc/xray/limit.${u#limit}");; esac
    was_active[$u]=$(systemctl is-active "$u" 2>/dev/null || true)
    was_enabled[$u]=$(systemctl is-enabled "$u" 2>/dev/null || true)
    case ${was_enabled[$u]} in enabled|enabled-runtime|disabled|not-found|static|indirect|'') ;; *) echo "Status unit tidak didukung: $u" >&2; exit 1;; esac
done
# Persist pre-update unit state with the backup, not just in process memory.
for u in "${units[@]}"; do printf '%s %s %s\n' "$u" "${was_active[$u]:-unknown}" "${was_enabled[$u]:-not-found}"; done > "$WORK/unit-state"
backup_id=$(KIZARU_UNIT_STATE_FILE="$WORK/unit-state" bash "$V5_ROOT/Security/backup-manager" create update "${paths[@]}") || exit 1
echo "Backup updater: /var/backups/kizaru/$backup_id"
step "Hentikan daemon kuota sementara" stop_limit || exit 1
step "Pasang menu ke /usr/local/sbin" pasang_menu || exit 1
step "Cek status SlowDNS (tanpa instalasi)" cek_slowdns || exit 1
step "Perbarui daemon kuota & service limit" update_limit || exit 1
if ((migrate_profile)); then python3 "$V5_ROOT/Fls/ssh-profile.py" || exit 1; fi
committed=1
rm -rf -- "$WORK"
flock -u 7
flock -u 9
trap - EXIT INT TERM
cd ~ 2>/dev/null
echo -e "\n\033[1;36m━━━━━━━━━━━━━━ RINGKASAN WAKTU ━━━━━━━━━━━━━━\033[0m"
for s in "${SUM[@]}"; do echo "  $s"; done
echo "  Total: $(( $(date +%s) - T_ALL ))s | Load sekarang: $(cut -d' ' -f1-3 /proc/loadavg)"
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo ""
echo "Resource: kizaru-resource plan && kizaru-resource apply (migrasi cron/log eksplisit, tanpa reboot)."
echo "Jaringan: kizaru-network plan (update tidak mengubah jaringan aktif)."
echo "API dinamis: kizaru-xray dynamic-status"
echo "VPS lama: apt-get install -y python3-grpcio && kizaru-xray dynamic-enable (maintenance, satu restart Xray)."
read -n 1 -s -r -p "Press [ Enter ] to back on menu"
menu
