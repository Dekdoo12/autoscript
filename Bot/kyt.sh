#!/bin/bash
# Explicit bot installation only. Use an isolated Python environment on every OS.
set -e
[[ $EUID -eq 0 ]] || { echo "Jalankan sebagai root."; exit 1; }
if [[ -e /usr/bin/kyt || -e /etc/systemd/system/kyt.service ]]; then
    echo "Bot sudah terpasang. Gunakan menu Update Bot agar data tidak ditimpa."
    exit 1
fi
[[ -x /usr/local/sbin/ssh-sessions ]] || { echo "Update menu autoscript terlebih dahulu."; exit 1; }
REPO="${AUTOSCRIPT_REPO:-$(cat /etc/autoscript-optional/repo 2>/dev/null || true)}"
REPO="${REPO:-https://raw.githubusercontent.com/Dekdoo12/autoscript/main}"; REPO=${REPO%/}
SOURCE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
fetch() {
    if [[ -f "$SOURCE/Bot/$1" ]]; then cp -- "$SOURCE/Bot/$1" "$WORK/$1"
    else wget -q --timeout=30 -O "$WORK/$1" "$REPO/Bot/$1"; fi
}
apt-get update
apt-get install -y python3 python3-venv python3-pip unzip ca-certificates
fetch bot.zip
fetch kyt.zip
unzip -q "$WORK/bot.zip" -d "$WORK"
unzip -q "$WORK/kyt.zip" -d "$WORK"
[[ -d "$WORK/bot" && -f "$WORK/kyt/requirements.txt" ]]
ENV_PATH=/usr/bin/kyt_env/bin/python3
python3 -m venv /usr/bin/kyt_env
"$ENV_PATH" -m pip install -r "$WORK/kyt/requirements.txt"
# Dependencies must install before any existing shared command is replaced.
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "                 ADD BOT PANEL"
echo "Create Bot and Token : @BotFather"
echo "Info ID Telegram     : @MissRose_bot (/info)"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
read -r -p "Input your Bot Token: " bottoken
read -r -p "Input Your ID Telegram: " admin
[[ "$bottoken" =~ ^[0-9]+:[a-zA-Z0-9_-]+$ && "$admin" =~ ^-?[0-9]+$ ]] || { echo "Token atau ID tidak valid."; exit 1; }
domain=$(cat /etc/xray/domain)
NS=$(cat /etc/xray/dns 2>/dev/null || true)
PUB=$(cat /etc/slowdns/server.pub 2>/dev/null || true)
install -d -m 700 /etc/bot
install -d -m 755 /usr/bin/kyt
cp -a "$WORK/kyt/." /usr/bin/kyt/
for file in "$WORK/bot/"*; do
    [[ -f "$file" ]] && install -m 755 "$file" /usr/bin/
done
umask 077
printf 'BOT_TOKEN="%s"\nADMIN="%s"\nDOMAIN="%s"\nPUB="%s"\nHOST="%s"\n' "$bottoken" "$admin" "$domain" "$PUB" "$NS" > /usr/bin/kyt/var.txt
printf '#bot# %s %s\n' "$bottoken" "$admin" > /etc/bot/.bot.db
chmod 600 /usr/bin/kyt/var.txt /etc/bot/.bot.db
cat >/etc/systemd/system/kyt.service <<EOF
[Unit]
Description=Simple kyt - @kyt
After=network.target

[Service]
WorkingDirectory=/usr/bin
ExecStart=$ENV_PATH -m kyt
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
chmod 644 /etc/systemd/system/kyt.service
systemctl daemon-reload
systemctl enable --now kyt.service
sleep 3
if ! systemctl is-active --quiet kyt.service; then
    echo "Bot gagal start. Periksa journalctl -u kyt.service -n 50."
    exit 1
fi
echo "Bot terpasang. Ketik /menu pada bot Anda."
