#!/bin/bash
# Keep output after screen exits, without recording typed passwords or shell xtrace.
if [[ ${KIZARU_INSTALL_LOG_ACTIVE:-0} != 1 && $EUID == 0 ]]; then
    KIZARU_INSTALL_LOG=$(mktemp /root/kizaru-install.XXXXXXXX.log) || exit 1
    chmod 600 "$KIZARU_INSTALL_LOG" || exit 1
    export KIZARU_INSTALL_LOG_ACTIVE=1 KIZARU_INSTALL_LOG
    exec > >(tee -a "$KIZARU_INSTALL_LOG") 2>&1
    echo "Log instalasi: $KIZARU_INSTALL_LOG"
    trap 'rc=$?; echo "Installer exit code: $rc; log: $KIZARU_INSTALL_LOG" >&2; if ((rc)) && [[ -t 0 ]]; then read -r -p "Instalasi gagal. Tekan Enter untuk keluar; log tetap tersimpan." _ || true; fi; exit "$rc"' EXIT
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
        for f in v5.sh update.sh Security/SHA256SUMS Security/verify.sh Security/upstream-auto.sh Security/acme.allowed_signers Security/upstream.sha256 Security/backup-manager Security/safe-archive.py Security/legacy-zip.py Modules/install-recovery.py Modules/xray-start.sh Modules/network.py Modules/firewall.sh Modules/resource.py Cfg/nginx.conf Cfg/haproxy.cfg Fls/bbr.sh Modules/deploy.sh Modules/service-manager Modules/config.py Modules/account-status.sh Cdy/menu.zip Cfg/config.json Cfg/xray.conf Cfg/tun.conf Cfg/slowdns.sh Cfg/m-noobz Fls/ssh-sessions.py Fls/ssh-profile.py Fls/ssh-ws-repair Fls/ws Fls/ws.service Fls/limit.sh Fls/xray-backend.py Fls/xray-quota.service Fls/limit-ip Fls/vmess Fls/vless Fls/trojan Fls/shadowsocks Fls/udp-mini Fls/udp-mini-1.service Fls/udp-mini-2.service Fls/udp-mini-3.service Fls/limitvmess.service Fls/limitvless.service Fls/limittrojan.service Fls/limitshadowsocks.service Vpn/openvpn Vpn/vpn.zip Bot/kyt.sh Bot/bot.zip Bot/kyt.zip; do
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
INSTALL_STATE=/var/lib/kizaru-install
RESUME_XRAY=0
if [[ ${1:-} == --resume-xray ]]; then RESUME_XRAY=1; fi
install -d -m 700 "$INSTALL_STATE" || exit 1
exec 9>"$INSTALL_STATE/lock"
flock -n 9 || { echo 'Installer lain sedang berjalan.' >&2; exit 1; }
if [[ -e "$INSTALL_STATE/complete" || ( -e /usr/local/sbin/menu && ! -s "$INSTALL_STATE/config.sha256" ) ]]; then
    echo 'Instalasi lengkap/menu terdeteksi. Gunakan update.sh.' >&2; exit 1
fi
for p in ssh vmess vless trojan shadowsocks; do
    f="/etc/$p/.$p.db"
    if [[ -L $f || ( -e $f && ! -f $f ) ]] || { [[ -s $f ]] && ! cmp -s "$f" <(printf '& plughin Account\n'); }; then
        echo "Data akun atau format tidak dikenal: $f. Installer tidak menimpa data." >&2; exit 1
    fi
done
if [[ -L /etc/xray/config.json || ( -e /etc/xray/config.json && ! -f /etc/xray/config.json ) ]]; then echo "Symlink config Xray ditolak." >&2; exit 1; fi
if [[ -s /etc/xray/config.json ]]; then
    if [[ ! -s "$INSTALL_STATE/config.sha256" ]] || ! cmp -s "$INSTALL_STATE/config.sha256" <(sha256sum /etc/xray/config.json); then
        # Explicit recovery of an older failed installer only: exact stock shape,
        # no account records, and no installed menu. Preserve the config byte-for-byte.
        if [[ ${1:-} == --recover-partial && ! -e /usr/local/sbin/menu && ! -e "$INSTALL_STATE/config.sha256" ]] &&
            /usr/bin/python3 "$V5_ROOT/Modules/install-recovery.py" /etc/xray/config.json; then
            sha256sum /etc/xray/config.json > "$INSTALL_STATE/config.sha256" || exit 1
        else
            echo 'Konfigurasi Xray existing tidak cocok dengan instalasi parsial ini; tidak ditimpa.' >&2; exit 1
        fi
    fi
elif systemctl is-active --quiet xray; then
    echo 'Xray aktif tanpa config yang dikenali; instalasi ditolak.' >&2; exit 1
fi
if ((RESUME_XRAY)); then
    [[ -f "$INSTALL_STATE/in-progress" && -s "$INSTALL_STATE/config.sha256" && -s /etc/xray/config.json && ! -e /usr/local/sbin/menu ]] || { echo 'Resume ditolak: bukan instalasi parsial pada tahap Xray.' >&2; exit 1; }
    cmp -s "$INSTALL_STATE/config.sha256" <(sha256sum /etc/xray/config.json) || exit 1
    /usr/bin/python3 "$V5_ROOT/Modules/install-recovery.py" /etc/xray/config.json || exit 1
fi
source "$V5_ROOT/Security/upstream-auto.sh" || exit 1
source "$V5_ROOT/Modules/xray-start.sh" || exit 1
/usr/bin/python3 -c 'import sys; sys.exit(sys.version_info < (3,9))' || { echo 'Python sistem 3.9+ diperlukan; gunakan Ubuntu 22.04 untuk testing.' >&2; exit 1; }
# Optional early snapshot; not a dependency of the fresh installer.
if [[ ${KIZARU_PREINSTALL_BACKUP:-0} == 1 ]]; then
    install_backup=$(bash "$V5_ROOT/Security/backup-manager" create preinstall) || { echo 'Backup yang diminta gagal.' >&2; exit 1; }
    echo "Backup awal: /var/backups/kizaru/$install_backup"
fi
V5_PREFETCH=$(mktemp -d /tmp/kizaru-payloads.XXXXXXXX) || exit 1
chmod 700 "$V5_PREFETCH"
INSTALL_STEP=bootstrap
trap 'rc=$?; rm -rf -- "$V5_PREFETCH"; echo "Installer exit code: $rc; tahap: $INSTALL_STEP; log: ${KIZARU_INSTALL_LOG:-terminal}" >&2' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# Fetch signed/verified executable assets only when the relevant step needs them.
export DEBIAN_FRONTEND=noninteractive
# Bootstrap package manager and basic dependencies
if (( ! RESUME_XRAY )); then
dpkg --configure -a || exit 1
apt-get -f install -y || exit 1
apt-get update || exit 1
apt-get install -y ca-certificates wget curl jq at screen ruby logrotate git openssh-client || exit 1
update-ca-certificates
# Optional cosmetic package; installer must continue if unavailable
apt-get install -y wondershaper lolcat >/dev/null 2>&1 || true
fi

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
[[ -t 1 ]] && clear || true
export IP="$ipsaya"
[[ -t 1 ]] && clear || true
[[ -t 1 ]] && clear || true
[[ -t 1 ]] && clear || true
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
if (( ! RESUME_XRAY )); then
read -r -p "$( echo -e "Press ${GRAY}[ ${NC}${green}Enter${NC} ${GRAY}]${NC} For Starting Installation") " || { echo "Input terminal tidak tersedia." >&2; exit 1; }
fi
echo ""
[[ -t 1 ]] && clear || true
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
# Only mark a release-owned installation after guard and authorization pass.
install -m 600 /dev/null "$INSTALL_STATE/in-progress" || exit 1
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
export IP="$ipsaya"
function first_setup(){
    timedatectl set-timezone Asia/Jakarta || echo 'Timezone OS dipertahankan.' >&2
    echo iptables-persistent iptables-persistent/autosave_v4 boolean true | debconf-set-selections
    echo iptables-persistent iptables-persistent/autosave_v6 boolean true | debconf-set-selections
    return 0
}
function nginx_install(){
    command -v nginx >/dev/null && command -v haproxy >/dev/null
}
function base_package() {
print_install "Menginstall Packet Yang Dibutuhkan"
# Install only required services as one checked transaction. Optional legacy utilities
# cannot abort a clean installation just because one distro lacks a package.
local -a core_packages=(at zip unzip openssl socat cron bash-completion p7zip-full pwgen \
    gawk iptables ruby squid screen curl jq bzip2 gzip coreutils rsyslog \
    sed gnupg bc lsof fail2ban tmux logrotate xz-utils dnsutils lsb-release chrony \
    python3 python3-grpcio git nginx haproxy dropbear vnstat iproute2 net-tools \
    php php-fpm php-cli php-mysql)
apt-get -s install "${core_packages[@]}" || { echo "Paket inti tidak dapat diselesaikan APT; belum memasang paket inti." >&2; return 1; }
apt-get install -y "${core_packages[@]}" || return 1
/usr/bin/python3 -c 'import grpc' || { echo 'Modul grpc tidak dapat diimpor oleh Python sistem.' >&2; return 1; }
for pkg in figlet speedtest-cli iftop htop nmap neofetch shc rclone debconf-utils xl2tpd; do
    apt-get install -y "$pkg" || echo "Opsional dilewati: $pkg" >&2
 done
if ! bash "$V5_ROOT/Modules/firewall.sh" managed; then
    apt-get install -y iptables-persistent netfilter-persistent || echo 'Paket persistensi firewall tidak tersedia; periksa manual.' >&2
else
    echo 'Firewall existing dipertahankan; pastikan port layanan diizinkan oleh administrator.'
fi
# Apache is only relevant when actually using port 80; never mark missing units failed.
if systemctl is-active --quiet apache2; then systemctl stop apache2 || return 1; fi
systemctl enable --now chrony || return 1
chronyc tracking -v || true
print_success "Packet Yang Dibutuhkan"
}
function pasang_domain() {
echo -e ""
[[ -t 1 ]] && clear || true
echo -e "    ----------------------------------"
echo -e "   |\e[1;32mPlease Select a Domain Type Below \e[0m|"
echo -e "    ----------------------------------"
echo -e "     \e[1;32m1)\e[0m Your Domain"
echo -e "     \e[1;32m2)\e[0m Random Domain "
echo -e "   ------------------------------------"
read -p "   Please select numbers 1-2 or Any Button(Random) : " host
echo ""
if [[ $host == "1" ]]; then
[[ -t 1 ]] && clear || true
echo ""
echo ""
echo -e "   \e[1;36m_______________________________$NC"
echo -e "   \e[1;32m      CHANGES DOMAIN $NC"
echo -e "   \e[1;36m_______________________________$NC"
echo -e ""
read -r -p "   INPUT YOUR DOMAIN :   " host1
[[ $host1 =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ && $host1 == *.* && $host1 != *..* ]] || { echo 'Domain tidak valid.' >&2; return 1; }
printf "IP=%s\n" "$host1" > /var/lib/kyt/ipvps.conf
echo $host1 > /etc/xray/domain
echo $host1 > /root/domain
echo ".::. KIZARUVPN .::." > /etc/xray/username
echo ""
elif [[ $host == "2" ]]; then
bash "$V5_ROOT/Fls/cf.sh" || return 1
rm -f /root/cf.sh
[[ -t 1 ]] && clear || true
else
echo "Pilih domain sendiri (1) atau subdomain (2)." >&2
return 1
fi
}
[[ -t 1 ]] && clear || true
restart_system() {
    # No external telemetry without explicit administrator consent.
    return 0
}
[[ -t 1 ]] && clear || true
kizaru_ssl_valid() {
    local cert=$1 key=$2 host=$3 a b
    [[ -s $cert && -s $key ]] || return 1
    openssl x509 -in "$cert" -noout -checkend 86400 >/dev/null 2>&1 &&
    openssl x509 -in "$cert" -noout -checkhost "$host" >/dev/null 2>&1 &&
    a=$(openssl x509 -in "$cert" -pubkey -noout) &&
    b=$(openssl pkey -in "$key" -pubout) && [[ -n $a && $a == "$b" ]]
}
function pasang_ssl() {
[[ -t 1 ]] && clear || true
print_install "Memasang SSL Pada Domain"
domain=$(cat /etc/xray/domain) || return 1
[[ -n "$domain" ]] || { echo "Domain kosong" >&2; return 1; }
# Retry after a partial install: reuse only a valid matching certificate and key.
if kizaru_ssl_valid /etc/xray/xray.crt /etc/xray/xray.key "$domain"; then
    echo 'Sertifikat existing valid; digunakan kembali.'; return 0
fi
if ! timeout 15 getent ahosts "$domain" >/dev/null; then
    echo "DNS domain belum dapat di-resolve: $domain. Perbaiki DNS sebelum SSL." >&2; return 1
fi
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
if ! ( { (( nginx_was == 0 )) || systemctl stop nginx; } &&
    { (( haproxy_was == 0 )) || systemctl stop haproxy; } &&
    /root/.acme.sh/acme.sh --set-default-ca --server letsencrypt &&
    { /root/.acme.sh/acme.sh --issue -d "$domain" --standalone -k ec-256; rc=$?; [[ $rc == 0 || $rc == 2 ]]; } &&
    (umask 077; /root/.acme.sh/acme.sh --installcert -d "$domain" --fullchainpath /etc/xray/xray.crt --keypath /etc/xray/xray.key --ecc) &&
    kizaru_ssl_valid /etc/xray/xray.crt /etc/xray/xray.key "$domain" && chmod 600 /etc/xray/xray.key); then
    (( nginx_was == 0 )) || systemctl start nginx || true
    (( haproxy_was == 0 )) || systemctl start haproxy || true
    echo 'SSL gagal; periksa DNS domain, port 80, log ACME dan log installer.' >&2
    return 1
fi
print_success "SSL Certificate"
}
function make_folder_xray() {
install -d -m 755 /etc/{bot,xray,vmess,vless,trojan,shadowsocks,ssh} /var/log/xray /var/www/html \
    /etc/kyt/limit/{vmess,vless,trojan,ssh}/ip /etc/limit/{vmess,vless,trojan,ssh,shadowsocks} || return 1
chmod +x /var/log/xray
touch /etc/xray/domain
touch /var/log/xray/access.log
touch /var/log/xray/error.log
chown www-data:www-data /var/log/xray/access.log /var/log/xray/error.log
chmod 0640 /var/log/xray/access.log /var/log/xray/error.log
for p in ssh vmess vless trojan shadowsocks; do
    f="/etc/$p/.$p.db"
    if [[ ! -s $f ]]; then (umask 077; printf '& plughin Account\n' > "$f") || return 1; fi
    cmp -s "$f" <(printf '& plughin Account\n') || return 1
 done
[[ -e /etc/bot/.bot.db ]] || (umask 077; touch /etc/bot/.bot.db) || return 1
}
function fetch_core_assets(){
    local tag asset
    echo 'Mengunduh core Xray dan GeoData terverifikasi...'
    kizaru_fetch xray-release https://github.com/XTLS/Xray-core/releases/download/v1.8.24/Xray-linux-64.zip "$V5_PREFETCH/xray-release" || return 1
    if tag=$(kizaru_geo_tag) &&
        kizaru_fetch geosite "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/download/$tag/geosite.dat" "$V5_PREFETCH/geosite" &&
        kizaru_fetch geoip "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/download/$tag/geoip.dat" "$V5_PREFETCH/geoip"; then
        echo "GeoData publisher terverifikasi: $tag"
    else
        # Both assets come from the SAME already verified Xray release ZIP.
        echo 'GeoData terbaru tidak tersedia; menggunakan GeoData bawaan rilis Xray terverifikasi.' >&2
        for asset in geosite geoip; do
            unzip -p "$V5_PREFETCH/xray-release" "$asset.dat" > "$V5_PREFETCH/$asset.fallback" &&
            test -s "$V5_PREFETCH/$asset.fallback" && mv -f "$V5_PREFETCH/$asset.fallback" "$V5_PREFETCH/$asset" || return 1
        done
    fi
}
# Repair only a release-owned, account-free partial config. Preserve original bytes
# in a private backup, and validate candidate as the Xray service user before use.
kizaru_repair_private_api() {
    local candidate backup
    /usr/bin/python3 "$V5_ROOT/Modules/install-recovery.py" /etc/xray/config.json || return 1
    candidate=$(mktemp /etc/xray/.api-repair.XXXXXXXX.json) || return 1
    if ! (cp /etc/xray/config.json "$candidate" &&
        /usr/bin/python3 "$V5_ROOT/Fls/xray-backend.py" prepare-config "$candidate" &&
        chown root:www-data "$candidate" && chmod 640 "$candidate" &&
        runuser -u www-data -- env XRAY_LOCATION_ASSET=/usr/local/share/xray /usr/local/bin/xray run -test -format=json -config "$candidate"); then
        rm -f "$candidate"; return 1
    fi
    if cmp -s /etc/xray/config.json "$candidate"; then rm -f "$candidate"; return 0; fi
    backup=$(mktemp -d /var/lib/kizaru-install/api-backup.XXXXXXXX) || { rm -f "$candidate"; return 1; }
    cp -a /etc/xray/config.json "$backup/config.json" && cp -a "$INSTALL_STATE/config.sha256" "$backup/config.sha256" || { rm -f "$candidate"; return 1; }
    mv -f "$candidate" /etc/xray/config.json && sha256sum /etc/xray/config.json > "$INSTALL_STATE/config.sha256" || return 1
    echo "Konfigurasi API Unix diperbaiki; backup: $backup"
}
function resume_xray() {
    local host
    host=$(cat /etc/xray/domain) || return 1
    [[ $host =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ && $host == *.* && $host != *..* ]] || return 1
    kizaru_ssl_valid /etc/xray/xray.crt /etc/xray/xray.key "$host" || { echo 'SSL existing tidak valid; gunakan --recover-partial.' >&2; return 1; }
    [[ -x /usr/local/bin/xray && -s /usr/local/share/xray/geoip.dat && -s /usr/local/share/xray/geosite.dat && -s /etc/systemd/system/xray.service && -s /etc/haproxy/hap.pem ]] || return 1
    nginx -t && haproxy -c -f /etc/haproxy/haproxy.cfg || return 1
    kizaru_repair_private_api && kizaru_xray_start || return 1
    echo 'Resume Xray berhasil; lanjut dari SSH tanpa mengulang APT/SSL.'
}
function install_xray() {
[[ -t 1 ]] && clear || true
print_install "Core Xray 1.8.24"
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
if [[ ! -s /etc/xray/config.json ]]; then
    local candidate
    candidate=$(mktemp /etc/xray/.install-config.XXXXXXXX.json) || return 1
    if ! (cp "$V5_ROOT/Cfg/config.json" "$candidate" &&
        /usr/bin/python3 "$V5_ROOT/Modules/config.py" shadow "$candidate" off --template "$V5_ROOT/Cfg/config.json" &&
        /usr/bin/python3 "$V5_ROOT/Fls/xray-backend.py" prepare-config "$candidate" &&
        chown root:www-data "$candidate" && chmod 640 "$candidate" && mv -f "$candidate" /etc/xray/config.json); then
        rm -f "$candidate"; return 1
    fi
    sha256sum /etc/xray/config.json > "$INSTALL_STATE/config.sha256" || return 1
else
    kizaru_repair_private_api || return 1
fi
kizaru_xray_paths && kizaru_xray_test || return 1
kizaru_asset Fls/runn.service /etc/systemd/system/runn.service 644 || return 1
domain=$(cat /etc/xray/domain)
IPVS=$(cat /etc/xray/ipvps)
print_success "Core Xray 1.8.24"
[[ -t 1 ]] && clear || true
curl -fsS --connect-timeout 5 --max-time 10 https://ipinfo.io/city >/etc/xray/city || true
curl -fsS --connect-timeout 5 --max-time 10 https://ipinfo.io/org | cut -d " " -f 2-10 >/etc/xray/isp || true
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
if [[ -d /etc/systemd/system/xray.service.d ]] && find /etc/systemd/system/xray.service.d -type f | grep -q .; then
    echo 'Drop-in Xray existing terdeteksi; tidak ditimpa.' >&2; return 1
fi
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
ExecStartPre=/usr/local/bin/xray run -test -format=json -config /etc/xray/config.json
ExecStart=/usr/local/bin/xray run -config /etc/xray/config.json
Restart=on-failure
RestartSec=5s
RestartPreventExitStatus=23
LimitNOFILE=1000000
LimitNPROC=65535
[Install]
WantedBy=multi-user.target
EOF
kizaru_xray_start || return 1
print_success "Konfigurasi Packet"
}
function ssh(){
[[ -t 1 ]] && clear || true
print_install "Memasang Password SSH"
# Keep distro PAM and keyboard settings intact; never risk losing root access.
cat > /etc/systemd/system/rc-local.service <<-END
[Unit]
Description=/etc/rc.local
ConditionPathExists=/etc/rc.local
[Service]
Type=oneshot
ExecStart=/etc/rc.local
TimeoutSec=0
StandardOutput=journal
RemainAfterExit=yes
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
[[ -t 1 ]] && clear || true
print_install "Memasang Service limit Quota (Xray Core)"
KIZARU_DYNAMIC_FRESH=1 bash "$V5_ROOT/Fls/limit.sh" || return 1
print_success "files Quota Service"
}
[[ -t 1 ]] && clear || true
function ins_SSHD(){
[[ -t 1 ]] && clear || true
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
[[ -t 1 ]] && clear || true
function ins_dropbear(){
[[ -t 1 ]] && clear || true
print_install "Menginstall Dropbear"
apt-get install dropbear -y || return 1
kizaru_asset Cfg/dropbear.conf /etc/default/dropbear 644 || return 1
chmod +x /etc/default/dropbear
echo "KizaruVpn Server" > /etc/handeling
echo "Yellow" >> /etc/handeling
print_success "Dropbear"
}
[[ -t 1 ]] && clear || true
function ins_vnstat(){
[[ -t 1 ]] && clear || true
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
[[ -t 1 ]] && clear || true
print_install "Memeriksa Swap sesuai RAM dan disk"
if kizaru_pin gotop >/dev/null 2>&1; then
    gotop_latest="$(curl -fsS --connect-timeout 5 --max-time 15 https://api.github.com/repos/xxxserxxx/gotop/releases | grep tag_name | sed -E 's/.*"v(.*)".*/\1/' | head -n 1)"
    gotop_link="https://github.com/xxxserxxx/gotop/releases/download/v$gotop_latest/gotop_v${gotop_latest}_linux_amd64.deb"
    local gotopwork; gotopwork=$(mktemp -d) || return 1
    if kizaru_fetch gotop "$gotop_link" "$gotopwork/gotop.deb"; then dpkg -i "$gotopwork/gotop.deb" >/dev/null 2>&1 || echo 'gotop gagal dipasang.'; fi
    rm -rf "$gotopwork"
else echo 'gotop dilewati: hash terpercaya belum tersedia.'; fi
# Swap is optional; existing swap/zram/fstab entries are never reformatted.
install -m 755 "$V5_ROOT/Security/backup-manager" /usr/local/sbin/kizaru-backup || return 1
python3 "$V5_ROOT/Modules/resource.py" swap-ensure || echo 'Swap tidak dapat disiapkan; periksa manual.' >&2
bash "$V5_ROOT/Fls/bbr.sh" || echo "BBR tidak dapat diterapkan pada kernel ini; profil kernel existing dipertahankan." >&2
print_success "Swap / BBR"
}
function ins_Fail2ban(){
[[ -t 1 ]] && clear || true
print_install "Menginstall Fail2ban"
[[ -t 1 ]] && clear || true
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
systemctl enable --now fail2ban || return 1
print_success "Fail2ban"
}
function ins_epro(){
[[ -t 1 ]] && clear || true
print_install "Menginstall ePro WebSocket Proxy"
kizaru_asset Fls/ws /usr/bin/ws 755 || return 1
install -m 644 "$V5_ROOT/Cfg/tun.conf" /usr/bin/tun.conf || return 1
python3 "$V5_ROOT/Modules/config.py" tun /usr/bin/tun.conf off || return 1
kizaru_asset Fls/ws.service /etc/systemd/system/ws.service 644 || return 1
systemctl daemon-reload || return 1
systemctl enable --now ws || return 1
kizaru_asset Fls/ftvpn /usr/sbin/ftvpn 755 || return 1
chmod +x /usr/sbin/ftvpn
if ! bash "$V5_ROOT/Modules/firewall.sh" legacy-filter; then
    echo "Peringatan: filter forwarding legacy tidak lengkap; firewall tidak di-flush. Periksa sebelum penggunaan produksi." >&2
fi
cd
apt autoclean -y >/dev/null 2>&1
# autoremove intentionally skipped during installation
print_success "ePro WebSocket Proxy"

}
function ins_restart(){
print_install "Starting All Packet"
systemctl daemon-reload || return 1
for unit in nginx dropbear haproxy rc-local cron ws fail2ban; do
    systemctl enable "$unit" && systemctl restart "$unit" || { systemctl status "$unit" --no-pager -l >&2; return 1; }
done
kizaru_xray_ready || return 1
print_success "All Packet"
}
function menu(){
[[ -t 1 ]] && clear || true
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
[[ -t 1 ]] && clear || true
/usr/bin/python3 "$V5_ROOT/Fls/ssh-profile.py" || return 1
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
StandardOutput=journal
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
grep -Fxq /bin/false /etc/shells || echo "/bin/false" >>/etc/shells
grep -Fxq /usr/sbin/nologin /etc/shells || echo "/usr/sbin/nologin" >>/etc/shells
cat >/etc/rc.local <<EOF
#!/bin/bash
exit 0
EOF
chmod +x /etc/rc.local
print_success "Menu Packet"
}
function enable_services(){
print_install "Validate Service"
for unit in ssh xray nginx haproxy ws dropbear xray-quota chrony vnstat cron fail2ban; do
    systemctl is-active --quiet "$unit" || { systemctl status "$unit" --no-pager -l >&2; return 1; }
done
kizaru_xray_ready || return 1
for port in 22 2222 2223 109 143 80 443 1010 1013 10015; do
    ss -H -ltn "sport = :$port" | grep -q . || { echo "Listener TCP $port belum tersedia." >&2; return 1; }
done
command -v menu >/dev/null || return 1
print_success "Enable Service"
}
function instal(){
[[ -t 1 ]] && clear || true
if ((RESUME_XRAY)); then
    INSTALL_STEP=resume_xray; echo "=== $INSTALL_STEP ==="
    resume_xray || { print_error "Resume Xray gagal; lihat log"; exit 1; }
else
INSTALL_STEP=first_setup; echo "=== $INSTALL_STEP ==="
first_setup || { print_error "Setup dependencies gagal"; exit 1; }
INSTALL_STEP=pasang_domain; echo "=== $INSTALL_STEP ==="
pasang_domain || { print_error "pasang_domain gagal"; exit 1; }
INSTALL_STEP=base_package; echo "=== $INSTALL_STEP ==="
base_package || { print_error "base_package gagal"; exit 1; }
INSTALL_STEP=nginx_install; echo "=== $INSTALL_STEP ==="
nginx_install || { print_error "Nginx/HAProxy belum terpasang"; exit 1; }
if declare -F password_default >/dev/null 2>&1; then
  password_default
fi
INSTALL_STEP=fetch_core_assets; echo "=== $INSTALL_STEP ==="
fetch_core_assets || { print_error "Download Xray/GeoData gagal"; exit 1; }
INSTALL_STEP=pasang_ssl; echo "=== $INSTALL_STEP ==="
pasang_ssl || { print_error "SSL gagal; instalasi dihentikan"; exit 1; }
INSTALL_STEP=make_folder_xray; echo "=== $INSTALL_STEP ==="
make_folder_xray || { print_error "Pembuatan database awal gagal"; exit 1; }
INSTALL_STEP=install_xray; echo "=== $INSTALL_STEP ==="
install_xray || { print_error "Xray/Proxy gagal; lihat hasil tes binary, config, dan journal di log"; exit 1; }
fi
INSTALL_STEP=ssh; echo "=== $INSTALL_STEP ==="
ssh || { print_error "ssh gagal"; exit 1; }
INSTALL_STEP=ins_SSHD; echo "=== $INSTALL_STEP ==="
ins_SSHD || { print_error "ins_SSHD gagal"; exit 1; }
INSTALL_STEP=ins_dropbear; echo "=== $INSTALL_STEP ==="
ins_dropbear || { print_error "ins_dropbear gagal"; exit 1; }
INSTALL_STEP=ins_vnstat; echo "=== $INSTALL_STEP ==="
ins_vnstat || { print_error "ins_vnstat gagal"; exit 1; }
INSTALL_STEP=ins_backup; echo "=== $INSTALL_STEP ==="
ins_backup || { print_error "ins_backup gagal"; exit 1; }
INSTALL_STEP=ins_swab; echo "=== $INSTALL_STEP ==="
ins_swab || { print_error "ins_swab gagal"; exit 1; }
INSTALL_STEP=ins_Fail2ban; echo "=== $INSTALL_STEP ==="
ins_Fail2ban || { print_error "ins_Fail2ban gagal"; exit 1; }
INSTALL_STEP=ins_epro; echo "=== $INSTALL_STEP ==="
ins_epro || { print_error "Konfigurasi WebSocket gagal"; exit 1; }
INSTALL_STEP=install_quota; echo "=== $INSTALL_STEP ==="
install_quota || { print_error "Pemasangan kuota gagal"; exit 1; }
INSTALL_STEP=ins_restart; echo "=== $INSTALL_STEP ==="
ins_restart || { print_error "Restart service gagal"; exit 1; }
INSTALL_STEP=menu; echo "=== $INSTALL_STEP ==="
menu || { print_error "Pemasangan menu gagal"; exit 1; }
INSTALL_STEP=profile; echo "=== $INSTALL_STEP ==="
profile || { print_error "Konfigurasi resource gagal"; exit 1; }
INSTALL_STEP=enable_services; echo "=== $INSTALL_STEP ==="
enable_services || { print_error "Validasi service gagal"; exit 1; }
/usr/local/sbin/kizaru-xray dynamic-check || { print_error "Endpoint API privat gagal; periksa status Xray"; exit 1; }
INSTALL_STEP=validated
install -m 600 /dev/null "$INSTALL_STATE/complete" || exit 1
rm -f "$INSTALL_STATE/in-progress"
echo "Profil default: SSH + Xray (VMess, VLESS, Trojan). Modul tambahan OFF."
if [[ -t 0 ]]; then
  read -r -p "Atur layanan opsional sekarang? [y/N]: " v5_optional
  if [[ $v5_optional == y || $v5_optional == Y ]]; then service-manager; fi
fi
restart_system
}
instal
INSTALL_STEP=complete
echo ""
secs_to_human "$(($(date +%s) - ${start}))"
# Preserve provider hostname and hosts configuration.
[[ -t 1 ]] && clear || true
echo -e ""
echo -e ""
echo -e "\033[96m==========================\033[0m"
echo -e "\033[92m      INSTALL SUCCESS      \033[0m"
echo "Core services and Xray API validated; menu available."
echo -e "\033[96m==========================\033[0m"
echo -e ""
echo "Ketik menu untuk membuka panel."
echo ""
echo ""
echo ""
if [[ -t 0 ]]; then
  read -r -p "Reboot VPS sekarang jika diperlukan? [y/N]: " reboot_now
  if [[ $reboot_now == y || $reboot_now == Y ]]; then reboot; fi
fi


exit 0
