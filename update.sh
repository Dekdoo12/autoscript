#!/bin/bash
# UPDATE SCRIPT - versi verbose: tiap langkah tampil + lama waktunya
REPO="${AUTOSCRIPT_REPO:-$(cat /etc/autoscript-optional/repo 2>/dev/null)}"
REPO="${REPO:-https://raw.githubusercontent.com/Dekdoo12/autoscript/main}"; REPO=${REPO%/}
SOURCE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
[[ -d "$SOURCE/Optional" ]] || SOURCE=$(cat /etc/autoscript-optional/source 2>/dev/null)
V5_LOCAL_MENU="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/Cdy/menu.zip"
PASS="HeyHeyMauDecryptYaAwokawok"
WGET="wget --timeout=20 --tries=3 -q --show-progress"
WORK=$(mktemp -d) || exit 1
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
    7z x -y -bd -p"$PASS" menu.zip >/dev/null 2>&1 || { echo "   gagal ekstrak menu.zip (7z)"; return 1; }
    [[ -d menu ]] || { echo "   folder menu tidak ditemukan"; return 1; }
    echo "   $(ls menu | wc -l) file menu akan diperbarui:"
    ls -1 menu | paste -sd' ' | fold -s -w 76 | sed 's/^/     /'
}

pasang_menu() {
    cd "$WORK" || return 1
    [[ -f menu/optional-features && -f menu/optional-lib/common.sh ]] || { echo "Arsip lama, update dibatalkan"; return 1; }
    install -d -m 755 /usr/local/sbin /usr/local/lib/autoscript-optional || return 1
    cp -a menu/optional-lib/. /usr/local/lib/autoscript-optional/ || return 1
    rm -rf menu/optional-lib
    chmod +x menu/* && cp -a menu/. /usr/local/sbin/ || return 1
    install -d -m 700 /etc/autoscript-optional
    printf '%s\n' "$REPO" >/etc/autoscript-optional/repo
    [[ -z "$SOURCE" || ! -d "$SOURCE/Optional" ]] || printf '%s\n' "$SOURCE" >/etc/autoscript-optional/source
    echo "Menu diperbarui tanpa menginstal fitur opsional."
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

netfilter-persistent >/dev/null 2>&1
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
if step "Unduh menu.zip" unduh_menu; then
    if step "Ekstrak menu.zip" ekstrak_menu; then
        if step "Pasang menu ke /usr/local/sbin" pasang_menu; then
            step "Perbarui daemon kuota inti" update_limit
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
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo ""
read -n 1 -s -r -p "Press [ Enter ] to back on menu"
menu
