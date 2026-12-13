#!/bin/bash
# UPDATE SCRIPT - versi verbose: tiap langkah tampil + lama waktunya
REPO="https://raw.githubusercontent.com/Dekdoo12/autoscript/main"
# Stage 4: GitHub entrypoint; standalone invocation fetches the complete release.
V5_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [[ ! -f "$V5_ROOT/v5.sh" || ! -f "$V5_ROOT/update.sh" || ! -s "$V5_ROOT/Modules/deploy.sh" || ! -s "$V5_ROOT/Cdy/menu.zip" || ! -s "$V5_ROOT/Fls/limit.sh" ]]; then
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
            wget --timeout=30 --tries=3 -q --show-progress -O "$V5_FETCH_DIR/source.tar.gz" "$V5_ARCHIVE_URL"
        elif command -v curl >/dev/null 2>&1; then
            curl -fL --connect-timeout 15 --max-time 300 --retry 2 -o "$V5_FETCH_DIR/source.tar.gz" "$V5_ARCHIVE_URL"
        else
            echo "wget atau curl diperlukan." >&2; exit 1
        fi
        mkdir "$V5_FETCH_DIR/source"
        tar -xzf "$V5_FETCH_DIR/source.tar.gz" -C "$V5_FETCH_DIR/source" --strip-components=1 --no-same-owner --no-same-permissions
        for f in v5.sh update.sh Modules/deploy.sh Modules/service-manager Modules/config.py Modules/account-status.sh Cdy/menu.zip Cfg/config.json Cfg/xray.conf Cfg/tun.conf Cfg/slowdns.sh Cfg/m-noobz Fls/limit.sh Fls/limit-ip Fls/vmess Fls/vless Fls/trojan Fls/shadowsocks Fls/udp-mini Fls/udp-mini-1.service Fls/udp-mini-2.service Fls/udp-mini-3.service Fls/limitvmess.service Fls/limitvless.service Fls/limittrojan.service Fls/limitshadowsocks.service Vpn/openvpn Vpn/vpn.zip Bot/kyt.sh Bot/bot.zip Bot/kyt.zip; do
            if [[ ! -s "$V5_FETCH_DIR/source/$f" ]]; then
                echo "Paket GitHub tidak lengkap: $f. Operasi dibatalkan." >&2; exit 1
            fi
        done
        bash -n "$V5_FETCH_DIR/source/update.sh"
        bash "$V5_FETCH_DIR/source/update.sh" "$@"
    )
    exit $?
fi
V5_LOCAL_MENU="$V5_ROOT/Cdy/menu.zip"
PASS="HeyHeyMauDecryptYaAwokawok"
WGET="wget --timeout=20 --tries=3 -q --show-progress"
WORK="/tmp/upd"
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
    systemctl stop limitvmess limitvless limittrojan limitshadowsocks >/dev/null 2>&1
    echo "   daemon kuota dihentikan sementara (counter xray tetap tersimpan, akan dinyalakan lagi di langkah akhir)"
}

unduh_menu() {
    rm -rf "$WORK" && mkdir -p "$WORK" && cd "$WORK" || return 1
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
    [[ -d menu ]] || { echo "   folder menu tidak ditemukan"; return 1; }
    echo "   $(ls menu | wc -l) file menu akan diperbarui:"
    ls -1 menu | paste -sd' ' | fold -s -w 76 | sed 's/^/     /'
}

pasang_menu() {
    cd "$WORK" || return 1
    chmod +x menu/*
    mkdir -p /usr/local/sbin || return 1
    cp -a menu/* /usr/local/sbin/ || return 1
    install -m 755 "$V5_ROOT/Cfg/m-noobz" /usr/local/sbin/m-noobz || return 1
    bash "$V5_ROOT/Modules/deploy.sh" || return 1
    echo "   terpasang di /usr/local/sbin"
}

cek_slowdns() {
    echo "   Status SlowDNS: $(service-manager status slowdns 2>/dev/null || echo UNKNOWN); update tidak memasang atau menyalakan modul."
}

update_limit() {
    bash "$V5_ROOT/Fls/limit.sh"
}

netfilter-persistent >/dev/null 2>&1
clear
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e " \e[1;97;101m          UPDATE SCRIPT        \e[0m"
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"

step "Cek kondisi VPS" cek_awal
step "Hentikan daemon kuota sementara" stop_limit
if step "Unduh menu.zip" unduh_menu; then
    if step "Ekstrak menu.zip" ekstrak_menu; then
        step "Pasang menu ke /usr/local/sbin" pasang_menu
    fi
else
    echo -e "\033[1;31m   menu lama TIDAK diubah karena unduhan gagal\033[0m"
fi
step "Cek status SlowDNS (tanpa instalasi)" cek_slowdns
step "Perbarui daemon kuota & service limit" update_limit

rm -rf "$WORK"
cd ~ 2>/dev/null
echo -e "\n\033[1;36m━━━━━━━━━━━━━━ RINGKASAN WAKTU ━━━━━━━━━━━━━━\033[0m"
for s in "${SUM[@]}"; do echo "  $s"; done
echo "  Total: $(( $(date +%s) - T_ALL ))s | Load sekarang: $(cut -d' ' -f1-3 /proc/loadavg)"
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo ""
read -n 1 -s -r -p "Press [ Enter ] to back on menu"
menu
