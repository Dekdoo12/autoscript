#!/bin/bash
# Keep output after screen exits, without recording typed passwords or shell xtrace.
if [[ ${KIZARU_INSTALL_LOG_ACTIVE:-0} != 1 && $EUID == 0 ]]; then
    KIZARU_INSTALL_LOG=$(mktemp /root/kizaru-install.XXXXXXXX.log) || exit 1
    chmod 600 "$KIZARU_INSTALL_LOG" || exit 1
    export KIZARU_INSTALL_LOG_ACTIVE=1 KIZARU_INSTALL_LOG
    exec > >(tee -a "$KIZARU_INSTALL_LOG") 2>&1
    echo "Log instalasi: $KIZARU_INSTALL_LOG"
    trap 'rc=$?; echo "Installer exit code: $rc; log: $KIZARU_INSTALL_LOG" >&2' EXIT
fi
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
        for f in v5.sh update.sh Security/SHA256SUMS Security/verify.sh Security/upstream-auto.sh Security/acme.allowed_signers Security/upstream.sha256 Security/backup-manager Security/safe-archive.py Security/legacy-zip.py Modules/network.py Modules/firewall.sh Modules/resource.py Cfg/nginx.conf Cfg/haproxy.cfg Fls/bbr.sh Modules/deploy.sh Modules/service-manager Modules/config.py Modules/account-status.sh Cdy/menu.zip Cfg/config.json Cfg/xray.conf Cfg/tun.conf Cfg/slowdns.sh Cfg/m-noobz Fls/ssh-sessions.py Fls/ssh-profile.py Fls/ssh-ws-repair Fls/ws Fls/ws.service Fls/limit.sh Fls/xray-backend.py Fls/xray-quota.service Fls/limit-ip Fls/vmess Fls/vless Fls/trojan Fls/shadowsocks Fls/udp-mini Fls/udp-mini-1.service Fls/udp-mini-2.service Fls/udp-mini-3.service Fls/limitvmess.service Fls/limitvless.service Fls/limittrojan.service Fls/limitshadowsocks.service Vpn/openvpn Vpn/vpn.zip Bot/kyt.sh Bot/bot.zip Bot/kyt.zip; do
            if [[ ! -s "$V5_FETCH_DIR/source/$f" ]]; then
                echo "Paket GitHub tidak lengkap: $f. Operasi dibatalkan." >&2; exit 1
            fi
            if [[ $f != Security/SHA256SUMS ]]; then
                awk -v f="$f" '$2==f {n++} END {exit(n!=1)}' "$V5_FETCH_DIR/source/Security/SHA256SUMS" || { echo "Manifest tidak mencakup $f" >&2; exit 1; }
            fi
        done
        (cd "$V5_FETCH_DIR/source" && sha256sum --strict --quiet -c Security/SHA256SUMS)
        bash -n "$V5_FETCH_DIR/source/v5.sh"
        # Download workspace remains private; installed service paths use normal distro permissions.
        umask 022
        bash "$V5_FETCH_DIR/source/v5.sh" "$@"
    )
    exit $?
fi
# Stage 1: verify release before any system changes.
(cd "$V5_ROOT" && sha256sum --strict --quiet -c Security/SHA256SUMS) || { echo 'Integritas paket gagal.' >&2; exit 1; }
source "$V5_ROOT/Security/verify.sh" || exit 1
[[ $EUID == 0 ]] || { echo 'Jalankan sebagai root.' >&2; exit 1; }
# Never reinitialize existing accounts by rerunning the fresh installer.
if [[ -s /etc/xray/config.json || -s /etc/ssh/.ssh.db || -s /etc/vmess/.vmess.db || -s /etc/vless/.vless.db || -s /etc/trojan/.trojan.db || -s /etc/shadowsocks/.shadowsocks.db ]]; then
    echo 'Data instalasi sebelumnya/parsial terdeteksi. Installer tidak menimpa data. Jangan jalankan update.sh jika instalasi belum lengkap; gunakan snapshot bersih.' >&2; exit 1
fi
source "$V5_ROOT/Security/upstream-auto.sh" || exit 1
/usr/bin/python3 -c 'import sys; sys.exit(sys.version_info < (3,9))' || { echo 'Python sistem 3.9+ diperlukan; gunakan Ubuntu 22.04 untuk testing.' >&2; exit 1; }
# Optional early snapshot; not a dependency of the fresh installer.
if [[ ${KIZARU_PREINSTALL_BACKUP:-0} == 1 ]]; then
    install_backup=$(bash "$V5_ROOT/Security/backup-manager" create preinstall) || { echo 'Backup yang diminta gagal.' >&2; exit 1; }
    echo "Backup awal: /var/backups/kizaru/$install_backup"
fi
V5_PREFETCH=$(mktemp -d /tmp/kizaru-payloads.XXXXXXXX) || exit 1
chmod 700 "$V5_PREFETCH"
trap 'rc=$?; rm -rf -- "$V5_PREFETCH"; echo "Installer exit code: $rc; log: ${KIZARU_INSTALL_LOG:-terminal}" >&2' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# Fetch signed/verified executable assets only when the relevant step needs them.
export DEBIAN_FRONTEND=noninteractive
# Bootstrap package manager and basic dependencies
dpkg --configure -a || exit 1
apt-get -f install -y || exit 1
apt-get update || exit 1
apt-get install -y ca-certificates wget curl jq at screen ruby logrotate git openssh-client || exit 1
update-ca-certificates
# Optional cosmetic package; installer must continue if unavailable
apt-get install -y wondershaper lolcat >/dev/null 2>&1 || true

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
ipsaya=$(curl -4 -fsS --connect-timeout 10 --max-time 30 https://ipv4.icanhazip.com) || exit 1
install -d -m 755 /etc/bin || exit 1
printf '%s\n' "$ipsaya" > /etc/bin/.ipvps || exit 1
TIMES="10"
clear
export IP="$ipsaya"
clear
clear
clear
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
MYIP="$ipsaya"
# Direct original license endpoint; no cache. Reject invalid/expired records.
license_text=$(curl -fsS --connect-timeout 10 --max-time 30 https://raw.githubusercontent.com/kizaruvpn/izinsc/main/ip) || { echo 'Server izin tidak dapat diakses.' >&2; exit 1; }
license_line=$(printf '%s\n' "$license_text" | python3 -c 'import sys,datetime,re,ipaddress
ip=str(ipaddress.IPv4Address(sys.argv[1])); rows=[s.split() for s in sys.stdin if len(s.split())>=4 and ip in s.split() and (s.split()[0]==ip or ip in s.split()[3:])]
if len(rows)!=1: sys.exit("Izin IP tidak ditemukan/tidak unik")
name,expiry=rows[0][1:3]
if not re.fullmatch(r"[\w.@-]{1,128}",name): sys.exit("Nama izin tidak valid")
if expiry!="Lifetime" and datetime.date.fromisoformat(expiry)<=datetime.date.today(): sys.exit("Izin kedaluwarsa")
print(name,expiry)' "$MYIP") || exit 1
read -r username expx <<< "$license_line"
printf '%s\n' "$username" >/usr/bin/user
printf '%s\n' "$expx" >/usr/bin/e
exp="$expx"
REPO="https://raw.githubusercontent.com/Dekdoo12/autoscript/main/"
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
printf '%s\n' "$ipsaya" > /etc/xray/ipvps
touch /etc/xray/domain
mkdir -p /var/log/xray
chown www-data.www-data /var/log/xray
chmod +x /var/log/xray
touch /var/log/xray/access.log
touch /var/log/xray/error.log
chown www-data:www-data /var/log/xray/access.log /var/log/xray/error.log
chmod 0640 /var/log/xray/access.log /var/log/xray/error.log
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
timedatectl set-timezone Asia/Jakarta
echo iptables-persistent iptables-persistent/autosave_v4 boolean true | debconf-set-selections
echo iptables-persistent iptables-persistent/autosave_v6 boolean true | debconf-set-selections
print_success "Directory Xray"
if [[ $(cat /etc/os-release | grep -w ID | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/ID//g') == "ubuntu" ]]; then
echo "Setup Dependencies $(cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g')"
apt-get update || return 1
apt-get install -y --no-install-recommends software-properties-common || return 1
apt-get -y install haproxy || return 1
elif [[ $(cat /etc/os-release | grep -w ID | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/ID//g') == "debian" ]]; then
echo "Setup Dependencies For OS Is $(cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g')"
apt-get update || return 1
apt-get -y install haproxy || return 1
else
echo -e " Your OS Is Not Supported ($(cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g') )"
exit 1
fi
}
clear
function nginx_install() {
if [[ $(cat /etc/os-release | grep -w ID | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/ID//g') == "ubuntu" ]]; then
print_install "Setup nginx For OS Is $(cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g')"
apt-get install nginx -y
elif [[ $(cat /etc/os-release | grep -w ID | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/ID//g') == "debian" ]]; then
print_success "Setup nginx For OS Is $(cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g')"
apt -y install nginx
else
echo -e " Your OS Is Not Supported ( ${YELLOW}$(cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g')${FONT} )"
fi
}
function base_package() {
clear
print_install "Menginstall Packet Yang Dibutuhkan"
apt install at -y
apt install zip p7zip-full speedtest-cli pwgen openssl socat cron bash-completion -y
apt install figlet -y
echo "Upgrade sistem penuh dilewati; lakukan terpisah saat maintenance."
apt install ntpdate -y
apt-get clean
# autoremove intentionally skipped during installation to avoid removing required packages
apt-get install -y debconf-utils util-linux bsdextrautils || apt-get install -y debconf-utils util-linux bsdmainutils
apt-get remove --purge exim4 -y
apt-get remove --purge apache2 -y
apt-get install -y --no-install-recommends software-properties-common
echo iptables-persistent iptables-persistent/autosave_v4 boolean true | debconf-set-selections
echo iptables-persistent iptables-persistent/autosave_v6 boolean true | debconf-set-selections
apt-get -y install \
  gawk iptables figlet ruby libxml-parser-perl \
  squid nmap screen curl jq bzip2 gzip coreutils rsyslog iftop htop zip unzip net-tools \
  sed gnupg bc apt-transport-https build-essential dirmngr libxml-parser-perl \
  neofetch lsof openssl fail2ban tmux socat cron logrotate bash-completion \
  ntpdate xz-utils gnupg2 dnsutils lsb-release chrony libnss3-dev libnspr4-dev pkg-config libpam0g-dev \
  libcap-ng-dev libcap-ng-utils libselinux1-dev libcurl4-openssl-dev flex bison make \
  libnss3-tools libevent-dev xl2tpd apt git speedtest-cli p7zip-full libjpeg-dev \
  zlib1g-dev python3 python3-grpcio build-essential nodejs nginx php \
  php-fpm php-cli php-mysql p7zip-full squid libcurl4-openssl-dev lsb-release || return 1
if ! bash "$V5_ROOT/Modules/firewall.sh" managed; then
    apt-get install -y iptables-persistent netfilter-persistent || return 1
else
    echo 'Firewall existing dipertahankan; pastikan port layanan diizinkan oleh administrator.'
fi
apt-get purge -y apache2 stunnel4 stunnel || echo "Paket konflik tidak semuanya terpasang; periksa APT." >&2
systemctl enable --now chrony || return 1
chronyc tracking -v || true
print_success "Packet Yang Dibutuhkan"
}
clear
function pasang_domain() {
echo -e ""
clear
echo -e "    ----------------------------------"
echo -e "   |\e[1;32mPlease Select a Domain Type Below \e[0m|"
echo -e "    ----------------------------------"
echo -e "     \e[1;32m1)\e[0m Your Domain"
echo -e "     \e[1;32m2)\e[0m Random Domain "
echo -e "   ------------------------------------"
read -p "   Please select numbers 1-2 or Any Button(Random) : " host
echo ""
if [[ $host == "1" ]]; then
clear
echo ""
echo ""
echo -e "   \e[1;36m_______________________________$NC"
echo -e "   \e[1;32m      CHANGES DOMAIN $NC"
echo -e "   \e[1;36m_______________________________$NC"
echo -e ""
read -r -p "   INPUT YOUR DOMAIN :   " host1
[[ $host1 =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ && $host1 == *.* && $host1 != *..* ]] || { echo 'Domain tidak valid.' >&2; return 1; }
echo "IP=${host1}" >> /var/lib/kyt/ipvps.conf
echo $host1 > /etc/xray/domain
echo $host1 > /root/domain
echo ".::. KIZARUVPN .::." > /etc/xray/username
echo ""
elif [[ $host == "2" ]]; then
bash "$V5_ROOT/Fls/cf.sh" || return 1
rm -f /root/cf.sh
clear
else
echo "Pilih domain sendiri (1) atau subdomain (2)." >&2
return 1
fi
}
clear
restart_system() {
    # No external telemetry without explicit administrator consent.
    return 0
}
clear
function pasang_ssl() {
clear
print_install "Memasang SSL Pada Domain"
domain=$(cat /etc/xray/domain) || return 1
[[ -n "$domain" ]] || { echo "Domain kosong" >&2; return 1; }
mkdir -p /root/.acme.sh || return 1
if [[ ! -x /root/.acme.sh/acme.sh ]]; then
    local acmework
    kizaru_git_source acme "$V5_PREFETCH/acme" || return 1
    acmework=$(mktemp -d) || return 1
    if ! (set -e; python3 "$V5_ROOT/Security/safe-archive.py" "$V5_PREFETCH/acme" "$acmework" && cd "$acmework" && ./acme.sh --install --home /root/.acme.sh --nocron --noprofile); then rm -rf "$acmework"; return 1; fi
    rm -rf "$acmework"
    # Install normal renewal schedule without enabling automatic code upgrades.
    /root/.acme.sh/acme.sh --install-cronjob --home /root/.acme.sh || return 1
    # Do not immediately replace the verified ACME file with an unpinned upgrade.
fi
local nginx_was=0 haproxy_was=0
systemctl is-active --quiet nginx && nginx_was=1
systemctl is-active --quiet haproxy && haproxy_was=1
if ! (systemctl stop nginx haproxy &&
    /root/.acme.sh/acme.sh --set-default-ca --server letsencrypt &&
    /root/.acme.sh/acme.sh --issue -d "$domain" --standalone -k ec-256 --force &&
    (umask 077; /root/.acme.sh/acme.sh --installcert -d "$domain" --fullchainpath /etc/xray/xray.crt --keypath /etc/xray/xray.key --ecc) &&
    test -s /etc/xray/xray.crt && test -s /etc/xray/xray.key && chmod 600 /etc/xray/xray.key); then
    (( nginx_was == 0 )) || systemctl start nginx || true
    (( haproxy_was == 0 )) || systemctl start haproxy || true
    echo 'SSL gagal; periksa DNS domain, port 80, log ACME dan log installer.' >&2
    return 1
fi
print_success "SSL Certificate"
}
function make_folder_xray() {
rm -rf /etc/vmess/.vmess.db
rm -rf /etc/vless/.vless.db
rm -rf /etc/trojan/.trojan.db
rm -rf /etc/shadowsocks/.shadowsocks.db
rm -rf /etc/ssh/.ssh.db
rm -rf /etc/bot/.bot.db
mkdir -p /etc/bot
mkdir -p /etc/xray
mkdir -p /etc/vmess
mkdir -p /etc/vless
mkdir -p /etc/trojan
mkdir -p /etc/shadowsocks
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
chown www-data:www-data /var/log/xray/access.log /var/log/xray/error.log
chmod 0640 /var/log/xray/access.log /var/log/xray/error.log
touch /etc/vmess/.vmess.db
touch /etc/vless/.vless.db
touch /etc/trojan/.trojan.db
touch /etc/shadowsocks/.shadowsocks.db
touch /etc/ssh/.ssh.db
touch /etc/bot/.bot.db
echo "& plughin Account" >>/etc/vmess/.vmess.db
echo "& plughin Account" >>/etc/vless/.vless.db
echo "& plughin Account" >>/etc/trojan/.trojan.db
echo "& plughin Account" >>/etc/shadowsocks/.shadowsocks.db
echo "& plughin Account" >>/etc/ssh/.ssh.db
}
function fetch_core_assets(){
    local tag
    echo 'Mengunduh core Xray dan GeoData terverifikasi...'
    tag=$(kizaru_geo_tag) || return 1
    kizaru_fetch xray-release https://github.com/XTLS/Xray-core/releases/download/v1.8.24/Xray-linux-64.zip "$V5_PREFETCH/xray-release" || return 1
    kizaru_fetch geosite "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/download/$tag/geosite.dat" "$V5_PREFETCH/geosite" || return 1
    kizaru_fetch geoip "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/download/$tag/geoip.dat" "$V5_PREFETCH/geoip" || return 1
}
function install_xray() {
clear
print_install "Core Xray 1.8.24 Latest Version"
domainSock_dir="/run/xray";! [ -d $domainSock_dir ] && mkdir  $domainSock_dir
chown www-data.www-data $domainSock_dir
# Keep original Xray version; verify the actual release binary, not a moving installer script.
local xrwork
xrwork=$(mktemp -d) || return 1
if ! (set -e; cp "$V5_PREFETCH/xray-release" "$xrwork/xray.zip" && unzip -p "$xrwork/xray.zip" xray > "$xrwork/xray" && test -s "$xrwork/xray" && install -m 755 "$xrwork/xray" /usr/local/bin/xray && install -d -m 755 /usr/local/share/xray); then rm -rf "$xrwork"; return 1; fi
rm -rf "$xrwork"
install -m 644 "$V5_PREFETCH/geosite" /usr/local/share/xray/geosite.dat || return 1
chmod 644 /usr/local/share/xray/geosite.dat
install -m 644 "$V5_PREFETCH/geoip" /usr/local/share/xray/geoip.dat || return 1
chmod 644 /usr/local/share/xray/geoip.dat
install -m 644 "$V5_ROOT/Cfg/config.json" /etc/xray/config.json || return 1
python3 "$V5_ROOT/Modules/config.py" shadow /etc/xray/config.json off --template "$V5_ROOT/Cfg/config.json" || return 1
/usr/bin/python3 "$V5_ROOT/Fls/xray-backend.py" prepare-config /etc/xray/config.json || return 1
chown root:www-data /etc/xray/config.json && chmod 640 /etc/xray/config.json || return 1
kizaru_asset Fls/runn.service /etc/systemd/system/runn.service 644 || return 1
domain=$(cat /etc/xray/domain)
IPVS=$(cat /etc/xray/ipvps)
print_success "Core Xray 1.8.24 Latest Version"
clear
curl -s ipinfo.io/city >>/etc/xray/city
curl -s ipinfo.io/org | cut -d " " -f 2-10 >>/etc/xray/isp
print_install "Memasang Konfigurasi Packet"
kizaru_asset Cfg/haproxy.cfg /etc/haproxy/haproxy.cfg 644 || return 1
install -m 644 "$V5_ROOT/Cfg/xray.conf" /etc/nginx/conf.d/xray.conf || return 1
python3 "$V5_ROOT/Modules/config.py" nginx-ss /etc/nginx/conf.d/xray.conf off || return 1
python3 "$V5_ROOT/Modules/config.py" nginx-ovpn /etc/nginx/conf.d/xray.conf off || return 1
sed -i "s/xxx/${domain}/g" /etc/haproxy/haproxy.cfg
sed -i "s/xxx/${domain}/g" /etc/nginx/conf.d/xray.conf
kizaru_asset Cfg/nginx.conf /etc/nginx/nginx.conf 644 || return 1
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
RuntimeDirectory=kizaru-xray-api
RuntimeDirectoryMode=0700
RuntimeDirectoryPreserve=no
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
Environment=XRAY_LOCATION_ASSET=/usr/local/share/xray
ExecStart=/usr/local/bin/xray run -config /etc/xray/config.json
Restart=on-failure
RestartSec=5s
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
kizaru_asset Fls/password /etc/pam.d/common-password 644 || return 1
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
ln -fs /usr/share/zoneinfo/Asia/Jakarta /etc/localtime
print_success "Password SSH"
}
function install_quota(){
clear
print_install "Memasang Service limit Quota (Xray Core)"
KIZARU_DYNAMIC_FRESH=1 bash "$V5_ROOT/Fls/limit.sh" || return 1
print_success "files Quota Service"
}
clear
function ins_SSHD(){
clear
print_install "Memasang SSHD"
# Validate candidate before replacing the currently usable SSH configuration.
install -d -m 755 /run/sshd || return 1
# Banner must exist before validation/reload.
kizaru_asset Bnr/issue.net /etc/banner.txt 644 || return 1
sshd -t -f "$V5_ROOT/Fls/sshd" || return 1
kizaru_asset Fls/sshd /etc/ssh/sshd_config 600 || return 1
sshd -t || return 1
# Configuration was validated above; reload rather than restart active daemon.
if systemctl is-active --quiet ssh; then systemctl reload ssh || return 1
else systemctl start ssh || return 1; fi
print_success "SSHD"
}
clear
function ins_dropbear(){
clear
print_install "Menginstall Dropbear"
apt-get install dropbear -y || return 1
kizaru_asset Cfg/dropbear.conf /etc/default/dropbear 644 || return 1
chmod +x /etc/default/dropbear
echo "KizaruVpn Server" > /etc/handeling
echo "Yellow" >> /etc/handeling
print_success "Dropbear"
}
clear
function ins_vnstat(){
clear
print_install "Menginstall Vnstat"
NET=$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')
[ -z "$NET" ] && NET=$(ls /sys/class/net 2>/dev/null | grep -v '^lo$' | head -n1)
apt-get install -y vnstat || return 1
# Use distro-signed vnStat v2; retain the database, avoid make/install over APT.
[[ -n "$NET" && -d /sys/class/net/$NET ]] || return 1
systemctl enable --now vnstat || return 1
if ! vnstat --dbiflist 1 | grep -Fxq -- "$NET"; then
    vnstat --add -i "$NET" || return 1
    # A newly added interface may require one restart depending on distro config.
    systemctl restart vnstat || return 1
fi
print_success "Vnstat"
}
function ins_backup(){
    print_install "Memasang Backup Server"
    install -d -m 700 /root/.config/rclone || return 1
    apt-get install -y rclone || echo 'rclone opsional tidak tersedia; backup lokal tetap tersedia.' >&2
    # No external source/credential required for default backup.
    apt-get install -y wondershaper || echo 'Wondershaper opsional tidak tersedia.' >&2
    touch /home/files || return 1
    print_success "Backup Server"
}
function ins_swab(){
clear
print_install "Memeriksa Swap sesuai RAM dan disk"
gotop_latest="$(curl -s https://api.github.com/repos/xxxserxxx/gotop/releases | grep tag_name | sed -E 's/.*"v(.*)".*/\1/' | head -n 1)"
gotop_link="https://github.com/xxxserxxx/gotop/releases/download/v$gotop_latest/gotop_v"$gotop_latest"_linux_amd64.deb"
if kizaru_pin gotop >/dev/null 2>&1; then
    local gotopwork; gotopwork=$(mktemp -d) || return 1
    if kizaru_fetch gotop "$gotop_link" "$gotopwork/gotop.deb"; then dpkg -i "$gotopwork/gotop.deb" >/dev/null 2>&1 || echo 'gotop gagal dipasang.'; fi
    rm -rf "$gotopwork"
else echo 'gotop dilewati: hash terpercaya belum tersedia.'; fi
# Swap is optional; existing swap/zram/fstab entries are never reformatted.
install -m 755 "$V5_ROOT/Security/backup-manager" /usr/local/sbin/kizaru-backup || return 1
python3 "$V5_ROOT/Modules/resource.py" swap-ensure || echo 'Swap tidak dapat disiapkan; periksa manual.' >&2
bash "$V5_ROOT/Fls/bbr.sh" || return 1
print_success "Swap / BBR"
}
function ins_Fail2ban(){
clear
print_install "Menginstall Fail2ban"
clear
sed -i 's@DROPBEAR_BANNER=""@DROPBEAR_BANNER="/etc/banner.txt"@g' /etc/default/dropbear
kizaru_asset Bnr/issue.net /etc/banner.txt 644 || return 1
bash "$V5_ROOT/Fls/setrsyslog.sh" || return 1
# Fresh install only: preserve password login and all SSH ports; protect direct ports.
install -d -m 755 /etc/fail2ban/jail.d || return 1
cat >/etc/fail2ban/jail.d/90-kizaru-ssh.local <<'JAIL'
[sshd]
enabled = true
port = 22,2222,2223
ignoreip = 127.0.0.0/8 ::1
JAIL
if [[ -r /etc/fail2ban/filter.d/dropbear.conf && -f /var/log/auth.log ]]; then
    cat >>/etc/fail2ban/jail.d/90-kizaru-ssh.local <<'JAIL'

[dropbear]
enabled = true
port = 109,143
ignoreip = 127.0.0.0/8 ::1
logpath = /var/log/auth.log
backend = auto
JAIL
fi
fail2ban-client -t || return 1
print_success "Fail2ban"
}
function ins_epro(){
clear
print_install "Menginstall ePro WebSocket Proxy"
kizaru_asset Fls/ws /usr/bin/ws 755 || return 1
install -m 644 "$V5_ROOT/Cfg/tun.conf" /usr/bin/tun.conf || return 1
python3 "$V5_ROOT/Modules/config.py" tun /usr/bin/tun.conf off || return 1
kizaru_asset Fls/ws.service /etc/systemd/system/ws.service 644 || return 1
systemctl daemon-reload || return 1
systemctl enable --now ws || return 1
kizaru_asset Fls/ftvpn /usr/sbin/ftvpn 755 || return 1
chmod +x /usr/sbin/ftvpn
bash "$V5_ROOT/Modules/firewall.sh" legacy-filter || return 1
cd
apt autoclean -y >/dev/null 2>&1
# autoremove intentionally skipped during installation
print_success "ePro WebSocket Proxy"

}
function ins_restart(){
clear
print_install "Restarting  All Packet"
/etc/init.d/nginx restart || return 1
/etc/init.d/dropbear restart || return 1
/etc/init.d/fail2ban restart || return 1
systemctl restart haproxy || return 1
systemctl daemon-reload || return 1
systemctl enable --now nginx || return 1
systemctl enable --now xray || return 1
systemctl enable --now rc-local || return 1
systemctl enable --now dropbear || return 1
systemctl enable --now cron || return 1
systemctl enable --now haproxy || return 1
systemctl enable --now ws || return 1
systemctl enable --now fail2ban || return 1
cd
rm -f /root/openvpn
rm -f /root/key.pem
rm -f /root/cert.pem
print_success "All Packet"
}
function menu(){
clear
print_install "Memasang Menu Packet"
apt-get install -y p7zip-full || return 1
local menutmp f
menutmp=$(mktemp -d) || return 1
if ! (cd "$menutmp" || exit 1; 7z x -y -bd -pHeyHeyMauDecryptYaAwokawok "$V5_LOCAL_MENU" >/dev/null || exit 1; [[ -d menu && ! -L menu ]] || exit 1; if find menu -mindepth 1 -maxdepth 1 ! -type f | grep -q .; then exit 1; fi; for f in menu/*; do install -m 755 "$f" "/usr/local/sbin/${f##*/}" || exit 1; done); then
    rm -rf -- "$menutmp"; return 1
fi
rm -rf -- "$menutmp"
install -m 755 "$V5_ROOT/Cfg/m-noobz" /usr/local/sbin/m-noobz || return 1
bash "$V5_ROOT/Modules/deploy.sh" || return 1
}

function profile(){
clear
cat >/root/.profile <<'EOF'
if [ "$BASH" ]; then
if [ -f ~/.bashrc ]; then
. ~/.bashrc
fi
fi
mesg n || true
# KIZARU STORE VPN: ketik menu untuk membuka panel.
EOF

chmod 644 /root/.profile
# Stage 6: scoped backup, no automatic reboot, no minute log truncation.
/usr/local/sbin/kizaru-resource fresh || return 1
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
exit 0
EOF
chmod +x /etc/rc.local
print_success "Menu Packet"
}
function enable_services(){
clear
print_install "Enable Service"
systemctl daemon-reload || return 1
systemctl enable --now rc-local || return 1
systemctl enable --now cron || return 1
systemctl restart nginx || return 1
systemctl restart xray || return 1
systemctl restart haproxy || return 1
for unit in xray nginx haproxy ws dropbear xray-quota; do systemctl is-active --quiet "$unit" || return 1; done
print_success "Enable Service"
clear
}
function instal(){
clear
first_setup || { print_error "Setup dependencies gagal"; exit 1; }
pasang_domain || { print_error "pasang_domain gagal"; exit 1; }
nginx_install || { print_error "Nginx gagal"; exit 1; }
base_package || { print_error "base_package gagal"; exit 1; }
if declare -F password_default >/dev/null 2>&1; then
  password_default
fi
fetch_core_assets || { print_error "Download Xray/GeoData gagal"; exit 1; }
pasang_ssl || { print_error "SSL gagal; instalasi dihentikan"; exit 1; }
make_folder_xray || { print_error "Pembuatan database awal gagal"; exit 1; }
install_xray || { print_error "Konfigurasi SSL/Proxy gagal; instalasi dihentikan"; exit 1; }
ssh || { print_error "ssh gagal"; exit 1; }
install_quota || { print_error "Pemasangan kuota gagal"; exit 1; }
ins_SSHD || { print_error "ins_SSHD gagal"; exit 1; }
ins_dropbear || { print_error "ins_dropbear gagal"; exit 1; }
ins_vnstat || { print_error "ins_vnstat gagal"; exit 1; }
ins_backup || { print_error "ins_backup gagal"; exit 1; }
ins_swab || { print_error "ins_swab gagal"; exit 1; }
ins_Fail2ban || { print_error "ins_Fail2ban gagal"; exit 1; }
ins_epro || { print_error "Konfigurasi WebSocket gagal"; exit 1; }
ins_restart || { print_error "Restart service gagal"; exit 1; }
menu || { print_error "Pemasangan menu gagal"; exit 1; }
profile || { print_error "Konfigurasi resource gagal"; exit 1; }
enable_services || { print_error "Validasi service gagal"; exit 1; }
/usr/local/sbin/kizaru-xray dynamic-check || { print_error "Endpoint API privat gagal; periksa status Xray"; exit 1; }
echo "Profil default: SSH + Xray (VMess, VLESS, Trojan). Modul tambahan OFF."
if [[ -t 0 ]]; then
  read -r -p "Atur layanan opsional sekarang? [y/N]: " v5_optional
  if [[ $v5_optional == y || $v5_optional == Y ]]; then service-manager; fi
fi
restart_system
}
instal
echo ""
rm -rf /root/menu
rm -rf /root/domain
secs_to_human "$(($(date +%s) - ${start}))"
hostnamectl set-hostname "$username" || echo "Hostname tidak diubah." >&2
LOCAL_IP="127.0.1.1"
if ! grep -Fq -- "$username" /etc/hosts; then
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
if [[ -t 0 ]]; then
  read -r -p "Reboot VPS sekarang jika diperlukan? [y/N]: " reboot_now
  if [[ $reboot_now == y || $reboot_now == Y ]]; then reboot; fi
fi

