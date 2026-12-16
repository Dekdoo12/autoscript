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
    [[ -f menu/optional-features && -f menu/optional-lib/common.sh && -f menu/ssh-sessions && -f menu/ssh-monitor && -f menu/xray-account ]] || { echo "Arsip lama, update dibatalkan"; return 1; }
    command -v python3 >/dev/null || { echo "python3 diperlukan"; return 1; }
    install -d -m 755 /usr/local/sbin /usr/local/lib/autoscript-optional || return 1
    cp -a menu/optional-lib/. /usr/local/lib/autoscript-optional/ || return 1
    rm -rf menu/optional-lib
    chmod +x menu/* && cp -a menu/. /usr/local/sbin/ || return 1
    install -d -m 700 /etc/autoscript-optional
    printf '%s\n' "$REPO" >/etc/autoscript-optional/repo
    [[ -z "$SOURCE" || ! -d "$SOURCE/Optional" ]] || printf '%s\n' "$SOURCE" >/etc/autoscript-optional/source
    if [[ -d /usr/bin/kyt ]]; then
        if [[ -f /usr/bin/bot-cekssh ]]; then
            printf '#!/bin/bash\nexec /usr/local/sbin/cek-ssh\n' > /usr/bin/bot-cekssh
        fi
        # The menu archive carries the Telegram-specific renderer for existing bots.
        for login_script in bot-cek-login-ssh bot-ceklim bot-lock bot-unlock bot-lock-vm bot-unlock-vm bot-lock-vl bot-unlock-vl bot-lock-tr bot-unlock-tr; do
            if [[ -f "/usr/bin/$login_script" ]]; then
                install -m 755 "/usr/local/sbin/$login_script" "/usr/bin/$login_script" || return 1
            fi
        done
    fi
    echo "Menu diperbarui tanpa menginstal fitur opsional."
}
update_limit() {
    if [[ -n "$SOURCE" && -f "$SOURCE/Fls/limit.sh" ]]; then cp "$SOURCE/Fls/limit.sh" "$WORK/limit.sh" || return 1
    else $WGET -O "$WORK/limit.sh" "$REPO/Fls/limit.sh" || return 1; fi
    # Reject the old installer which automatically installed Shadowsocks.
    grep -q 'Core quota only' "$WORK/limit.sh" || { echo 'limit.sh versi lama, dilewati'; return 1; }
    AUTOSCRIPT_REPO="$REPO" AUTOSCRIPT_SOURCE="$SOURCE" bash "$WORK/limit.sh"
}

netfilter-persistent >/dev/null 2>&1
clear
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e " \e[1;97;101m          UPDATE SCRIPT        \e[0m"
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"

step "Cek kondisi VPS" cek_awal
if step "Unduh menu.zip" unduh_menu; then
    if step "Ekstrak menu.zip" ekstrak_menu; then
        if step "Pasang menu ke /usr/local/sbin" pasang_menu; then
            step "Perbarui daemon kuota inti" update_limit
        fi
    fi
else
    echo -e "\033[1;31m   menu lama TIDAK diubah karena unduhan gagal\033[0m"
fi

rm -rf "$WORK"
cd ~ 2>/dev/null
echo -e "\n\033[1;36m━━━━━━━━━━━━━━ RINGKASAN WAKTU ━━━━━━━━━━━━━━\033[0m"
for s in "${SUM[@]}"; do echo "  $s"; done
echo "  Total: $(( $(date +%s) - T_ALL ))s | Load sekarang: $(cut -d' ' -f1-3 /proc/loadavg)"
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo ""
read -n 1 -s -r -p "Press [ Enter ] to back on menu"
menu
