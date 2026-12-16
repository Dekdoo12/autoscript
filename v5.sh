#!/bin/bash
export DEBIAN_FRONTEND=noninteractive
if [[ $EUID -ne 0 ]]; then echo "Jalankan sebagai root."; exit 1; fi
if [[ $(uname -m) != x86_64 ]]; then echo "Arsitektur yang didukung: x86_64."; exit 1; fi
[[ -r /etc/os-release ]] || { echo "Identitas OS tidak tersedia."; exit 1; }
. /etc/os-release
case "$ID:${VERSION_ID:-}" in
    ubuntu:20.04|ubuntu:22.04|ubuntu:24.04|debian:11|debian:12|debian:13) ;;
    ubuntu:*|debian:*) echo "Peringatan: $PRETTY_NAME di luar target kompatibilitas." ;;
    *) echo "Hanya Debian dan Ubuntu didukung."; exit 1 ;;
esac
# Check systemd before touching packages, firewall or accounts. Degraded is allowed.
command -v systemctl >/dev/null && timeout 8 systemctl show -p Version --value >/dev/null 2>&1 || { echo "systemd tidak dapat diakses. Gunakan VPS dengan systemd aktif."; exit 1; }
if [[ $(systemd-detect-virt 2>/dev/null) == openvz ]]; then echo "OpenVZ tidak didukung."; exit 1; fi
command -v flock >/dev/null || { echo "util-linux/flock diperlukan."; exit 1; }
mkdir -p /run/lock || exit 1
# Refuse destructive reinstall before changing any system settings or packages.
exec 9>/run/lock/autoscript-install.lock
flock -n 9 || { echo "Instalasi lain sedang berjalan."; exit 1; }
for existing in /etc/autoscript-optional/repo /etc/xray/config.json /etc/xray/.lock.db /etc/ssh/.ssh.db /etc/vmess/.vmess.db /etc/vless/.vless.db /etc/trojan/.trojan.db /etc/bot/.bot.db /usr/local/sbin/optional-features; do
    if [[ -e "$existing" || -L "$existing" ]]; then
        echo "Instalasi lama terdeteksi ($existing). Data tidak diubah. Gunakan UPDATE SCRIPT di README.md." >&2
        exit 1
    fi
done
[[ ! -w /proc/sys/net/ipv6/conf/all/disable_ipv6 ]] || echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6
# Bootstrap package manager and basic dependencies
dpkg --configure -a || exit 1
apt-get -f install -y || exit 1
apt-get update || exit 1
apt-get install -y ca-certificates wget curl jq at screen ruby python3 util-linux iproute2 procps unzip || exit 1
update-ca-certificates
# Optional cosmetic package; installer must continue if unavailable
apt-get install -y wondershaper lolcat >/dev/null 2>&1 || true
gem install lolcat >/dev/null 2>&1 || true
Green="\e[92;1m"
RED="\033[1;31m"
YELLOW="\033[33m"
BLUE="\033[36m"
FONT="\033[0m"
GREENBG="\033[42;37m"
REDBG="\033[41;37m"
OK="${Green}--->${FONT}"
ERROR="${RED}[ERROR]${FONT}"
GRAY="\e[1;30m"
NC='\e[0m'
red='\e[1;31m'
green='\e[0;32m'
TIME=$(date '+%d %b %Y')
ipsaya=$(wget -qO- ipinfo.io/ip)
mkdir -p /etc/bin || exit 1
printf "%s\n" "$ipsaya" > /etc/bin/.ipvps || exit 1
TIMES="10"
eval $(wget -qO- "https://raw.githubusercontent.com/Dekdoo12/autoscript/main/Fls/botkey")
URL="https://api.telegram.org/bot$KEY/sendMessage"
clear
export IP=$( curl -sS icanhazip.com )
clear
clear && clear && clear
clear;clear;clear
echo -e "${YELLOW}----------------------------------------------------------${NC}"
echo -e "\033[96;1m              WELCOME TO SRICPT  KIZARU STORE VPN             \033[0m"
echo -e "${YELLOW}----------------------------------------------------------${NC}"
echo ""
sleep 3
if [[ $( uname -m | awk '{print $1}' ) == "x86_64" ]]; then
echo -e "${OK} Your Architecture Is Supported ( ${green}$( uname -m )${NC} )"
else
echo -e "${ERROR} Your Architecture Is Not Supported ( ${YELLOW}$( uname -m )${NC} )"
exit 1
fi
if [[ $( cat /etc/os-release | grep -w ID | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/ID//g' ) == "ubuntu" ]]; then
echo -e "${OK} Your OS Is Supported ( ${green}$( cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g' )${NC} )"
elif [[ $( cat /etc/os-release | grep -w ID | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/ID//g' ) == "debian" ]]; then
echo -e "${OK} Your OS Is Supported ( ${green}$( cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g' )${NC} )"
else
echo -e "${ERROR} Your OS Is Not Supported ( ${YELLOW}$( cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g' )${NC} )"
exit 1
fi
if [[ $ipsaya == "" ]]; then
echo -e "${ERROR} IP Address ( ${RED}Not Detected${NC} )"
else
echo -e "${OK} IP Address ( ${green}$IP${NC} )"
fi
echo ""
read -p "$( echo -e "Press ${GRAY}[ ${NC}${green}Enter${NC} ${GRAY}]${NC} For Starting Installation") "
echo ""
clear
if [ "${EUID}" -ne 0 ]; then
echo "You need to run this script as root"
exit 1
fi
if [ "$(systemd-detect-virt)" == "openvz" ]; then
echo "OpenVZ is not supported"
exit 1
fi
red='\e[1;31m'
green='\e[0;32m'
NC='\e[0m'
MYIP=$(curl -sS ipv4.icanhazip.com)
echo -e "\e[32mloading...\e[0m"
clear
MYIP=$(curl -sS ipv4.icanhazip.com)
echo -e "\e[32mloading...\e[0m"
clear
clear
rm -f /usr/bin/user
username=$(curl https://raw.githubusercontent.com/kizaruvpn/izinsc/main/ip | grep $MYIP | awk '{print $2}')
echo "$username" >/usr/bin/user
expx=$(curl https://raw.githubusercontent.com/kizaruvpn/izinsc/main/ip | grep $MYIP | awk '{print $3}')
echo "$expx" >/usr/bin/e
username=$(cat /usr/bin/user)
exp=$(cat /usr/bin/e)
clear
d1=$(date -d "$valid" +%s)
d2=$(date -d "$today" +%s)
certifacate=$(((d1 - d2) / 86400))
DATE=$(date +'%Y-%m-%d')
datediff() {
d1=$(date -d "$1" +%s)
d2=$(date -d "$2" +%s)
echo -e "$COLOR1 $NC Expiry In   : $(( (d1 - d2) / 86400 )) Days"
}
mai="datediff "$Exp" "$DATE""
Info="(${green}Active${NC})"
Error="(${RED}ExpiRED${NC})"
today=`date -d "0 days" +"%Y-%m-%d"`
Exp1=$(curl https://raw.githubusercontent.com/kizaruvpn/izinsc/main/ip | grep $MYIP | awk '{print $4}')
if [[ $today < $Exp1 ]]; then
sts="${Info}"
else
sts="${Error}"
fi
echo -e "\e[32mloading...\e[0m"
clear
REPO="${AUTOSCRIPT_REPO:-https://raw.githubusercontent.com/Dekdoo12/autoscript/main}/"
REPO="${REPO%/}/"
V5_SOURCE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_get() { if [[ -f "$V5_SOURCE/$1" ]]; then cp -- "$V5_SOURCE/$1" "$2"; else wget --timeout=25 --tries=3 -q -O "$2" "${REPO}$1"; fi && [[ -s "$2" ]]; }
V5_LOCAL_MENU="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/Cdy/menu.zip"
start=$(date +%s)
secs_to_human() {
echo "Installation time : $((${1} / 3600)) hours $(((${1} / 60) % 60)) minute's $((${1} % 60)) seconds"
}
function print_ok() {
echo -e "${OK} ${BLUE} $1 ${FONT}"
}
function print_install() {
echo -e "${green} =============================== ${FONT}"
echo -e "${YELLOW} # $1 ${FONT}"
echo -e "${green} =============================== ${FONT}"
sleep 1
}
function print_error() {
echo -e "${ERROR} ${REDBG} $1 ${FONT}"
}
function print_success() {
if [[ 0 -eq $? ]]; then
echo -e "${green} =============================== ${FONT}"
echo -e "${Green} # $1 berhasil dipasang"
echo -e "${green} =============================== ${FONT}"
sleep 2
fi
}
function is_root() {
if [[ 0 == "$UID" ]]; then
print_ok "Root user Start installation process"
else
print_error "The current user is not the root user, please switch to the root user and run the script again"
fi
}
print_install "Membuat direktori xray"
mkdir -p /etc/xray
curl -s ifconfig.me > /etc/xray/ipvps
touch /etc/xray/domain
mkdir -p /var/log/xray
chown www-data.www-data /var/log/xray
chmod +x /var/log/xray
touch /var/log/xray/access.log
touch /var/log/xray/error.log
chown www-data:www-data /var/log/xray/access.log /var/log/xray/error.log || exit 1
chmod 640 /var/log/xray/access.log /var/log/xray/error.log || exit 1
mkdir -p /var/lib/kyt >/dev/null 2>&1
while IFS=":" read -r a b; do
case $a in
"MemTotal") ((mem_used+=${b/kB})); mem_total="${b/kB}" ;;
"Shmem") ((mem_used+=${b/kB}))  ;;
"MemFree" | "Buffers" | "Cached" | "SReclaimable")
mem_used="$((mem_used-=${b/kB}))"
;;
esac
done < /proc/meminfo
Ram_Usage="$((mem_used / 1024))"
Ram_Total="$((mem_total / 1024))"
export tanggal=`date -d "0 days" +"%d-%m-%Y - %X" `
export OS_Name=$( cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/PRETTY_NAME//g' | sed 's/=//g' | sed 's/"//g' )
export Kernel=$( uname -r )
export Arch=$( uname -m )
export IP=$( curl -sS ipv4.icanhazip.com )
function first_setup(){
timedatectl set-timezone Asia/Jakarta || return 1
echo "Setup Dependencies $PRETTY_NAME"
apt-get update || return 1
apt-get -y install haproxy || return 1
}
clear
function nginx_install() {
print_install "Setup nginx For OS Is $PRETTY_NAME"
apt-get install nginx -y || return 1
}
function base_package() {
clear
print_install "Menginstall Packet Yang Dibutuhkan"
apt-get install -y at zip unzip pwgen openssl socat cron bash-completion figlet || return 1
# Do not perform an unsolicited full distro upgrade during script installation.
# autoremove intentionally skipped during installation to avoid removing required packages
apt-get install -y debconf-utils util-linux bsdextrautils || apt-get install -y debconf-utils util-linux bsdmainutils || return 1
apt-get remove --purge exim4 -y
apt-get remove --purge ufw firewalld apache2 -y
apt-get install -y --no-install-recommends software-properties-common || echo "software-properties-common tidak tersedia; dilewati."
echo iptables-persistent iptables-persistent/autosave_v4 boolean true | debconf-set-selections
echo iptables-persistent iptables-persistent/autosave_v6 boolean true | debconf-set-selections
apt-get install -y rsyslog python3-systemd || return 1
# Fresh install: use native journal backend when available, without replacing custom jail files.
if systemctl is-active --quiet systemd-journald.service; then
    install -d -m 755 /etc/fail2ban/jail.d || return 1
    [[ -e /etc/fail2ban/jail.d/90-autoscript-ssh.local ]] || printf "[sshd]\nbackend = systemd\n" >/etc/fail2ban/jail.d/90-autoscript-ssh.local || return 1
fi
apt-get -y install \
  gawk iptables iptables-persistent netfilter-persistent figlet ruby libxml-parser-perl \
  squid nmap screen curl jq bzip2 gzip coreutils rsyslog logrotate iftop htop zip unzip net-tools \
  sed gnupg bc apt-transport-https build-essential dirmngr libxml-parser-perl \
  lsof openssl fail2ban tmux socat cron bash-completion \
  xz-utils gnupg dnsutils lsb-release chrony libnss3-dev libnspr4-dev pkg-config libpam0g-dev \
  libcap-ng-dev libcap-ng-utils libselinux1-dev libcurl4-openssl-dev flex bison make \
  libnss3-tools libevent-dev xl2tpd apt git libjpeg-dev \
  zlib1g-dev python3 python3-venv build-essential nodejs nginx php \
  php-fpm php-cli php-mysql squid libcurl4-openssl-dev lsb-release python3-systemd openssh-server || return 1
for pkg in neofetch speedtest-cli shc p7zip-full; do
    apt-get install -y "$pkg" >/dev/null 2>&1 || echo "Paket tambahan $pkg tidak tersedia; dilewati."
done
apt purge -y apache2 stunnel4 stunnel
systemctl enable chrony --now || return 1
chronyc sourcestats -v
chronyc tracking -v
print_success "Packet Yang Dibutuhkan"
}
clear
# Hostname only: reject malformed input before interpolation into configs.
valid_domain() {
    local d=$1 label
    [[ ${#d} -le 253 && $d == *.* && $d != .* && $d != *. ]] || return 1
    [[ $d =~ ^[A-Za-z0-9.-]+$ && ! $d =~ ^[0-9.]+$ && $d != *..* ]] || return 1
    local -a labels
    IFS=. read -ra labels <<< "$d"
    for label in "${labels[@]}"; do
        [[ ${#label} -le 63 && $label =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ ]] || return 1
    done
}
function pasang_domain() {
    local host host1 tmp
    echo "1.) Your Domain"
    echo "2.) Random Domain"
    read -rp "Please select [1-2]: " host || return 1
    case "$host" in
        1) read -rp "INPUT YOUR DOMAIN: " host1 || return 1;;
        2)
            tmp=$(mktemp) || return 1
            if ! repo_get Fls/cf.sh "$tmp" || ! bash -n "$tmp" || ! bash "$tmp"; then
                rm -f "$tmp"; return 1
            fi
            rm -f "$tmp"
            host1=$(cat /etc/xray/domain) || return 1;;
        *) echo "Pilihan domain tidak valid." >&2; return 1;;
    esac
    valid_domain "$host1" || { echo "Domain tidak valid." >&2; return 1; }
    printf 'IP=%s\n' "$host1" > /var/lib/kyt/ipvps.conf &&
    printf '%s\n' "$host1" > /etc/xray/domain &&
    printf '%s\n' "$host1" > /root/domain &&
    printf '%s\n' ".::. KIZARUVPN .::." > /etc/xray/username
}

clear
restart_system() {
USRSC=$(wget -qO- https://raw.githubusercontent.com/kizaruvpn/izinsc/main/ip | grep $ipsaya | awk '{print $2}')
EXPSC=$(wget -qO- https://raw.githubusercontent.com/kizaruvpn/izinsc/main/ip | grep $ipsaya | awk '{print $3}')
TIMEZONE=$(printf '%(%H:%M:%S)T')
TEXT="
<code>────────────────────</code>
<b> 🟢 NOTIFICATIONS INSTALL 🟢</b>
<code>────────────────────</code>
<code>user   : </code><code>$Username</code>
<code>PW     : </code><code>$Password</code>
<code>ID     : </code><code>$USRSC</code>
<code>Domain : </code><code>$domain</code>
<code>Date   : </code><code>$TIME</code>
<code>Time   : </code><code>$TIMEZONE</code>
<code>Ip vps : </code><code>$ipsaya</code>
<code>Exp Sc : </code><code>$EXPSC</code>
<code>────────────────────</code>
<i>Automatic Notification from Github</i>
"
curl -s --max-time $TIMES -d "chat_id=$CHATID&disable_web_page_preview=1&text=$TEXT&parse_mode=html" $URL >/dev/null
}
clear
function pasang_ssl() {
clear
print_install "Memasang SSL Pada Domain"
domain=$(cat /etc/xray/domain) || return 1
valid_domain "$domain" || { echo "Domain tidak valid" >&2; return 1; }
mkdir -p /root/.acme.sh || return 1
systemctl stop nginx haproxy || return 1
if [[ ! -x /root/.acme.sh/acme.sh ]]; then
    curl -fsSL https://acme-install.netlify.app/acme.sh -o /root/.acme.sh/acme.sh || return 1
    chmod +x /root/.acme.sh/acme.sh || return 1
    /root/.acme.sh/acme.sh --upgrade --auto-upgrade || return 1
fi
/root/.acme.sh/acme.sh --set-default-ca --server letsencrypt || return 1
/root/.acme.sh/acme.sh --issue -d "$domain" --standalone -k ec-256 --force || return 1
(umask 077; /root/.acme.sh/acme.sh --installcert -d "$domain" --fullchainpath /etc/xray/xray.crt --keypath /etc/xray/xray.key --ecc) || return 1
test -s /etc/xray/xray.crt && test -s /etc/xray/xray.key || return 1
chmod 600 /etc/xray/xray.key || return 1
print_success "SSL Certificate"
}
function make_folder_xray() {
mkdir -p /etc/bot
mkdir -p /etc/xray
mkdir -p /etc/vmess
mkdir -p /etc/vless
mkdir -p /etc/trojan
mkdir -p /etc/ssh
mkdir -p /usr/bin/xray/
mkdir -p /var/log/xray/
mkdir -p /var/www/html
mkdir -p /etc/kyt/limit/vmess/ip
mkdir -p /etc/kyt/limit/vless/ip
mkdir -p /etc/kyt/limit/trojan/ip
mkdir -p /etc/kyt/limit/ssh/ip
mkdir -p /etc/limit/vmess
mkdir -p /etc/limit/vless
mkdir -p /etc/limit/trojan
mkdir -p /etc/limit/ssh
chmod +x /var/log/xray
touch /etc/xray/domain
touch /var/log/xray/access.log
touch /var/log/xray/error.log
touch /etc/vmess/.vmess.db
touch /etc/vless/.vless.db
touch /etc/trojan/.trojan.db
touch /etc/ssh/.ssh.db
touch /etc/bot/.bot.db
echo "& plughin Account" >>/etc/vmess/.vmess.db
echo "& plughin Account" >>/etc/vless/.vless.db
echo "& plughin Account" >>/etc/trojan/.trojan.db
echo "& plughin Account" >>/etc/ssh/.ssh.db
}
function install_xray() {
clear
print_install "Core Xray 1.8.24"
domainSock_dir="/run/xray";! [ -d $domainSock_dir ] && mkdir  $domainSock_dir
chown www-data.www-data $domainSock_dir
local installer; installer=$(mktemp) || return 1
if ! curl -fsSL --connect-timeout 15 --max-time 120 https://github.com/XTLS/Xray-install/raw/main/install-release.sh -o "$installer" ||
   [[ ! -s "$installer" ]] || ! bash -n "$installer" ||
   ! bash "$installer" install -u www-data --version 1.8.24; then
    rm -f "$installer"; echo "Pemasangan Xray gagal." >&2; return 1
fi
rm -f "$installer"
[[ -x /usr/local/bin/xray ]] && /usr/local/bin/xray version >/dev/null || return 1
repo_get Cfg/config.json /etc/xray/config.json || return 1
if grep -Eq '"protocol"[[:space:]]*:[[:space:]]*"shadowsocks"' /etc/xray/config.json; then echo "Repo lama: konfigurasi optional belum tersedia" >&2; return 1; fi
wget -O /etc/systemd/system/runn.service "${REPO}Fls/runn.service" >/dev/null 2>&1
domain=$(cat /etc/xray/domain)
IPVS=$(cat /etc/xray/ipvps)
print_success "Core Xray 1.8.24"
clear
curl -s ipinfo.io/city >>/etc/xray/city
curl -s ipinfo.io/org | cut -d " " -f 2-10 >>/etc/xray/isp
print_install "Memasang Konfigurasi Packet"
repo_get Cfg/haproxy.cfg /etc/haproxy/haproxy.cfg || return 1
repo_get Cfg/xray.conf /etc/nginx/conf.d/xray.conf || return 1
sed -i "s/xxx/${domain}/g" /etc/haproxy/haproxy.cfg
sed -i "s/xxx/${domain}/g" /etc/nginx/conf.d/xray.conf
repo_get Cfg/nginx.conf /etc/nginx/nginx.conf || return 1
test -s /etc/xray/xray.crt && test -s /etc/xray/xray.key || { echo "SSL belum tersedia" >&2; return 1; }
(umask 077; cat /etc/xray/xray.crt /etc/xray/xray.key > /etc/haproxy/hap.pem.new) && chmod 600 /etc/haproxy/hap.pem.new && mv -f /etc/haproxy/hap.pem.new /etc/haproxy/hap.pem || return 1
nginx -t && haproxy -c -f /etc/haproxy/haproxy.cfg || return 1
chmod +x /etc/systemd/system/runn.service
rm -rf /etc/systemd/system/xray.service.d
cat >/etc/systemd/system/xray.service <<EOF
[Unit]
Description=Xray Service
Documentation=https://github.com
After=network.target nss-lookup.target
[Service]
User=www-data
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=/usr/local/bin/xray run -config /etc/xray/config.json
Restart=on-failure
RestartPreventExitStatus=23
LimitNOFILE=1000000
LimitNPROC=65535
[Install]
WantedBy=multi-user.target
EOF
print_success "Konfigurasi Packet"
}
function ssh(){
clear
print_install "Memasang Password SSH"
wget -O /etc/pam.d/common-password "${REPO}Fls/password"
chmod +x /etc/pam.d/common-password
DEBIAN_FRONTEND=noninteractive dpkg-reconfigure keyboard-configuration
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/altgr select The default for the keyboard layout"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/compose select No compose key"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/ctrl_alt_bksp boolean false"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/layoutcode string de"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/layout select English"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/modelcode string pc105"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/model select Generic 105-key (Intl) PC"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/optionscode string "
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/store_defaults_in_debconf_db boolean true"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/switch select No temporary switch"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/toggle select No toggling"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/unsupported_config_layout boolean true"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/unsupported_config_options boolean true"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/unsupported_layout boolean true"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/unsupported_options boolean true"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/variantcode string "
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/variant select English"
debconf-set-selections <<<"keyboard-configuration keyboard-configuration/xkb-keymap select "
cd
cat > /etc/systemd/system/rc-local.service <<-END
[Unit]
Description=/etc/rc.local
ConditionPathExists=/etc/rc.local
[Service]
Type=oneshot
ExecStart=/etc/rc.local
TimeoutSec=0
StandardOutput=tty
RemainAfterExit=yes
SysVStartPriority=99
[Install]
WantedBy=multi-user.target
END
cat > /etc/rc.local <<-END
#!/bin/bash
exit 0
END
chmod +x /etc/rc.local
systemctl enable rc-local
systemctl start rc-local.service
[[ ! -w /proc/sys/net/ipv6/conf/all/disable_ipv6 ]] || echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6
sed -i '$ i\echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6' /etc/rc.local
ln -fs /usr/share/zoneinfo/Asia/Jakarta /etc/localtime
sed -i 's/AcceptEnv/#AcceptEnv/g' /etc/ssh/sshd_config
print_success "Password SSH"
}
function core_limit(){
local tmp; tmp=$(mktemp) || return 1
repo_get Fls/limit.sh "$tmp" && grep -q 'Core quota only' "$tmp" && AUTOSCRIPT_REPO="$REPO" AUTOSCRIPT_SOURCE="$V5_SOURCE" bash "$tmp"; local rc=$?; rm -f "$tmp"; return "$rc"
}
function ins_SSHD(){
clear
print_install "Memasang SSHD"
local tmp backup socket_active=0
tmp=$(mktemp) || return 1
backup=$(mktemp) || { rm -f "$tmp"; return 1; }
cp -p /etc/ssh/sshd_config "$backup" || { rm -f "$tmp" "$backup"; return 1; }
if ! repo_get Fls/sshd "$tmp"; then rm -f "$tmp" "$backup"; return 1; fi
install -d -m 755 /run/sshd || return 1
# The new config uses this banner; ensure it exists before validating.
repo_get Bnr/issue.net /etc/banner.txt || { rm -f "$tmp" "$backup"; return 1; }
if ! /usr/sbin/sshd -t -f "$tmp"; then
    echo "Konfigurasi SSH gagal divalidasi; konfigurasi lama dipertahankan."
    rm -f "$tmp" "$backup"; return 1
fi
install -m 600 "$tmp" /etc/ssh/sshd_config || return 1
rm -f "$tmp"
# Fresh installs use ssh.service for the script's three configured ports.
# If socket activation is in use, switch only on this fresh-install path.
if systemctl is-active --quiet ssh.socket; then
    socket_active=1
    systemctl stop ssh.socket || { cp -p "$backup" /etc/ssh/sshd_config; rm -f "$backup"; return 1; }
fi
if ! systemctl restart ssh.service || ! systemctl is-active --quiet ssh.service; then
    cp -p "$backup" /etc/ssh/sshd_config
    if ((socket_active)); then systemctl start ssh.socket; else systemctl restart ssh.service; fi
    rm -f "$backup"; return 1
fi
if ((socket_active)); then systemctl disable ssh.socket || return 1; fi
systemctl enable ssh.service || return 1
rm -f "$backup"
print_success "SSHD"
}
function ins_dropbear(){
clear
print_install "Menginstall Dropbear"
apt-get install -y dropbear || return 1
repo_get Bnr/issue.net /etc/banner.txt || return 1
repo_get Cfg/dropbear.conf /etc/default/dropbear || return 1
chmod 644 /etc/default/dropbear
echo "KizaruVpn Server" > /etc/handeling
echo "Yellow" >> /etc/handeling
systemctl enable --now dropbear.service && systemctl restart dropbear.service && systemctl is-active --quiet dropbear.service || return 1
print_success "Dropbear"
}
function ins_vnstat(){
clear
print_install "Menginstall Vnstat"
local NET
NET=$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')
[ -z "$NET" ] && NET=$(ls /sys/class/net 2>/dev/null | grep -v '^lo$' | head -n1)
[[ -n "$NET" ]] || return 1
apt-get install -y vnstat || return 1
# Use the maintained distro package, not an older source build over /usr.
if ! vnstat -i "$NET" >/dev/null 2>&1; then
    vnstat --add -i "$NET" || return 1
fi
if grep -qE '^Interface[[:space:]]' /etc/vnstat.conf; then
    sed -i "s/^Interface[[:space:]].*/Interface \"$NET\"/" /etc/vnstat.conf
fi
systemctl enable --now vnstat.service || return 1
systemctl restart vnstat.service || return 1
print_success "Vnstat"
}
function ins_backup(){
clear
print_install "Memasang Backup Server"
apt install rclone -y
printf "q\n" | rclone config
wget -O /root/.config/rclone/rclone.conf "${REPO}Cfg/rclone.conf"
cd /bin
git clone https://github.com/magnific0/wondershaper.git
cd wondershaper
make install
cd
rm -rf wondershaper
echo > /home/files
apt install msmtp-mta ca-certificates bsd-mailx -y
cat<<EOF>>/etc/msmtprc
defaults
tls on
tls_starttls on
tls_trust_file /etc/ssl/certs/ca-certificates.crt
account default
host smtp.gmail.com
port 587
auth on
user oceantestdigital@gmail.com
from oceantestdigital@gmail.com
password jokerman77
logfile ~/.msmtp.log
EOF
chown -R www-data:www-data /etc/msmtprc
repo_get Fls/ipserver /etc/ipserver && bash /etc/ipserver || return 1
print_success "Backup Server"
}
clear
function ins_swab(){
clear
print_install "Memeriksa Swap"
# Do not format an existing file or write fstab for an inactive swap.
if [[ -n $(swapon --show=NAME --noheadings 2>/dev/null) ]]; then
    echo "Swap aktif sudah tersedia; tidak membuat swap tambahan."
elif [[ -e /swapfile || -L /swapfile ]] || grep -qE '^/swapfile[[:space:]]' /etc/fstab; then
    echo "Swap lama terdeteksi namun tidak aktif; tidak diformat ulang."
else
    if (umask 077; set -o noclobber; : >/swapfile); then
        if (fallocate -l 1G /swapfile 2>/dev/null || dd if=/dev/zero of=/swapfile bs=1M count=1024 status=none) &&
           chmod 0600 /swapfile && mkswap /swapfile >/dev/null 2>&1 && swapon /swapfile >/dev/null 2>&1; then
            if printf '/swapfile swap swap defaults 0 0\n' >>/etc/fstab; then
                echo "Swap 1 GiB aktif."
            else echo "Swap aktif tetapi fstab gagal disimpan; periksa sebelum reboot." >&2; fi
        else
            rm -f /swapfile
            echo "Swap 1 GiB tidak dapat diaktifkan; instalasi inti dilanjutkan." >&2
        fi
    else echo "Tidak dapat membuat swapfile; dilewati." >&2; fi
fi
# chrony has already been enabled; avoid starting a second chronyd.
chronyc tracking -v || :
local tmp; tmp=$(mktemp) || return 1
if ! repo_get Fls/bbr.sh "$tmp" || ! bash "$tmp"; then echo "Tuning BBR belum berhasil; periksa kernel." >&2; fi
rm -f "$tmp"
}
function ins_Fail2ban(){
clear
print_install "Menginstall Fail2ban"
clear
sed -i 's@DROPBEAR_BANNER=""@DROPBEAR_BANNER="/etc/banner.txt"@g' /etc/default/dropbear
wget -O /etc/banner.txt "${REPO}Bnr/issue.net"
local tmp; tmp=$(mktemp) || return 1
if ! repo_get Fls/setrsyslog.sh "$tmp" || ! bash "$tmp"; then rm -f "$tmp"; return 1; fi
rm -f "$tmp"
fail2ban-client -t || return 1
systemctl enable --now fail2ban.service && systemctl restart fail2ban.service && systemctl is-active --quiet fail2ban.service || return 1
print_success "Fail2ban"
}
# Replace geo data only after complete, non-empty download; preserve installed fallback.
refresh_geo() {
    local file=$1 target="$2/$1" tmp
    tmp=$(mktemp -- "$2/.geo-XXXXXX") || return 1
    if wget --timeout=25 --tries=2 -q -O "$tmp" "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/$file" &&
       [[ -s "$tmp" ]] && chmod 644 "$tmp" && mv -f -- "$tmp" "$target"; then
        return 0
    fi
    rm -f -- "$tmp"
    [[ -s "$target" ]] || { echo "Geo data $file tidak tersedia." >&2; return 1; }
    echo "Unduhan $file gagal; file sebelumnya dipertahankan." >&2
}
function ins_epro(){
clear
print_install "Menginstall ePro WebSocket Proxy"
repo_get Fls/ws /usr/bin/ws || return 1
repo_get Cfg/tun.conf /usr/bin/tun.conf || return 1
repo_get Fls/ws.service /etc/systemd/system/ws.service || return 1
chmod +x /etc/systemd/system/ws.service
chmod +x /usr/bin/ws
chmod 644 /usr/bin/tun.conf
systemctl daemon-reload || return 1
systemctl enable --now ws || return 1
systemctl restart ws || return 1
install -d -m 755 /usr/local/share/xray || return 1
refresh_geo geosite.dat /usr/local/share/xray || return 1
refresh_geo geoip.dat /usr/local/share/xray || return 1
/usr/local/bin/xray run -test -config /etc/xray/config.json || return 1
wget -O /usr/sbin/ftvpn "${REPO}Fls/ftvpn" >/dev/null 2>&1
chmod +x /usr/sbin/ftvpn
iptables -A FORWARD -m string --string "get_peers" --algo bm -j DROP
iptables -A FORWARD -m string --string "announce_peer" --algo bm -j DROP
iptables -A FORWARD -m string --string "find_node" --algo bm -j DROP
iptables -A FORWARD -m string --algo bm --string "BitTorrent" -j DROP
iptables -A FORWARD -m string --algo bm --string "BitTorrent protocol" -j DROP
iptables -A FORWARD -m string --algo bm --string "peer_id=" -j DROP
iptables -A FORWARD -m string --algo bm --string ".torrent" -j DROP
iptables -A FORWARD -m string --algo bm --string "announce.php?passkey=" -j DROP
iptables -A FORWARD -m string --algo bm --string "torrent" -j DROP
iptables -A FORWARD -m string --algo bm --string "announce" -j DROP
iptables -A FORWARD -m string --algo bm --string "info_hash" -j DROP
iptables-save > /etc/iptables.up.rules
iptables-restore -t < /etc/iptables.up.rules
netfilter-persistent save
netfilter-persistent reload
cd
apt autoclean -y >/dev/null 2>&1
# autoremove intentionally skipped during installation
print_success "ePro WebSocket Proxy"

}
function ins_restart(){
clear
print_install "Restarting  All Packet"
systemctl daemon-reload || return 1
nginx -t || return 1
/usr/sbin/sshd -t || return 1
for unit in nginx ssh dropbear fail2ban vnstat haproxy cron; do
    systemctl restart "$unit.service" || return 1
done
for unit in nginx xray rc-local dropbear cron haproxy netfilter-persistent ws fail2ban; do
    systemctl enable --now "$unit.service" || return 1
done
history -c
echo "unset HISTFILE" >> /etc/profile
cd
rm -f /root/openvpn
rm -f /root/key.pem
rm -f /root/cert.pem
print_success "All Packet"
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

validate_menu_syntax() {
    python3 - "$1" <<'PYVALID'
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

function menu(){
clear
print_install "Memasang Menu Packet"
local tmp; tmp=$(mktemp -d) || return 1
repo_get Cdy/menu.zip "$tmp/menu.zip" && check_menu_archive "$tmp/menu.zip" && unzip -oq -P HeyHeyMauDecryptYaAwokawok "$tmp/menu.zip" -d "$tmp" || { rm -rf "$tmp"; return 1; }
[[ -f "$tmp/menu/optional-features" && -f "$tmp/menu/optional-lib/common.sh" && -f "$tmp/menu/ssh-sessions" && -f "$tmp/menu/ssh-monitor" && -f "$tmp/menu/xray-account" && -f "$tmp/menu/ssh-account-safe" && -f "$tmp/menu/bot-account-patch" && -f "$tmp/menu/auto-unlock" && -f "$tmp/menu/autoscript_unlock.py" && -f "$tmp/menu/xray-log-maintenance" && -f "$tmp/menu/xray-proxy-ip" && -f "$tmp/menu/autoscript-check-os" && -f "$tmp/menu/health-monitor" ]] || { echo "Arsip menu bukan versi optional"; rm -rf "$tmp"; return 1; }
validate_menu_syntax "$tmp/menu" || { rm -rf "$tmp"; return 1; }
install -d -m 755 /usr/local/sbin /usr/local/lib/autoscript-optional || { rm -rf "$tmp"; return 1; }
cp -a "$tmp/menu/optional-lib/." /usr/local/lib/autoscript-optional/ || return 1
rm -rf "$tmp/menu/optional-lib"
chmod +x "$tmp/menu/"*; cp -a "$tmp/menu/." /usr/local/sbin/ || return 1
/usr/local/sbin/auto-unlock install || return 1
install -d -m 700 /etc/autoscript-optional
printf '%s\n' "$REPO" >/etc/autoscript-optional/repo
[[ ! -d "$V5_SOURCE/Optional" ]] || printf '%s\n' "$V5_SOURCE" >/etc/autoscript-optional/source
rm -rf "$tmp"
}
function profile(){
clear
cat >/root/.profile <<EOF
if [ "$BASH" ]; then
if [ -f ~/.bashrc ]; then
. ~/.bashrc
fi
fi
mesg n || true
menu
EOF

cat >/etc/cron.d/daily_backup <<-END
		0 23 * * * root /usr/local/bin/daily_backup
	END

cat >/usr/local/bin/daily_backup <<-END
#!/bin/bash
/usr/local/sbin/backup -r now
END
	chmod +x /usr/local/bin/daily_backup

cat >/etc/cron.d/xp_sc <<-END
		1 0 * * * root /usr/local/bin/xp_sc
	END

cat >/usr/local/bin/xp_sc <<-END
#!/bin/bash
/usr/local/sbin/expsc -r now
END
	chmod +x /usr/local/bin/xp_sc

cat >/etc/cron.d/xp_all <<-END
SHELL=/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
0 2 * * * root /usr/local/sbin/xp
END
chmod 644 /root/.profile
cat >/etc/cron.d/daily_reboot <<-END
SHELL=/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
0 3 * * * root /sbin/reboot
END
systemctl restart cron.service || return 1
cat >/home/daily_reboot <<-END
5
END
cat >/etc/systemd/system/rc-local.service <<EOF
[Unit]
Description=/etc/rc.local
ConditionPathExists=/etc/rc.local
[Service]
Type=oneshot
ExecStart=/etc/rc.local
TimeoutSec=0
StandardOutput=tty
RemainAfterExit=yes
SysVStartPriority=99
[Install]
WantedBy=multi-user.target
EOF
echo "/bin/false" >>/etc/shells
echo "/usr/sbin/nologin" >>/etc/shells
cat >/etc/rc.local <<EOF
#!/bin/bash
systemctl restart netfilter-persistent
exit 0
EOF
chmod +x /etc/rc.local
AUTOREB=$(cat /home/daily_reboot)
SETT=11
if [ $AUTOREB -gt $SETT ]; then
TIME_DATE="PM"
else
TIME_DATE="AM"
fi
print_success "Menu Packet"
}
function enable_services(){
clear
print_install "Enable Service"
systemctl daemon-reload || return 1
for unit in netfilter-persistent rc-local cron; do
    systemctl enable --now "$unit.service" || return 1
done
for unit in nginx xray cron haproxy; do
    systemctl restart "$unit.service" && systemctl is-active --quiet "$unit.service" || return 1
done
/usr/local/sbin/autoscript-check-os --core || return 1
print_success "Enable Service"
}
function instal(){
clear
first_setup || { print_error "first_setup gagal; instalasi dihentikan"; exit 1; }
make_folder_xray || { print_error "Direktori akun gagal"; exit 1; }
pasang_domain || { print_error "Pemilihan domain gagal"; exit 1; }
nginx_install || { print_error "nginx_install gagal; instalasi dihentikan"; exit 1; }
base_package || { print_error "base_package gagal; instalasi dihentikan"; exit 1; }
if declare -F password_default >/dev/null 2>&1; then
  password_default
fi
pasang_ssl || { print_error "SSL gagal; instalasi dihentikan"; exit 1; }
install_xray || { print_error "Konfigurasi SSL/Proxy gagal; instalasi dihentikan"; exit 1; }
ssh
ins_SSHD || { print_error "ins_SSHD gagal; instalasi dihentikan"; exit 1; }
ins_dropbear || { print_error "ins_dropbear gagal; instalasi dihentikan"; exit 1; }
ins_vnstat || { print_error "ins_vnstat gagal; instalasi dihentikan"; exit 1; }
ins_backup
ins_swab
ins_Fail2ban || { print_error "ins_Fail2ban gagal; instalasi dihentikan"; exit 1; }
ins_epro || { print_error "ins_epro gagal; instalasi dihentikan"; exit 1; }
ins_restart || { print_error "ins_restart gagal; instalasi dihentikan"; exit 1; }
menu || { print_error "Menu optional gagal dipasang"; exit 1; }
core_limit || { print_error "Core limit gagal"; exit 1; }
profile || { print_error "Konfigurasi cron gagal"; exit 1; }
/usr/local/sbin/xray-log-maintenance || { print_error "Rotasi log Xray gagal"; exit 1; }
enable_services || { print_error "Service inti belum sehat; cek autoscript-check-os"; exit 1; }
restart_system
}
instal
NEW_FILE_MAX=65535
NF_CONNTRACK_MAX="net.netfilter.nf_conntrack_max=262144"
NF_CONNTRACK_TIMEOUT="net.netfilter.nf_conntrack_tcp_timeout_time_wait=30"
SYSCTL_CONF="/etc/sysctl.conf"
CURRENT_FILE_MAX=$(grep "^fs.file-max" "$SYSCTL_CONF" | awk '{print $3}' 2>/dev/null)
if [ "$CURRENT_FILE_MAX" != "$NEW_FILE_MAX" ]; then
    if grep -q "^fs.file-max" "$SYSCTL_CONF"; then
        sed -i "s/^fs.file-max.*/fs.file-max = $NEW_FILE_MAX/" "$SYSCTL_CONF" >/dev/null 2>&1
    else
        echo "fs.file-max = $NEW_FILE_MAX" >> "$SYSCTL_CONF" 2>/dev/null
    fi
fi
if ! grep -q "^net.netfilter.nf_conntrack_max" "$SYSCTL_CONF"; then
    echo "$NF_CONNTRACK_MAX" >> "$SYSCTL_CONF" 2>/dev/null
fi
if ! grep -q "^net.netfilter.nf_conntrack_tcp_timeout_time_wait" "$SYSCTL_CONF"; then
    echo "$NF_CONNTRACK_TIMEOUT" >> "$SYSCTL_CONF" 2>/dev/null
fi
sysctl -p >/dev/null 2>&1
echo ""
history -c
rm -rf /root/menu
# rm -rf /root/*.zip  # keep user files / local release
# rm -rf /root/*.sh  # keep user files / local release
# rm -rf /root/LICENSE  # keep user files / local release
# rm -rf /root/README.md  # keep user files / local release
rm -rf /root/domain
secs_to_human "$(($(date +%s) - ${start}))"
hostnamectl set-hostname $username
LOCAL_IP="127.0.1.1"
if ! grep -q "$username" /etc/hosts; then
    echo "$LOCAL_IP    $username" >> /etc/hosts
fi
clear
echo -e ""
echo -e ""
echo -e "\033[96m==========================\033[0m"
echo -e "\033[92m      INSTALL SUCCES      \033[0m"
echo -e "\033[96m==========================\033[0m"
echo -e ""
sleep 2
clear
echo -e "\033[93;1m Wait inn 4 sec...\033[0m"
sleep 4
clear
echo ""
echo ""
echo ""
read -p "Press [ Enter ]  TO REBOOT"
clear
reboot
