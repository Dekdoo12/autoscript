#!/bin/bash
NS=$(cat /etc/xray/dns 2>/dev/null || echo OFF)
PUB=$(cat /etc/slowdns/server.pub 2>/dev/null || echo OFF)
domain=$(cat /etc/xray/domain)

# Deteksi Sistem Operasi
OS=$(grep -E '^ID=' /etc/os-release | cut -d '=' -f 2 | tr -d '"')
VERSION=$(grep -E '^VERSION_ID=' /etc/os-release | cut -d '=' -f 2 | tr -d '"')
 # Never remove package-manager database or locks.
(cd /opt/kizaru-modules && sha256sum --strict --quiet -c Security/SHA256SUMS) || exit 1
if [[ -e /usr/bin/kyt || -e /usr/bin/kyt_env || -e /etc/systemd/system/kyt.service ]]; then
    echo "Bot sudah terpasang. Jalankan kizaru-bot-sync apply dari terminal." >&2; exit 1
fi
# Fungsi untuk instalasi tanpa virtual environment
install_without_env() {
    echo "Sistem tidak mendukung virtual environment. Melanjutkan instalasi tanpa venv."
cd /etc/systemd/system/
rm -rf kyt.service
cd
cd /usr/bin
rm -rf kyt >/dev/null
rm kyt.* >/dev/null
rm -rf bot >/dev/null
rm bot.* >/dev/null
apt update -y && apt upgrade -y
apt install neofetch -y
apt install -y python3 python3-pip git
cd /usr/bin
if [[ -s /opt/kizaru-modules/Bot/bot.zip ]]; then cp /opt/kizaru-modules/Bot/bot.zip . || return 1; else echo "Arsip bot terverifikasi tidak tersedia" >&2; return 1; fi
unzip -o bot.zip || return 1
chmod +x bot/*
mv bot/* /usr/bin
rm -rf bot.zip
clear
if [[ -s /opt/kizaru-modules/Bot/kyt.zip ]]; then cp /opt/kizaru-modules/Bot/kyt.zip . || return 1; else echo "Arsip bot terverifikasi tidak tersedia" >&2; return 1; fi
unzip -o kyt.zip || return 1
pip3 install -r kyt/requirements.txt
}

# Fungsi untuk instalasi dengan virtual environment
install_with_env() {
    echo "Sistem mendukung virtual environment. Melanjutkan instalasi dengan venv."
    apt update -y && apt upgrade -y
    apt install neofetch -y
    apt install -y python3 python3-pip git unzip python3-full -y
cd /etc/systemd/system/
rm -rf kyt.service
cd
cd /usr/bin
rm -rf kyt >/dev/null
rm kyt.* >/dev/null
rm -rf bot >/dev/null
rm bot.* >/dev/null
    python3 -m venv kyt_env
    source kyt_env/bin/activate
    if [[ -s /opt/kizaru-modules/Bot/bot.zip ]]; then cp /opt/kizaru-modules/Bot/bot.zip . || return 1; else echo "Arsip bot terverifikasi tidak tersedia" >&2; return 1; fi
    unzip -o bot.zip || return 1
    chmod +x bot/*
    mv bot/* /usr/bin
    rm -rf bot.zip
    if [[ -s /opt/kizaru-modules/Bot/kyt.zip ]]; then cp /opt/kizaru-modules/Bot/kyt.zip . || return 1; else echo "Arsip bot terverifikasi tidak tersedia" >&2; return 1; fi
    unzip -o kyt.zip || return 1
    pip install --upgrade pip
    pip install -r kyt/requirements.txt
    deactivate
}

# Logika Deteksi Sistem Operasi
# Logika Deteksi Sistem Operasi
if [[ "$OS" == "debian" && "$VERSION" == "12" ]] || ([[ "$OS" == "ubuntu" ]] && [[ "$VERSION" =~ ^24\. ]]); then
    ENV_PATH="/usr/bin/kyt_env/bin/python3"
    install_with_env || exit 1
else
    ENV_PATH="/usr/bin/python3"
    install_without_env || exit 1
fi


# Melanjutkan sisa skrip (sama untuk semua sistem operasi)
grenbo="\e[92;1m"
NC='\e[0m'

echo ""
figlet SCRIPTUN VIP | lolcat
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e " \e[1;97;101m          ADD BOT PANEL          \e[0m"
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "${grenbo}Tutorial Create Bot and ID Telegram${NC}"
echo -e "${grenbo}[*] Create Bot and Token Bot : @BotFather${NC}"
echo -e "${grenbo}[*] Info ID Telegram : @MissRose_bot , perintah /info${NC}"
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
read -e -p "[*] Input your Bot Token : " bottoken
read -e -p "[*] Input Your ID Telegram :" admin
[[ $bottoken =~ ^[0-9]+:[A-Za-z0-9_-]+$ && $admin =~ ^[0-9]+$ ]] || { echo "Token/ID tidak valid" >&2; exit 1; }
umask 077
echo -e BOT_TOKEN='"'$bottoken'"' >> /usr/bin/kyt/var.txt
echo -e ADMIN='"'$admin'"' >> /usr/bin/kyt/var.txt
echo -e DOMAIN='"'$domain'"' >> /usr/bin/kyt/var.txt
echo -e PUB='"'$PUB'"' >> /usr/bin/kyt/var.txt
echo -e HOST='"'$NS'"' >> /usr/bin/kyt/var.txt
echo -e "#bot# $bottoken $admin" >/etc/bot/.bot.db
clear

cat > /etc/systemd/system/kyt.service << END
[Unit]
Description=Simple kyt - @kyt
After=network.target

[Service]
WorkingDirectory=/usr/bin
ExecStart=$ENV_PATH -m kyt
Restart=always

[Install]
WantedBy=multi-user.target
END

systemctl daemon-reload
systemctl start kyt
systemctl enable kyt
systemctl restart kyt
cd /root
rm -rf kyt.sh
clear
echo "Done"
echo "Your Data Bot"
echo -e "==============================="
echo "Token Bot     : $bottoken"
echo "Admin         : $admin"
echo "Domain        : $domain"
echo -e "==============================="
echo "Setting done"
echo " Installations complete, type /menu on your bot"
