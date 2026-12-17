#!/bin/bash
export DEBIAN_FRONTEND=noninteractive

# Report stage state only; do not persist command text, credentials or tokens.
declare -A INSTALL_STATUS
declare -a INSTALL_ROWS
INSTALL_FAILED=0
INSTALL_SKIPPED=0
INSTALL_OK=0
INSTALL_WARN=0
INSTALL_RECOVERED=0
INSTALL_FINISHED=0
INSTALL_REPORT=
INSTALL_FATAL=
INSTALL_STARTED=$(date +%s)
if [[ $EUID == 0 ]]; then
    INSTALL_REPORT=$(umask 077; mktemp /var/log/autoscript-install.XXXXXX.log) || INSTALL_REPORT=
fi
install_note() {
    printf '%s\n' "$*"
    if [[ -n $INSTALL_REPORT ]]; then printf '%s\n' "$*" >>"$INSTALL_REPORT" || :; fi
}
install_result() {
    local label=$1 status=$2 detail=${3:-}
    INSTALL_STATUS["$label"]=$status
    INSTALL_ROWS+=("$status | $label${detail:+ | $detail}")
    case "$status" in OK) ((INSTALL_OK+=1));; GAGAL) ((INSTALL_FAILED+=1));; DILEWATI) ((INSTALL_SKIPPED+=1));; PERINGATAN) ((INSTALL_WARN+=1));; esac
    install_note "$status | $label${detail:+ | $detail}"
}
install_error() {
    local rc=$1 line=$2
    ((STEP_ERRORS+=1))
    STEP_LAST_RC=$rc
    install_note "  Peringatan: kode $rc pada baris $line (tahap $STEP_NAME)"
    return 0
}
run_step() {
    local label=$1 rc STEP_ERRORS=0 STEP_LAST_RC=0 STEP_NAME=$1
    shift
    install_note ">>> $label"
    # Deliberately not an if/|| invocation: ERR can see unchecked failures inside functions.
    set -E
    trap 'install_error "$?" "$LINENO"' ERR
    "$@"
    rc=$?
    trap - ERR
    set +E
    if ((rc || STEP_ERRORS)); then
        install_result "$label" GAGAL "kode ${STEP_LAST_RC:-$rc}; return $rc; error terdeteksi $STEP_ERRORS"
    else
        install_result "$label" OK
    fi
    return 0
}
run_after() {
    local label=$1 dependency=$2
    shift 2
    if [[ ${INSTALL_STATUS[$dependency]:-} != OK ]]; then
        install_result "$label" DILEWATI "prasyarat $dependency belum berhasil"
    else
        run_step "$label" "$@"
    fi
    return 0
}
# Only a verified recovery may clear a previously failed stage.
mark_recovered() {
    local label=$1 i
    [[ ${INSTALL_STATUS[$label]:-} == GAGAL ]] || return 0
    for i in "${!INSTALL_ROWS[@]}"; do
        if [[ ${INSTALL_ROWS[$i]} == "GAGAL | $label | "* ]]; then
            INSTALL_ROWS[$i]="DIPULIHKAN | $label | fixxray.sh berhasil; verifikasi lulus"
            INSTALL_STATUS["$label"]=OK
            ((INSTALL_FAILED-=1, INSTALL_RECOVERED+=1))
            install_note "${INSTALL_ROWS[$i]}"
            return 0
        fi
    done
    return 1
}
fatal_install() {
    INSTALL_FATAL=$*
    install_result "Pemeriksaan awal" GAGAL "$INSTALL_FATAL"
    exit 1
}
finish_install() {
    local rc=$? line ans
    trap - EXIT ERR
    if (( ! INSTALL_FINISHED )) && [[ -z $INSTALL_FATAL ]]; then
        install_result "Installer terhenti" GAGAL "kode $rc"
    fi
    install_note ""
    install_note "========== RINGKASAN INSTALASI =========="
    for line in "${INSTALL_ROWS[@]}"; do install_note "$line"; done
    install_note "Berhasil: $INSTALL_OK | Dipulihkan: $INSTALL_RECOVERED | Gagal: $INSTALL_FAILED | Dilewati: $INSTALL_SKIPPED | Peringatan: $INSTALL_WARN"
    if [[ -n $INSTALL_REPORT ]]; then printf 'Ringkasan tersimpan: %s\n' "$INSTALL_REPORT"; fi
    if (( INSTALL_FINISHED && ! INSTALL_FAILED && ! INSTALL_SKIPPED && rc == 0 )); then
        install_note "INSTALASI SELESAI - semua tahap berhasil atau dipulihkan."
        if [[ -t 0 && -t 1 ]]; then
            read -rp "Reboot VPS sekarang? [y/N]: " ans || :
            if [[ $ans == y || $ans == Y ]]; then reboot || install_note "Reboot gagal; lakukan manual."; fi
        fi
    else
        install_note "INSTALASI BELUM LENGKAP - jangan anggap semua service siap; tidak reboot otomatis."
        rc=1
        if [[ -t 0 && -t 1 ]]; then
            read -rp "Tekan Enter setelah membaca ringkasan untuk menutup installer..." ans || :
        fi
    fi
    exit "$rc"
}
trap finish_install EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Retry each package only if the grouped transaction fails; missing packages do not block others.
install_packages() {
    local pkg rc=0
    local -a apt_opts=()
    if [[ ${1:-} == --no-install-recommends ]]; then apt_opts+=("$1"); shift; fi
    if apt-get install -y "${apt_opts[@]}" "$@"; then return 0; fi
    for pkg in "$@"; do
        if ! apt-get install -y "${apt_opts[@]}" "$pkg"; then
            install_note "  Paket gagal: $pkg"
            rc=1
        fi
    done
    return "$rc"
}
if [[ $EUID -ne 0 ]]; then fatal_install "Jalankan sebagai root."; fi
if [[ $(uname -m) != x86_64 ]]; then fatal_install "Arsitektur yang didukung: x86_64."; fi
[[ -r /etc/os-release ]] || { fatal_install "Identitas OS tidak tersedia."; }
. /etc/os-release
case "$ID:${VERSION_ID:-}" in
    ubuntu:20.04|ubuntu:22.04|ubuntu:24.04|debian:11|debian:12|debian:13) ;;
    ubuntu:*|debian:*) echo "Peringatan: $PRETTY_NAME di luar target kompatibilitas." ;;
    *) fatal_install "Hanya Debian dan Ubuntu didukung." ;;
esac
# Check systemd before touching packages, firewall or accounts. Degraded is allowed.
command -v systemctl >/dev/null && timeout 8 systemctl show -p Version --value >/dev/null 2>&1 || { fatal_install "systemd tidak dapat diakses. Gunakan VPS dengan systemd aktif."; }
if [[ $(systemd-detect-virt 2>/dev/null) == openvz ]]; then fatal_install "OpenVZ tidak didukung."; fi
command -v flock >/dev/null || { fatal_install "util-linux/flock diperlukan."; }
mkdir -p /run/lock || fatal_install "Tidak dapat membuat direktori lock."
# Refuse destructive reinstall before changing any system settings or packages.
exec 9>/run/lock/autoscript-install.lock || fatal_install "Tidak dapat membuka lock."
flock -n 9 || { fatal_install "Instalasi lain sedang berjalan."; }
[[ ! -e /run/autoscript-reboot-requested && ! -L /run/autoscript-reboot-requested ]] || fatal_install "Reboot VPS masih menunggu."
for pending in /var/lib/autoscript-update/txn-*/IN_PROGRESS; do
    [[ ! -e "$pending" && ! -L "$pending" ]] || fatal_install "Update lama belum tuntas; periksa salinan program sebelum instalasi."
done
for existing in /etc/autoscript-optional/repo /etc/xray/config.json /etc/xray/.lock.db /etc/ssh/.ssh.db /etc/vmess/.vmess.db /etc/vless/.vless.db /etc/trojan/.trojan.db /etc/bot/.bot.db /usr/local/sbin/optional-features; do
    if [[ -e "$existing" || -L "$existing" ]]; then
        fatal_install "Instalasi lama terdeteksi ($existing). Data tidak diubah. Gunakan UPDATE SCRIPT di README.md."
    fi
done
[[ ! -w /proc/sys/net/ipv6/conf/all/disable_ipv6 ]] || echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6
# Bootstrap package manager and basic dependencies
run_step "DPKG configure" dpkg --configure -a
run_step "APT repair" apt-get -f install -y
run_step "APT update" apt-get update
run_step "Paket bootstrap" install_packages ca-certificates wget curl jq at screen ruby python3 util-linux iproute2 procps unzip
run_step "CA certificates" update-ca-certificates
# Optional cosmetic package; installer must continue if unavailable
for pkg in wondershaper lolcat; do
    apt-get install -y "$pkg" >/dev/null 2>&1 || install_result "Paket tambahan $pkg" PERINGATAN "Paket kosmetik tidak tersedia"
done
gem install lolcat >/dev/null 2>&1 || install_result "Gem lolcat" PERINGATAN "Paket kosmetik tidak tersedia"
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
ipsaya=$(wget --timeout=10 --tries=2 -qO- https://ipinfo.io/ip)
save_ip() { mkdir -p /etc/bin && printf "%s\n" "$ipsaya" > /etc/bin/.ipvps; }
run_step "Simpan IP VPS" save_ip
TIMES="10"
BOTKEY_LOAD_OK=0
if botkey_config=$(wget --timeout=10 --tries=2 -qO- "https://raw.githubusercontent.com/Dekdoo12/autoscript/main/Fls/botkey"); then
    if eval "$botkey_config"; then BOTKEY_LOAD_OK=1; fi
fi
unset botkey_config
URL="https://api.telegram.org/bot$KEY/sendMessage"
clear
export IP=$( curl -sS --connect-timeout 8 --max-time 15 icanhazip.com )
clear
clear && clear && clear
clear;clear;clear
echo -e "${YELLOW}----------------------------------------------------------${NC}"
echo -e "\033[96;1m              WELCOME TO SRICPT  KIZARU STORE VPN             \033[0m"
echo -e "${YELLOW}----------------------------------------------------------${NC}"
echo ""
sleep 3
echo -e "${OK} Architecture: $(uname -m)"
echo -e "${OK} Operating System: ${PRETTY_NAME:-$ID}"
if [[ $ipsaya == "" ]]; then
echo -e "${ERROR} IP Address ( ${RED}Not Detected${NC} )"
else
echo -e "${OK} IP Address ( ${green}$IP${NC} )"
fi
echo ""
read -p "$( echo -e "Press ${GRAY}[ ${NC}${green}Enter${NC} ${GRAY}]${NC} For Starting Installation") "
echo ""
clear
red='\e[1;31m'
green='\e[0;32m'
NC='\e[0m'
MYIP=$(curl -sS --connect-timeout 8 --max-time 15 ipv4.icanhazip.com)
echo -e "\e[32mloading...\e[0m"
clear
MYIP=$(curl -sS --connect-timeout 8 --max-time 15 ipv4.icanhazip.com)
echo -e "\e[32mloading...\e[0m"
clear
clear
rm -f /usr/bin/user
username=$(curl -fsS --connect-timeout 10 --max-time 20 https://raw.githubusercontent.com/kizaruvpn/izinsc/main/ip | grep $MYIP | awk '{print $2}')
echo "$username" >/usr/bin/user
expx=$(curl -fsS --connect-timeout 10 --max-time 20 https://raw.githubusercontent.com/kizaruvpn/izinsc/main/ip | grep $MYIP | awk '{print $3}')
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
Exp1=$(curl -fsS --connect-timeout 10 --max-time 20 https://raw.githubusercontent.com/kizaruvpn/izinsc/main/ip | grep $MYIP | awk '{print $4}')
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
if [[ 0 -eq $? && ${STEP_ERRORS:-0} == 0 ]]; then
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
prepare_xray_dirs() {
print_install "Membuat direktori xray"
mkdir -p /etc/xray
printf "%s\n" "$ipsaya" > /etc/xray/ipvps
touch /etc/xray/domain
mkdir -p /var/log/xray
chown www-data.www-data /var/log/xray
chmod +x /var/log/xray
touch /var/log/xray/access.log
touch /var/log/xray/error.log
chown www-data:www-data /var/log/xray/access.log /var/log/xray/error.log || return 1
chmod 640 /var/log/xray/access.log /var/log/xray/error.log || return 1
mkdir -p /var/lib/kyt >/dev/null 2>&1
}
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
export IP=$( curl -sS --connect-timeout 8 --max-time 15 ipv4.icanhazip.com )
function first_setup(){
local rc=0
timedatectl set-timezone Asia/Jakarta || rc=1
echo "Setup Dependencies $PRETTY_NAME"
apt-get update || rc=1
install_packages haproxy || rc=1
return "$rc"
}
clear
function nginx_install() {
print_install "Setup nginx For OS Is $PRETTY_NAME"
apt-get install nginx -y || return 1
}
function base_package() {
local rc=0
clear
print_install "Menginstall Packet Yang Dibutuhkan"
install_packages at zip unzip pwgen openssl socat cron bash-completion figlet || rc=1
# Do not perform an unsolicited full distro upgrade during script installation.
# autoremove intentionally skipped during installation to avoid removing required packages
apt-get install -y debconf-utils util-linux bsdextrautils || apt-get install -y debconf-utils util-linux bsdmainutils || rc=1
apt-get remove --purge exim4 -y
apt-get remove --purge ufw firewalld apache2 -y
apt-get install -y --no-install-recommends software-properties-common || install_result "software-properties-common" PERINGATAN "Paket tambahan dilewati"
echo iptables-persistent iptables-persistent/autosave_v4 boolean true | debconf-set-selections
echo iptables-persistent iptables-persistent/autosave_v6 boolean true | debconf-set-selections
install_packages rsyslog python3-systemd || rc=1
# Fresh install: use native journal backend when available, without replacing custom jail files.
if systemctl is-active --quiet systemd-journald.service; then
    install -d -m 755 /etc/fail2ban/jail.d || rc=1
    [[ -e /etc/fail2ban/jail.d/90-autoscript-ssh.local ]] || printf "[sshd]\nbackend = systemd\n" >/etc/fail2ban/jail.d/90-autoscript-ssh.local || rc=1
fi
# Keep essential dependencies; avoid the generic php meta-package (Apache backend).
# PHP-FPM is the explicit PHP backend, with no recommended web server pulled in.
install_packages \
  gawk iptables iptables-persistent netfilter-persistent ruby libxml-parser-perl \
  squid nmap screen curl jq bzip2 gzip coreutils rsyslog logrotate iftop htop net-tools \
  sed gnupg bc apt-transport-https build-essential dirmngr \
  lsof openssl fail2ban tmux socat cron bash-completion \
  xz-utils dnsutils lsb-release chrony libnss3-dev libnspr4-dev pkg-config libpam0g-dev \
  libcap-ng-dev libcap-ng-utils libselinux1-dev libcurl4-openssl-dev flex bison make \
  libnss3-tools libevent-dev xl2tpd apt git libjpeg-dev \
  zlib1g-dev python3 python3-venv nodejs nginx python3-systemd openssh-server || rc=1
install_packages --no-install-recommends php-fpm php-cli php-mysql || rc=1
for pkg in neofetch speedtest-cli shc p7zip-full; do
    apt-get install -y "$pkg" >/dev/null 2>&1 || install_result "Paket tambahan $pkg" PERINGATAN "Paket tambahan dilewati"
done
apt purge -y stunnel4 stunnel
if [[ $(dpkg-query -W -f='${Status}' apache2 2>/dev/null) == 'install ok installed' ]]; then
    install_result "Apache2" PERINGATAN "Paket Apache2 masih terpasang; periksa potensi konflik port 80"
fi
systemctl enable chrony --now || rc=1
chronyc sourcestats -v
chronyc tracking -v
return "$rc"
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
    local license_info usrsc expsc timezone body response error_code
    # Existing bot key/chat ID are unchanged. Missing configuration is not a send failure.
    if [[ ${BOTKEY_LOAD_OK:-0} != 1 ]]; then
        echo "Notifikasi instalasi: konfigurasi bot gagal dimuat." >&2
        return 1
    fi
    if [[ -z ${KEY:-} || -z ${CHATID:-} ]]; then
        return 2
    fi
    # Fetch license information once; failure does not prevent a notification.
    license_info=$(wget --timeout=10 --tries=2 -qO- https://raw.githubusercontent.com/kizaruvpn/izinsc/main/ip) || license_info=
    usrsc=$(awk -v ip="$ipsaya" '{for(i=1;i<=NF;i++) if($i==ip){print $2; exit}}' <<< "$license_info")
    expsc=$(awk -v ip="$ipsaya" '{for(i=1;i<=NF;i++) if($i==ip){print $3; exit}}' <<< "$license_info")
    timezone=$(printf '%(%H:%M:%S)T')
    printf -v body '%s\n' '────────────────────' '🟢 NOTIFICATIONS INSTALL 🟢' '────────────────────' \
        "ID     : ${usrsc:-N/A}" "Domain : $domain" "Date   : $TIME" "Time   : $timezone" \
        "Ip vps : $ipsaya" "Exp Sc : ${expsc:-N/A}" '────────────────────' 'Automatic Notification from Github'
    # URL-encode values, do not print the token or raw response, and verify Telegram's JSON.
    if ! response=$(curl -sS --connect-timeout 5 --max-time "${TIMES:-10}" \
        --data-urlencode "chat_id=$CHATID" --data-urlencode "disable_web_page_preview=true" \
        --data-urlencode "text=$body" "$URL" 2>/dev/null); then
        echo "Notifikasi instalasi: koneksi Telegram gagal atau timeout." >&2
        return 1
    fi
    if jq -e '.ok == true' >/dev/null 2>&1 <<< "$response"; then return 0; fi
    error_code=$(jq -r '.error_code | select(type == "number")' 2>/dev/null <<< "$response") || error_code=
    echo "Notifikasi instalasi: respons Telegram gagal (kode ${error_code:-tidak valid})." >&2
    return 1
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
repo_get Fls/runn.service /etc/systemd/system/runn.service || return 1
domain=$(cat /etc/xray/domain)
IPVS=$(cat /etc/xray/ipvps)
print_success "Core Xray 1.8.24"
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
return 0
}
function install_proxy(){
 domain=$(cat /etc/xray/domain) || return 1
 valid_domain "$domain" || return 1
clear
curl -fsS --max-time 15 https://ipinfo.io/city >>/etc/xray/city || install_result "Info lokasi" PERINGATAN "Tidak tersedia"
local org
if org=$(curl -fsS --max-time 15 https://ipinfo.io/org); then printf "%s\n" "$org" | cut -d " " -f 2-10 >>/etc/xray/isp; else install_result "Info ISP" PERINGATAN "Tidak tersedia"; fi
print_install "Memasang Konfigurasi Packet"
repo_get Cfg/haproxy.cfg /etc/haproxy/haproxy.cfg || return 1
repo_get Cfg/xray.conf /etc/nginx/conf.d/xray.conf || return 1
sed -i "s/xxx/${domain}/g" /etc/haproxy/haproxy.cfg
sed -i "s/xxx/${domain}/g" /etc/nginx/conf.d/xray.conf
repo_get Cfg/nginx.conf /etc/nginx/nginx.conf || return 1
test -s /etc/xray/xray.crt && test -s /etc/xray/xray.key || { echo "SSL belum tersedia" >&2; return 1; }
(umask 077; cat /etc/xray/xray.crt /etc/xray/xray.key > /etc/haproxy/hap.pem.new) && chmod 600 /etc/haproxy/hap.pem.new && mv -f /etc/haproxy/hap.pem.new /etc/haproxy/hap.pem || return 1
nginx -t && haproxy -c -f /etc/haproxy/haproxy.cfg || return 1
}
function ssh(){
clear
print_install "Memasang Password SSH"
local pamtmp; pamtmp=$(mktemp) || return 1
if ! repo_get Fls/password "$pamtmp" || ! install -m 644 "$pamtmp" /etc/pam.d/common-password; then rm -f "$pamtmp"; return 1; fi
rm -f "$pamtmp"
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
verify_core_quota() {
    local unit rc=0
    for unit in limitvmess limitvless limittrojan; do
        if systemctl is-enabled --quiet "$unit.service" && systemctl is-active --quiet "$unit.service"; then
            echo "$unit.service: aktif dan enabled"
        else
            echo "$unit.service: belum aktif atau belum enabled" >&2
            rc=1
        fi
    done
    return "$rc"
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
(cd /bin && git clone https://github.com/magnific0/wondershaper.git && cd wondershaper && make install)
cd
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
print_success "Backup Server"
}
clear
install_firewall_rules() {
    repo_get Fls/ipserver /etc/ipserver && bash /etc/ipserver
}
function ins_swab(){
local rc=0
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
            else echo "Swap aktif tetapi fstab gagal disimpan; periksa sebelum reboot." >&2; rc=1; fi
        else
            rm -f /swapfile
            echo "Swap 1 GiB tidak dapat diaktifkan; instalasi inti dilanjutkan." >&2; rc=1
        fi
    else echo "Tidak dapat membuat swapfile; dilewati." >&2; rc=1; fi
fi
# chrony has already been enabled; avoid starting a second chronyd.
chronyc tracking -v || :
local tmp; tmp=$(mktemp) || return 1
if ! repo_get Fls/bbr.sh "$tmp" || ! bash "$tmp"; then echo "Tuning BBR belum berhasil; periksa kernel." >&2; rc=1; fi
rm -f "$tmp"
return "$rc"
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
function install_geo(){
local rc=0
install -d -m 755 /usr/local/share/xray || return 1
refresh_geo geosite.dat /usr/local/share/xray || rc=1
refresh_geo geoip.dat /usr/local/share/xray || rc=1
return "$rc"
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
start_unit() {
    local unit=$1
    case "$unit" in
      nginx) nginx -t || return 1;;
      haproxy) haproxy -c -f /etc/haproxy/haproxy.cfg || return 1;;
      ssh) /usr/sbin/sshd -t || return 1;;
      xray) runuser -u www-data -- /usr/local/bin/xray run -test -config /etc/xray/config.json || return 1;;
    esac
    systemctl enable "$unit.service" && systemctl restart "$unit.service" && systemctl is-active --quiet "$unit.service"
}
# Fresh installation only. Never invoke the interactive reset on a populated config.
repair_xray_install() {
    local repair=/usr/local/sbin/fixxray.sh version
    [[ -s "$repair" && -x "$repair" ]] || return 1
    # Complete artifacts that install_xray may not have reached.
    if [[ ! -s /etc/xray/config.json ]]; then
        repo_get Cfg/config.json /etc/xray/config.json || return 1
    fi
    repo_get Fls/runn.service /etc/systemd/system/runn.service || return 1
    chmod +x /etc/systemd/system/runn.service || return 1
    bash "$repair" </dev/null || return 1
    version=$(/usr/local/bin/xray version) || return 1
    [[ $version == "Xray 1.8.24 "* ]] || return 1
    # Verify independently of the repair script's messages and exit status.
    [[ -s /etc/xray/config.json ]] || return 1
    if grep -Eq '"protocol"[[:space:]]*:[[:space:]]*"shadowsocks"' /etc/xray/config.json; then
        echo "Konfigurasi Shadowsocks tidak boleh dipasang saat instalasi inti." >&2
        return 1
    fi
    runuser -u www-data -- /usr/local/bin/xray run -test -config /etc/xray/config.json || return 1
    systemctl is-enabled --quiet xray.service || return 1
    systemctl is-active --quiet xray.service || return 1
}
start_xray_install() {
    if [[ ${INSTALL_STATUS["Xray core"]:-} == OK ]]; then
        run_step "Service Xray" start_unit xray
        [[ ${INSTALL_STATUS["Service Xray"]:-} != OK ]] || return 0
    fi
    if [[ ${INSTALL_STATUS["Menu autoscript"]:-} == OK &&
          ${INSTALL_STATUS["Direktori dasar Xray"]:-} == OK ]]; then
        run_step "Pemulihan Xray otomatis" repair_xray_install
        if [[ ${INSTALL_STATUS["Pemulihan Xray otomatis"]:-} == OK ]]; then
            mark_recovered "Xray core"
            if [[ ${INSTALL_STATUS["Service Xray"]:-} == GAGAL ]]; then
                mark_recovered "Service Xray"
            else
                install_result "Service Xray" OK "aktif dan enabled setelah pemulihan"
            fi
            return 0
        fi
    fi
    if [[ -z ${INSTALL_STATUS["Service Xray"]:-} ]]; then
        install_result "Service Xray" DILEWATI "Xray core belum berhasil dipulihkan"
    fi
    return 0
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
        required=('menu/menu', 'menu/boot-recovery', 'menu/fixxray.sh', 'menu/m-ftr', 'menu/optional-features', 'menu/ssh-sessions', 'menu/ssh-monitor', 'menu/xray-account', 'menu/ssh-account-safe', 'menu/bot-account-patch', 'menu/auto-unlock', 'menu/autoscript_unlock.py', 'menu/xray-log-maintenance', 'menu/xray-proxy-ip', 'menu/autoscript-check-os', 'menu/health-monitor', 'menu/optional-lib/common.sh', 'menu/optional-lib/ss-config.py', 'menu/optional-lib/ss-template.json', 'menu/optional-lib/openvpn.sh', 'menu/optional-lib/noobzvpn.sh', 'menu/optional-lib/slowdns.sh', 'menu/optional-lib/udp-custom.sh', 'menu/optional-lib/udp-mini.sh', 'menu/optional-lib/shadowsocks.sh', 'menu/optional-lib/api.sh')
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
systemctl restart cron.service || return 1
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
print_success "Menu Packet"
}
schedule_reboot() {
    # Fresh install: enable one-shot boot readiness, no unattended reboot by default.
    /usr/local/sbin/boot-recovery install || return 1
    printf 'Auto Reboot OFF (aktifkan melalui menu); Boot Recovery siap pada boot berikutnya.\n'
}

tune_sysctl() {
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

}

set_server_hostname() {
    [[ -n "$username" && "$username" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || return 1
    hostnamectl set-hostname "$username" || return 1
    if ! grep -Fq -- "$username" /etc/hosts; then
        printf '127.0.1.1    %s\n' "$username" >> /etc/hosts || return 1
    fi
}

function instal(){
    run_step "Direktori dasar Xray" prepare_xray_dirs
    run_step "Setup awal" first_setup
    run_step "Direktori akun" make_folder_xray
    run_after "Domain" "Direktori dasar Xray" pasang_domain
    run_step "Nginx paket" nginx_install
    run_step "Paket utama" base_package
    if declare -F password_default >/dev/null 2>&1; then
        run_step "Password default" password_default
    fi
    run_after "SSL" Domain pasang_ssl
    run_after "Xray core" "Direktori dasar Xray" install_xray
    run_after "Konfigurasi proxy" SSL install_proxy
    run_step "SSH konfigurasi dasar" ssh
    run_step "OpenSSH" ins_SSHD
    run_step "Dropbear" ins_dropbear
    run_step "Vnstat" ins_vnstat
    run_step "Backup server" ins_backup
    run_after "Aturan firewall" "OpenSSH" install_firewall_rules
    run_step "Swap dan BBR" ins_swab
    run_step "Fail2ban" ins_Fail2ban
    run_step "GeoIP dan GeoSite" install_geo
    run_step "WebSocket" ins_epro
    run_step "Menu autoscript" menu
    run_after "Cron dan profil" "Menu autoscript" profile
    run_step "Reload systemd" systemctl daemon-reload
    start_xray_install
    run_after "Service Nginx" "Konfigurasi proxy" start_unit nginx
    run_after "Service HAProxy" "Konfigurasi proxy" start_unit haproxy
    run_step "Service cron" start_unit cron
    run_after "Service firewall" "Aturan firewall" start_unit netfilter-persistent
    run_after "Service rc-local" "Service firewall" start_unit rc-local
    if [[ ${INSTALL_STATUS["Menu autoscript"]} == OK ]]; then
        run_after "Limit kuota inti" "Service Xray" core_limit
        run_after "Pemeriksaan limit kuota" "Limit kuota inti" verify_core_quota
        run_after "Rotasi log Xray" "Service Xray" /usr/local/sbin/xray-log-maintenance
        run_step "Pemeriksaan akhir service" /usr/local/sbin/autoscript-check-os --core
    else
        install_result "Limit kuota inti" DILEWATI "Menu belum tersedia"
        install_result "Pemeriksaan limit kuota" DILEWATI "Menu belum tersedia"
        install_result "Rotasi log Xray" DILEWATI "Menu belum tersedia"
        install_result "Pemeriksaan akhir service" DILEWATI "Menu belum tersedia"
    fi
    run_step "Tuning sysctl" tune_sysctl
    run_step "Hostname VPS" set_server_hostname
    if (( ! INSTALL_FAILED && ! INSTALL_SKIPPED )); then
        run_step "Jadwal reboot bawaan" schedule_reboot
    else
        install_result "Jadwal reboot bawaan" DILEWATI "Instalasi belum lengkap"
    fi
    # Notify only after all required stages succeed. Unconfigured notifications are informational.
    if (( ! INSTALL_FAILED && ! INSTALL_SKIPPED )); then
        if restart_system; then
            install_result "Notifikasi instalasi" OK
        else
            case $? in
                2) install_result "Notifikasi instalasi" INFO "Bot belum dikonfigurasi (KEY/CHATID kosong)";;
                *) install_result "Notifikasi instalasi" PERINGATAN "Pengiriman gagal; periksa token, chat ID atau koneksi";;
            esac
        fi
    fi
    INSTALL_FINISHED=1
    if (( INSTALL_FAILED || INSTALL_SKIPPED )); then return 1; fi
    return 0
}
instal
exit $?
