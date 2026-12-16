#!/bin/bash
export DEBIAN_FRONTEND=noninteractive
# Verify privilege before creating root-only logs or changing the host.
if [[ $EUID != 0 ]]; then echo "You need to run this script as root" >&2; exit 1; fi
# Smart Installation Report. No set -e: package errors must not abort installation.
# Never log expanded shell commands or enable xtrace (credentials may be present).
set +x
REPORT_READY=0
REPORT_DONE=0
REPORT_REACHED_END=0
REPORT_CRITICAL_FAILED=0
REPORT_FINAL_RC=0
REPORT_FAILED_EVENTS=()
REPORT_STAGE=Bootstrap
REPORT_PRIVATE=0
REPORT_STREAM_PID=
REPORT_FAILURES=0
REPORT_WRITE_FAILED=0
REPORT_BASE=/var/log/autoscript

report_sanitize() {
    # Streaming filter: no unsanitized temporary file. Suppress sensitive lines,
    # URLs and long token-like strings, including multiline private keys.
    LC_ALL=C awk '
      BEGIN { pem=0 }
      {
        gsub(/\033\[[0-9;?]*[ -\/]*[@-~]/,"",$0)
        gsub(/\r/," ",$0)
        low=tolower($0)
        if (low ~ /-----begin .*private key-----/) {pem=1; print "[PRIVATE KEY REDACTED]"; next}
        if (pem) {if (low ~ /-----end .*private key-----/) pem=0; next}
        if (low ~ /password|passwd|passphrase|credential|authorization|bearer|api[_ -]?key|access[_ -]?token|refresh[_ -]?token|secret|botkey|private[_ -]?key|(^|[[:space:]])(pw|key|token|chat_id|username|user)[[:space:]]*[:=]/) {print "[SENSITIVE LINE REDACTED]"; next}
        gsub(/[[:alpha:]][[:alnum:]+.-]*:\/\/[^[:space:]<>"\047]+/,"[URL REDACTED]",$0)
        gsub(/[0-9][0-9][0-9][0-9][0-9][0-9]+:[A-Za-z0-9_-]+/,"[TOKEN REDACTED]",$0)
        n=split($0,words,/[^A-Za-z0-9_+=\/-]+/)
        for(i=1;i<=n;i++) if(length(words[i])>=32 && words[i] ~ /[A-Za-z]/ && words[i] ~ /[0-9]/) {p=index($0,words[i]); while(p){$0=substr($0,1,p-1) "[TOKEN REDACTED]" substr($0,p+length(words[i])); p=index($0,words[i])}}
        print; fflush()
      }'
}
report_init() {
    # Root-only, independent run directory. Keep previous reports on reinstall.
    if [[ -L $REPORT_BASE || ( -e $REPORT_BASE && ! -d $REPORT_BASE ) ]]; then return 1; fi
    (umask 077; mkdir -p -- "$REPORT_BASE") || return 1
    [[ $(stat -c %u -- "$REPORT_BASE") == "$EUID" ]] || return 1
    chmod 700 -- "$REPORT_BASE" || return 1
    REPORT_DIR=$(mktemp -d "$REPORT_BASE/run-XXXXXXXX") || return 1
    REPORT_FULL=$REPORT_DIR/install.log
    REPORT_ERRORS=$REPORT_DIR/install-error.log
    REPORT_SUMMARY=$REPORT_DIR/install-summary.log
    (umask 077; : > "$REPORT_FULL" && : > "$REPORT_ERRORS" && : > "$REPORT_SUMMARY") || return 1
    local name
    for name in install.log install-error.log install-summary.log; do
        # Do not overwrite an administrator's preexisting regular file/directory.
        if [[ -e $REPORT_BASE/$name && ! -L $REPORT_BASE/$name ]]; then
            printf '[REPORT] Existing %s preserved; use per-run path.\n' "$REPORT_BASE/$name" >&2
        else
            ln -sfn -- "${REPORT_DIR##*/}/$name" "$REPORT_BASE/$name" || return 1
        fi
    done
    exec {REPORT_OUT}>&1 {REPORT_ERR}>&2
    REPORT_READY=1
    # tee keeps prompts visible; only the filtered branch reaches disk.
    exec > >(set -o pipefail; tee -a -p /dev/fd/"$REPORT_OUT" | report_sanitize >> "$REPORT_FULL") 2>&1
    REPORT_STREAM_PID=$!
    printf '[REPORT] Installation started; logs: %s\n' "$REPORT_DIR"
}
report_event() {
    local level=$1 label=$2 rc=$3 reason=$4
    if [[ $level == FAILED || $level == FATAL || $level == HEALTH ]]; then
        REPORT_FAILURES=$((REPORT_FAILURES+1))
        REPORT_FAILED_EVENTS+=("$REPORT_STAGE / $label (exit $rc): $reason")
    fi
    # All fields are fixed labels or package names; never expanded arbitrary shell input.
    if (( REPORT_READY )); then
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S%z')" "$level" "$REPORT_STAGE" "$label" "$rc" "$reason" >> "$REPORT_ERRORS" || { REPORT_WRITE_FAILED=1; echo "[REPORT] Cannot write error log" >&2; }
    fi
    printf '[%s] %s / %s (exit %s): %s\n' "$level" "$REPORT_STAGE" "$label" "$rc" "$reason" >&2
    return 0
}
report_reason() {
    local f=$1
    if grep -Eqi 'could not get lock|unable to acquire.*lock|is another process using it' "$f"; then echo 'APT/DPKG lock held by another process';
    elif grep -Eqi 'temporary failure resolving|could not resolve|name or service not known' "$f"; then echo 'DNS resolution failed';
    elif grep -Eqi 'timed out|timeout|connection failed|failed to fetch|could not connect|network is unreachable' "$f"; then echo 'Network or repository download failure';
    elif grep -Eqi 'unmet dependencies|held broken packages|dependency problems|conflicts with' "$f"; then echo 'Dependency conflict';
    elif grep -Eqi 'no space left|not enough free space' "$f"; then echo 'Insufficient disk space';
    elif grep -Eqi 'not signed|no_pubkey|signature|certificate verification|certificate has expired' "$f"; then echo 'Repository signature or certificate error';
    elif grep -Eqi 'dpkg was interrupted|dpkg: error|sub-process.*dpkg' "$f"; then echo 'DPKG transaction failed';
    elif grep -Eqi 'unable to locate package|no installation candidate|couldn.t find any package' "$f"; then echo 'Package unavailable in repository';
    elif grep -Eqi 'command not found|unzip([^[:alnum:]]+.*)?(not found|not installed|is required)|missing (required )?(dependency|dependencies)|required command.*not found' "$f"; then echo 'Required command or dependency missing';
    elif grep -Eqi 'permission denied|operation not permitted' "$f"; then echo 'Permission denied';
    else echo 'See sanitized install.log for command output'; fi
}
report_retry() {
    local fallback=0 attempt rc label tmp reason stopped_missing=0 detail
    local -a pipe_rc
    REPORT_PACKAGE_REASON=
    if [[ $1 == --fallback ]]; then fallback=1; shift; fi
    label="$*" # Only used with literal package-manager arguments in this installer.
    for attempt in 1 2 3; do
        printf '[PACKAGE] %s (attempt %s/3)\n' "$label" "$attempt"
        tmp=
        if (( REPORT_READY )); then tmp=$(mktemp "$REPORT_DIR/.package-XXXXXXXX") || tmp=; fi
        if [[ -n $tmp ]]; then
            # Preserve the actual package exit code, not tee/awk exit status.
            LC_ALL=C "$@" 2>&1 | (set -o pipefail; tee -a -p /dev/fd/3 | report_sanitize > "$tmp") 3>&1
            pipe_rc=("${PIPESTATUS[@]}"); rc=${pipe_rc[0]}
            if (( pipe_rc[1] )); then REPORT_WRITE_FAILED=1; report_event WARN 'package output capture' "${pipe_rc[1]}" 'Diagnostic capture failed'; fi
            reason=$(report_reason "$tmp")
            if (( REPORT_PRIVATE )); then cat "$tmp" >> "$REPORT_FULL"; fi
            rm -f -- "$tmp"
        else
            if (( REPORT_READY )); then REPORT_WRITE_FAILED=1; fi
            LC_ALL=C "$@"; rc=$?; reason='Package command failed; diagnostic log unavailable'
        fi
        REPORT_PACKAGE_REASON=$reason
        if (( rc == 0 )); then
            if [[ $reason == "Network or repository download failure" || $reason == "DNS resolution failed" ]]; then
                if [[ $label == "apt-get update" ]]; then report_event WARN "$label" 0 "APT reported repository download warnings; check install.log"; fi
            fi
            if (( attempt > 1 )); then report_event RECOVERED "$label" 0 "Succeeded on attempt $attempt"; fi
            return 0
        fi
        # A missing package cannot appear by repeating the same APT command
        # against unchanged package indexes. Keep retries for transient
        # failures, and let the existing group isolation handle other packages.
        if (( rc == 100 )) && [[ $1 == apt-get || $1 == apt ]] && [[ $reason == 'Package unavailable in repository' ]]; then
            stopped_missing=1
            break
        fi
        if (( attempt < 3 )); then
            report_event RETRY "$label" "$rc" "$reason; attempt $attempt/3"
            sleep 5
        fi
    done
    if (( stopped_missing )); then detail="no retry against unchanged APT indexes";
    else detail="all 3 attempts failed"; fi
    if (( fallback )); then report_event FALLBACK "$label" "$rc" "$reason; $detail; trying original alternative";
    else report_event FAILED "$label" "$rc" "$reason; $detail; continuing"; fi
    return "$rc"
}
# APT aborts a whole install transaction if even one named package is unavailable.
# Keep the fast batch path, and isolate package/dependency failures only.
# Do not amplify network/lock/storage/signature failures into dozens of retries.
report_install_group() {
    local rc reason middle left=0 right=0
    (( $# )) || return 0
    if (( $# == 1 )); then
        report_retry apt-get -y install "$1"
        return $?
    fi
    if report_retry --fallback apt-get -y install "$@"; then return 0; else rc=$?; fi
    reason=$REPORT_PACKAGE_REASON
    case "$reason" in
        'Package unavailable in repository'|'Dependency conflict'|'Package command failed; diagnostic log unavailable')
            middle=$(( $# / 2 ))
            report_event WARN 'APT batch fallback' 0 "Isolating failed group ($# packages)"
            report_install_group "${@:1:middle}" || left=$?
            report_install_group "${@:middle+1}" || right=$?
            if (( left || right )); then return 1; fi
            return 0
            ;;
        *)
            report_event FAILED 'APT batch install' "$rc" "$reason; continuing without splitting"
            return "$rc"
            ;;
    esac
}
# Query the configured OS repositories instead of assuming the Python
# metapackage exists on every Ubuntu/Debian release.
apt_has_candidate() {
    local info candidate
    info=$(LC_ALL=C apt-cache policy "$1") || return 2
    candidate=$(awk '/^[[:space:]]*Candidate:/ {print $2; exit}' <<< "$info")
    [[ -n $candidate && $candidate != '(none)' ]]
}
report_stage() {
    REPORT_STAGE=$1
    printf '\n[STAGE] %s\n' "$REPORT_STAGE"
}
report_private() {
    # Credential-bearing/opaque stages retain their original terminal output but
    # their raw output is NOT captured. Explicit checks still record safe metadata.
    printf '[REPORT] Sensitive stage: raw output excluded from disk log.\n'
    local REPORT_PRIVATE=1
    if (( REPORT_READY )); then "$@" >&"$REPORT_OUT" 2>&"$REPORT_ERR"; else "$@"; fi
}
report_guard() {
    report_event FAILED "$1" "$2" 'Guarded operation failed; see stage output (sensitive output may be omitted)'
}
# Critical installation stages still attempt their own safe operations. A
# failure is recorded as incomplete, but does not abort unrelated later stages.
report_continue_stage() {
    local label=$1 rc; shift
    if "$@"; then return 0; else rc=$?; fi
    REPORT_CRITICAL_FAILED=1
    report_event FAILED "$label" "$rc" 'Stage incomplete; continuing remaining installation. See the preceding stage events and sanitized log.'
    return 0
}
# Capture only sanitized output for the public upstream Xray install command.
# Do not print/record the downloaded script or expanded arguments as a label.
report_xray_upstream() {
    local label='Xray upstream installer' tmp rc reason
    local -a pipe_rc
    tmp=
    if (( REPORT_READY )); then tmp=$(mktemp "$REPORT_DIR/.xray-output-XXXXXXXX") || tmp=; fi
    if [[ -n "$tmp" ]]; then
        "$@" 2>&1 | (set -o pipefail; tee -a -p /dev/fd/3 | report_sanitize > "$tmp") 3>&1
        pipe_rc=("${PIPESTATUS[@]}"); rc=${pipe_rc[0]}
        reason=$(report_reason "$tmp")
        if (( pipe_rc[1] )); then REPORT_WRITE_FAILED=1; report_event WARN "$label output capture" "${pipe_rc[1]}" 'Diagnostic capture failed'; fi
        rm -f -- "$tmp"
    else
        report_private "$@"; rc=$?
        reason='Stage output capture unavailable; check terminal output'
    fi
    if (( rc )); then report_event FAILED "$label" "$rc" "$reason"; fi
    return "$rc"
}
report_err_trap() {
    local rc=$1 line=$2 kind=$3
    # Do not store the full command, even unexpanded. Only known safe command names.
    case "$kind" in
        clear|sleep|report_*|\[|\[\[|grep|test|read|mesg) return 0;;
        wget|curl|systemctl|service|repo_get|bash|chmod|chown|mkdir|cp|mv|rm|sed|tar|make|dpkg|apt|apt-get|git|sysctl|iptables|iptables-save|iptables-restore|netfilter-persistent|nginx|haproxy|ntpdate|chronyc|chronyd|swapon|mkswap|fallocate|hostnamectl|timedatectl|debconf-set-selections|./configure|/etc/init.d/*) ;;
        *) kind='shell operation';;
    esac
    local reason='Nonzero command status; see sanitized stage output'
    case "$kind:$rc" in
        wget:4) reason='Wget network failure';;
        wget:5) reason='Wget SSL verification failure';;
        wget:8) reason='Wget server returned an error';;
        curl:6) reason='Curl DNS resolution failed';;
        curl:7) reason='Curl connection failed';;
        curl:22) reason='Curl HTTP error';;
        curl:28) reason='Curl timeout';;
        *:127) reason='Command not found (dependency may be missing)';;
        *:126) reason='Command cannot be executed';;
    esac
    report_event FAILED "$kind (line $line)" "$rc" "$reason"
    return 0
}
report_health() {
    local svc line
    REPORT_HEALTH_BAD=0 REPORT_HEALTH_WARN=0 REPORT_HEALTH_TEXT=
    if (( ! REPORT_REACHED_END )); then REPORT_HEALTH_TEXT='Health check: installation stopped before final stage (not verified)'; return; fi
    for svc in xray nginx haproxy ssh dropbear ws cron limitvmess limitvless limittrojan; do
        if systemctl is-active --quiet "$svc"; then printf -v line '  %-20s RUNNING' "$svc";
        else printf -v line '  %-20s NOT RUNNING' "$svc"; REPORT_HEALTH_BAD=1; fi
        REPORT_HEALTH_TEXT+="$line"$'\n'
    done
    for svc in fail2ban vnstat chrony; do
        if systemctl is-active --quiet "$svc"; then printf -v line '  %-20s RUNNING' "$svc";
        else printf -v line '  %-20s NOT RUNNING (check)' "$svc"; REPORT_HEALTH_WARN=1; fi
        REPORT_HEALTH_TEXT+="$line"$'\n'
    done
    for svc in vmip vlip trip limitshadowsocks; do
        if systemctl is-active --quiet "$svc"; then printf -v line '  %-20s RUNNING' "$svc";
        elif systemctl is-enabled --quiet "$svc"; then printf -v line '  %-20s ENABLED, NOT RUNNING' "$svc"; REPORT_HEALTH_WARN=1;
        else printf -v line '  %-20s OFF / NOT INSTALLED (optional)' "$svc"; fi
        REPORT_HEALTH_TEXT+="$line"$'\n'
    done
    # No service is started or restarted by health checks.
}
report_render() {
    printf '\n========== INSTALLATION REPORT ==========\n%s\nExit status before reboot: %s\nFailed events: %s | Retry/fallback/recovered/warning events: %s\n' "$1" "$2" "$3" "$4"
    printf '\nService status:\n%s\n' "$REPORT_HEALTH_TEXT"
    printf '\nFailed operations (stage / operation / exit / cause):\n'
    if (( REPORT_READY )); then
        awk -F '\t' '$2=="FAILED"||$2=="FATAL"||$2=="HEALTH"{print $3 " / " $4 " (exit " $5 "): " $6; n++} END{if(!n) print "None recorded"}' "$REPORT_ERRORS"
    elif (( ${#REPORT_FAILED_EVENTS[@]} )); then
        printf '%s\n' "${REPORT_FAILED_EVENTS[@]}"
    else printf 'No failure details captured.\n'; fi
    if (( REPORT_READY )); then
        printf '\nRecorded events (time / severity / stage / command / exit / reason):\n'
        cat "$REPORT_ERRORS"
        printf '\nFull log (sanitized): %s\nError log: %s\nSummary: %s\n' "$REPORT_FULL" "$REPORT_ERRORS" "$REPORT_SUMMARY"
    else printf '\nWARNING: persistent report could not be created.\n'; fi
    printf '=========================================\n'
}
report_finish() {
    local rc=${1:-0} i count warnings status
    (( REPORT_DONE )) && return 0
    REPORT_DONE=1
    trap - ERR
    if [[ -n ${HEALTH_MAINT_FD:-} ]]; then flock -u "$HEALTH_MAINT_FD"; exec {HEALTH_MAINT_FD}>&-; unset HEALTH_MAINT_FD; fi
    # Restore original terminal descriptors, then let the sanitized stream drain.
    if (( REPORT_READY )); then
        exec 1>&"$REPORT_OUT" 2>&"$REPORT_ERR"
        for ((i=0;i<50;i++)); do
            kill -0 "$REPORT_STREAM_PID" 2>/dev/null || break
            sleep 0.1
        done
        if kill -0 "$REPORT_STREAM_PID" 2>/dev/null; then
            report_event FAILED 'log stream' 1 'Output stream still open; log may be incomplete'
        else
            wait "$REPORT_STREAM_PID" || report_event FAILED 'log stream' 1 'Output capture failed'
        fi
        count=$(awk -F '\t' '$2=="FAILED"||$2=="FATAL"||$2=="HEALTH"{n++}END{print n+0}' "$REPORT_ERRORS") || { count=$REPORT_FAILURES; REPORT_WRITE_FAILED=1; }
        warnings=$(awk -F '\t' '$2=="RETRY"||$2=="RECOVERED"||$2=="FALLBACK"||$2=="WARN"{n++}END{print n+0}' "$REPORT_ERRORS") || { warnings=0; REPORT_WRITE_FAILED=1; }
    else
        count=$REPORT_FAILURES; warnings=0
    fi
    report_health
    if (( rc != 0 || ! REPORT_REACHED_END || REPORT_CRITICAL_FAILED || REPORT_HEALTH_BAD || ! REPORT_READY || REPORT_WRITE_FAILED )); then status='INSTALL INCOMPLETE'; (( rc != 0 )) || rc=1;
    elif (( count || REPORT_HEALTH_WARN )); then status='COMPLETED WITH ERRORS';
    elif (( warnings )); then status='COMPLETED WITH WARNINGS';
    else status='INSTALL SUCCESS (service checks passed)'; fi
    if (( REPORT_READY )); then
        if ! report_render "$status" "$rc" "$count" "$warnings" > "$REPORT_SUMMARY" || ! cat "$REPORT_SUMMARY" >> "$REPORT_FULL"; then
            status='INSTALL INCOMPLETE (report write failed)'
            (( rc != 0 )) || rc=1
            echo '[REPORT] Could not save complete final report' >&2
            report_render "$status" "$rc" "$count" "$warnings" > "$REPORT_SUMMARY" || :
        fi
    fi
    REPORT_FINAL_RC=$rc
    report_render "$status" "$rc" "$count" "$warnings"
    return 0
}
# END SMART INSTALLATION REPORT HELPERS
if ! report_init; then echo "[REPORT] Cannot create persistent installation logs; continuing." >&2; fi
trap 'report_finish "$?"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
set -E
trap 'report_err_trap "$?" "$LINENO" "${BASH_COMMAND%% *}"' ERR
# Health scans skip this maintenance lock. Do not change Continue on Error.
if command -v flock >/dev/null 2>&1 && mkdir -p /run/lock && exec {HEALTH_MAINT_FD}>/run/autoscript-health-maintenance.lock; then
    if ! flock -w 120 "$HEALTH_MAINT_FD"; then
        report_event WARN "Service health maintenance lock" 1 "Lock unavailable; installation continues"
        exec {HEALTH_MAINT_FD}>&-
        unset HEALTH_MAINT_FD
    fi
else
    report_event WARN "Service health maintenance lock" 1 "Lock unavailable; installation continues"
fi
echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6
# Bootstrap package manager and basic dependencies
# Keep APT transactions sequential. Record failures, retry, then continue.
package_bootstrap() {
    report_retry dpkg --configure -a || :
    report_retry apt-get -f install -y || :
    report_retry apt-get update || :
    report_install_group ca-certificates wget curl jq at screen ruby || :
    report_retry update-ca-certificates || :
    # An unavailable cosmetic package must not prevent installing the other.
    if ! report_retry --fallback apt-get install -y wondershaper lolcat; then
        report_retry apt-get install -y wondershaper || :
        report_retry --fallback apt-get install -y lolcat || :
    fi
    # Menu uses the lolcat CLI. Avoid downloading a second copy when it works.
    if ! command -v lolcat >/dev/null 2>&1 || ! lolcat --version >/dev/null 2>&1; then
        report_retry gem install lolcat || :
        hash -r
    fi
    if ! command -v lolcat >/dev/null 2>&1 || ! lolcat --version >/dev/null 2>&1; then report_event FAILED "lolcat CLI" 1 "Lolcat unavailable after package/gem fallback"; fi
    return 0
}
package_bootstrap
report_stage Preflight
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
save_preflight_ip() {
    local ip=$1 dest=$2 parent stage
    parent=$(dirname -- "$dest")
    [[ -n $ip && $ip =~ ^[0-9A-Fa-f:.]+$ ]] || return 1
    [[ ! -L "$parent" && ( ! -e "$parent" || -d "$parent" ) ]] || return 1
    mkdir -p -- "$parent" || return 1
    [[ -O "$parent" && ! -L "$dest" && ( ! -e "$dest" || -f "$dest" ) ]] || return 1
    stage=$(mktemp "$parent/.autoscript-ip.XXXXXXXX") || return 1
    if printf '%s\n' "$ip" > "$stage" && chmod 644 "$stage" && mv -fT -- "$stage" "$dest"; then return 0; fi
    rm -f -- "$stage"
    return 1
}
ipsaya=$(wget -qO- ipinfo.io/ip)
save_preflight_ip "$ipsaya" /etc/bin/.ipvps || report_guard "Save VPS IP preflight" "$?"
TIMES="10"
# Parse bot configuration as data, never as shell code.
load_install_bot_config() {
    local raw line name value
    local local_config=/etc/autoscript-optional/install-bot.conf
    KEY= CHATID=
    if [[ -f "$local_config" && ! -L "$local_config" && -O "$local_config" && $(stat -c %a "$local_config") == 600 ]]; then
        raw=$(cat -- "$local_config") || return 1
    else
        raw=$(wget -qO- "https://raw.githubusercontent.com/Dekdoo12/autoscript/main/Fls/botkey") || return 1
    fi
    while IFS= read -r line; do
        line=${line%$'\r'}; line=${line#export }
        name=${line%%=*}; value=${line#*=}
        value=${value#\"}; value=${value%\"}; value=${value#\'}; value=${value%\'}
        case "$name" in
            KEY) [[ $value =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]] && KEY=$value ;;
            CHATID) [[ $value =~ ^-?[0-9]+$ ]] && CHATID=$value ;;
        esac
    done <<< "$raw"
    [[ -n $KEY && -n $CHATID ]]
}
report_private load_install_bot_config || :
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
report_event FATAL "Architecture" 1 "Unsupported CPU architecture"
exit 1
fi
if [[ $( cat /etc/os-release | grep -w ID | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/ID//g' ) == "ubuntu" ]]; then
echo -e "${OK} Your OS Is Supported ( ${green}$( cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g' )${NC} )"
elif [[ $( cat /etc/os-release | grep -w ID | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/ID//g' ) == "debian" ]]; then
echo -e "${OK} Your OS Is Supported ( ${green}$( cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g' )${NC} )"
else
echo -e "${ERROR} Your OS Is Not Supported ( ${YELLOW}$( cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g' )${NC} )"
report_event FATAL "Operating system" 1 "Unsupported operating system"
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
report_event FATAL "Virtualization" 1 "OpenVZ not supported"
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
REPO_BRANCH="$REPO"
# Pin GitHub raw assets for the lifetime of this fresh installation when possible.
# Continue-on-error preserved; a pin failure is explicitly recorded as a warning.
if [[ "$REPO" =~ ^https://raw\.githubusercontent\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/([A-Za-z0-9_./-]+)/$ ]]; then
    repo_owner=${BASH_REMATCH[1]}; repo_name=${BASH_REMATCH[2]}; repo_ref=${BASH_REMATCH[3]}
    if [[ ! "$repo_ref" =~ ^[0-9a-f]{40}$ ]]; then
        ref_encoded=$(jq -nr --arg ref "$repo_ref" '$ref|@uri')
        pinned=$(curl -fsS --proto '=https' --connect-timeout 10 --max-time 30 "https://api.github.com/repos/$repo_owner/$repo_name/commits/$ref_encoded" | jq -er '.sha|select(test("^[0-9a-f]{40}$"))') || pinned=
        if [[ "$pinned" =~ ^[0-9a-f]{40}$ ]]; then
            REPO="https://raw.githubusercontent.com/$repo_owner/$repo_name/$pinned/"
            echo "[REPORT] Repository commit: $pinned"
        else
            report_event WARN "GitHub commit pin" 0 "Commit lookup failed; original branch download fallback"
        fi
    fi
fi
V5_SOURCE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# Check repository assets against the release manifest if available. A local
# trusted pin (optional) is independent of the remote manifest.
RELEASE_MANIFEST_FILE=
RELEASE_MANIFEST_BAD=0
if [[ -f "$V5_SOURCE/release-manifest.json" && ! -L "$V5_SOURCE/release-manifest.json" ]]; then
    RELEASE_MANIFEST_FILE="$V5_SOURCE/release-manifest.json"
else
    manifest_tmp=$(mktemp) || manifest_tmp=
    if [[ -n "$manifest_tmp" ]] && wget --https-only --timeout=15 --tries=2 -q -O "$manifest_tmp" "${REPO}release-manifest.json" && [[ -s "$manifest_tmp" ]]; then
        RELEASE_MANIFEST_FILE="$manifest_tmp"
    else
        [[ -z "$manifest_tmp" ]] || rm -f -- "$manifest_tmp"
        report_event WARN "Release manifest" 0 "Manifest unavailable; legacy repo compatibility mode"
    fi
fi
if [[ -n "$RELEASE_MANIFEST_FILE" ]] && ! jq -e '.schema==1 and (.files|type=="object")' "$RELEASE_MANIFEST_FILE" >/dev/null; then RELEASE_MANIFEST_BAD=1; fi
if [[ ( -e /etc/autoscript-optional/require-release-manifest || -L /etc/autoscript-optional/require-release-manifest ) && -z "$RELEASE_MANIFEST_FILE" ]]; then RELEASE_MANIFEST_BAD=1; fi
manifest_pin=/etc/autoscript-optional/release-manifest.sha256
if [[ -e "$manifest_pin" || -L "$manifest_pin" ]]; then
    if [[ ! -f "$manifest_pin" || -L "$manifest_pin" || ! -O "$manifest_pin" || $(stat -c %a "$manifest_pin") != 600 || -z "$RELEASE_MANIFEST_FILE" ]]; then
        RELEASE_MANIFEST_BAD=1
    else
        pin=$(cat -- "$manifest_pin"); actual=$(sha256sum "$RELEASE_MANIFEST_FILE"); actual=${actual%% *}
        [[ "$pin" =~ ^[0-9a-f]{64}$ && "$actual" == "$pin" ]] || RELEASE_MANIFEST_BAD=1
    fi
fi
if (( RELEASE_MANIFEST_BAD )); then
    report_event FATAL "Release manifest" 1 "Manifest invalid or trusted hash mismatch; unsafe assets not installed"
    exit 1
fi
repo_get() {
    local rel=$1 dest=$2 tmp expected actual rc=0
    tmp=$(mktemp) || return 1
    if [[ -f "$V5_SOURCE/$rel" ]]; then cp -- "$V5_SOURCE/$rel" "$tmp" || rc=$?;
    else wget --https-only --timeout=30 --tries=2 -q -O "$tmp" "${REPO}$rel" || rc=$?; fi
    if (( rc == 0 )) && [[ -n "$RELEASE_MANIFEST_FILE" ]]; then
        expected=$(jq -er --arg path "$rel" '.files[$path]|select(type=="string")' "$RELEASE_MANIFEST_FILE") || rc=1
        actual=$(sha256sum "$tmp"); actual=${actual%% *}
        [[ "$expected" =~ ^[0-9a-f]{64}$ && "$actual" == "$expected" ]] || { echo "Integrity check failed: $rel" >&2; rc=1; }
    fi
    if (( rc == 0 )) && [[ -s "$tmp" ]]; then cp -- "$tmp" "$dest" || rc=$?; else rc=1; fi
    rm -f -- "$tmp"
    return "$rc"
}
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
if (( REPORT_READY )) && awk -F '\t' -v stage="$REPORT_STAGE" '$3==stage && ($2=="FAILED" || $2=="FATAL") {bad=1} END {exit !bad}' "$REPORT_ERRORS"; then
    echo -e "${YELLOW} # $1: check installation report ${FONT}"
elif (( REPORT_READY )); then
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
report_retry apt-get update || :
report_retry apt-get install -y --no-install-recommends software-properties-common || :
report_retry apt-get -y install haproxy || :
elif [[ $(cat /etc/os-release | grep -w ID | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/ID//g') == "debian" ]]; then
echo "Setup Dependencies For OS Is $(cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g')"
report_retry apt-get update || :
report_retry apt-get -y install haproxy || :
else
echo -e " Your OS Is Not Supported ($(cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g') )"
exit 1
fi
}
clear
function nginx_install() {
if [[ $(cat /etc/os-release | grep -w ID | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/ID//g') == "ubuntu" ]]; then
print_install "Setup nginx For OS Is $(cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g')"
report_retry apt-get install nginx -y || :
elif [[ $(cat /etc/os-release | grep -w ID | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/ID//g') == "debian" ]]; then
print_success "Setup nginx For OS Is $(cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g')"
report_retry apt-get -y install nginx || :
else
echo -e " Your OS Is Not Supported ( ${YELLOW}$(cat /etc/os-release | grep -w PRETTY_NAME | head -n1 | sed 's/=//g' | sed 's/"//g' | sed 's/PRETTY_NAME//g')${FONT} )"
fi
}
function base_package() {
clear
print_install "Menginstall Packet Yang Dibutuhkan"
# One APT solve instead of three. Fall back to the original groups if the
# combined request fails, preserving package-level troubleshooting/recovery.
if ! report_retry --fallback apt-get install -y at zip p7zip-full speedtest-cli pwgen openssl socat cron bash-completion figlet; then
    report_retry apt-get install -y at || :
    report_install_group zip p7zip-full speedtest-cli pwgen openssl socat cron bash-completion || :
    report_retry apt-get install -y figlet || :
fi
report_retry apt-get upgrade -y || :
report_retry apt-get install -y ntpdate || :
ntpdate pool.ntp.org
apt-get clean
# autoremove intentionally skipped during installation to avoid removing required packages
report_retry --fallback apt-get install -y debconf-utils util-linux bsdextrautils || report_install_group debconf-utils util-linux bsdmainutils || :
report_retry apt-get remove --purge exim4 -y || :
report_retry apt-get remove --purge ufw firewalld apache2 -y || :
report_retry apt-get install -y --no-install-recommends software-properties-common || :
echo iptables-persistent iptables-persistent/autosave_v4 boolean true | debconf-set-selections
echo iptables-persistent iptables-persistent/autosave_v6 boolean true | debconf-set-selections
local -a python_extras=()
local python_candidate_rc
if apt_has_candidate python3-full; then
    python_extras=(python3-full)
else
    python_candidate_rc=$?
    if (( python_candidate_rc == 2 )); then
        # Unknown cache state: retain the original package request, with the
        # normal APT fallback/error report if it fails.
        python_extras=(python3-full)
        report_event WARN "Python package selection" 0 "APT candidate probe failed; trying original Python packages"
    else
        if apt_has_candidate python3-venv; then
            python_extras=(python3-venv)
            report_event WARN "Python package selection" 0 "python3-full unavailable on this repository; using python3 and python3-venv"
        else
            report_event WARN "Python package selection" 0 "Optional Python metapackage/venv unavailable; python3 runtime still required"
        fi
    fi
fi
report_install_group \
  gawk iptables iptables-persistent netfilter-persistent figlet ruby libxml-parser-perl \
  squid nmap screen curl jq bzip2 gzip coreutils rsyslog iftop htop zip unzip net-tools \
  sed gnupg bc apt-transport-https build-essential dirmngr \
  neofetch lsof openssl fail2ban tmux socat cron bash-completion \
  ntpdate xz-utils gnupg2 dnsutils lsb-release chrony libnss3-dev libnspr4-dev pkg-config libpam0g-dev \
  libcap-ng-dev libcap-ng-utils libselinux1-dev libcurl4-openssl-dev flex bison make \
  libnss3-tools libevent-dev xl2tpd apt git speedtest-cli p7zip-full libjpeg-dev \
  zlib1g-dev "${python_extras[@]}" python3 shc nodejs nginx php \
  php-fpm php-cli php-mysql || :
report_retry apt purge -y apache2 stunnel4 stunnel || :
systemctl enable chrony --now
chronyc sourcestats -v
chronyc tracking -v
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
read -p "   INPUT YOUR DOMAIN :   " host1
echo "IP=${host1}" >> /var/lib/kyt/ipvps.conf
echo $host1 > /etc/xray/domain
echo $host1 > /root/domain
echo ".::. KIZARUVPN .::." > /etc/xray/username
echo ""
elif [[ $host == "2" ]]; then
repo_get Fls/cf.sh cf.sh && chmod +x cf.sh && ./cf.sh || report_guard "Random domain provisioning" "$?"
rm -f /root/cf.sh
clear
else
print_install "Random Subdomain/Domain is Used"
clear
fi
}
clear
restart_system() {
[[ ${KEY:-} =~ ^[0-9]+:[A-Za-z0-9_-]+$ && ${CHATID:-} =~ ^-?[0-9]+$ ]] || return 0
USRSC=$(wget -qO- https://raw.githubusercontent.com/kizaruvpn/izinsc/main/ip | grep $ipsaya | awk '{print $2}')
EXPSC=$(wget -qO- https://raw.githubusercontent.com/kizaruvpn/izinsc/main/ip | grep $ipsaya | awk '{print $3}')
TIMEZONE=$(printf '%(%H:%M:%S)T')
TEXT="
<code>────────────────────</code>
<b> 🟢 NOTIFICATIONS INSTALL 🟢</b>
<code>────────────────────</code>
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
# Optional independent pins for upstream scripts, package and rule-data assets.
# The administrator provisions trusted SHA256 values locally; never learn a pin
# from the same download or silently fall back when an existing pin disagrees.
external_asset() {
    local name=$1 url=$2 dest=$3 pin expected actual tmp rc=0
    local -a retry=()
    [[ "$name" != xray-core-1.8.24 ]] || retry=(--retry 3)
    case "$name" in acme-sh|xray-install|xray-core-1.8.24|vnstat-2.6|gotop|geosite|geoip) ;; *) return 1;; esac
    pin="/etc/autoscript-optional/dependency-pins/$name.sha256"
    tmp=$(mktemp) || return 1
    if ! curl -fsSL --proto '=https' --proto-redir '=https' "${retry[@]}" --connect-timeout 15 --max-time 120 "$url" -o "$tmp" || [[ ! -s "$tmp" ]]; then
        rm -f -- "$tmp"; return 1
    fi
    if [[ -e "$pin" || -L "$pin" ]]; then
        if [[ ! -f "$pin" || -L "$pin" || ! -O "$pin" || $(stat -c %a "$pin") != 600 ]]; then rc=1
        else
            expected=$(cat -- "$pin"); actual=$(sha256sum "$tmp"); actual=${actual%% *}
            [[ "$expected" =~ ^[0-9a-f]{64}$ && "$actual" == "$expected" ]] || rc=1
        fi
    elif [[ -e /etc/autoscript-optional/require-pinned-dependencies || -L /etc/autoscript-optional/require-pinned-dependencies ]]; then rc=1
    else report_event WARN "External dependency $name" 0 "Independent SHA256 pin not configured"; fi
    if (( rc == 0 )); then
        local stage mode=644 parent
        parent=$(dirname -- "$dest")
        if [[ -L "$dest" || ( -e "$dest" && ! -f "$dest" ) ]]; then rc=1
        elif stage=$(mktemp "$parent/.autoscript-asset.XXXXXXXX"); then
            if [[ -f "$dest" ]]; then mode=$(stat -c %a "$dest") || rc=1; fi
            if (( rc == 0 )) && cat -- "$tmp" > "$stage" && chmod "$mode" "$stage" && mv -fT -- "$stage" "$dest"; then :
            else rc=1; rm -f -- "$stage"; fi
        else rc=1; fi
    else report_event FAILED "External dependency $name" 1 "Missing required pin, unsafe pin or SHA256 mismatch"; fi
    rm -f -- "$tmp"
    return "$rc"
}
function pasang_ssl() {
clear
print_install "Memasang SSL Pada Domain"
domain=$(cat /etc/xray/domain) || { report_guard "Read domain configuration" "$?"; return 1; }
[[ -n "$domain" ]] || { echo "Domain kosong" >&2; return 1; }
mkdir -p /root/.acme.sh || { report_guard "Create ACME directory" "$?"; return 1; }
systemctl stop nginx haproxy || { report_guard "Stop Nginx / HAProxy for ACME" "$?"; return 1; }
if [[ ! -x /root/.acme.sh/acme.sh ]]; then
    external_asset acme-sh https://acme-install.netlify.app/acme.sh /root/.acme.sh/acme.sh || { report_guard "Download ACME script" "$?"; return 1; }
    chmod +x /root/.acme.sh/acme.sh || { report_guard "Set file permissions" "$?"; return 1; }
    /root/.acme.sh/acme.sh --upgrade --auto-upgrade || { report_guard "ACME upgrade" "$?"; return 1; }
fi
/root/.acme.sh/acme.sh --set-default-ca --server letsencrypt || { report_guard "ACME CA selection" "$?"; return 1; }
/root/.acme.sh/acme.sh --issue -d "$domain" --standalone -k ec-256 --force || { report_guard "ACME certificate issue" "$?"; return 1; }
(umask 077; /root/.acme.sh/acme.sh --installcert -d "$domain" --fullchainpath /etc/xray/xray.crt --keypath /etc/xray/xray.key --ecc) || { report_guard "ACME certificate install" "$?"; return 1; }
test -s /etc/xray/xray.crt && test -s /etc/xray/xray.key || { report_guard "Check certificate files" "$?"; return 1; }
chmod 600 /etc/xray/xray.key || { report_guard "Set file permissions" "$?"; return 1; }
print_success "SSL Certificate"
}
function make_folder_xray() {
# Do not erase existing subscriber databases on an accidental fresh-install rerun.
local db
for db in /etc/vmess/.vmess.db /etc/vless/.vless.db /etc/trojan/.trojan.db /etc/ssh/.ssh.db; do
    if [[ -s "$db" ]] && grep -Eq '^(###|#&|#!|#ssh#)[[:space:]]+[^[:space:]]' "$db"; then
        echo "Database pelanggan sudah ada. Gunakan Update Script, bukan installer baru." >&2
        return 1
    fi
done
rm -rf /etc/vmess/.vmess.db
rm -rf /etc/vless/.vless.db
rm -rf /etc/trojan/.trojan.db
rm -rf /etc/ssh/.ssh.db
rm -rf /etc/bot/.bot.db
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
# Integrate the proven menu/fixxray.sh release-based installation path.
# No execution of a mutable XTLS/Xray-install main-branch shell script.
xray_version_ok() {
    local text
    [[ -f "$1" && ! -L "$1" && -x "$1" ]] || return 1
    text=$("$1" version 2>/dev/null) || return 1
    [[ "$text" =~ ^Xray[[:space:]]+1\.8\.24([[:space:]]|$) ]]
}
xray_stage_file() {
    local from=$1 dest=$2 mode=$3 stage
    [[ ! -L "$dest" && ( ! -e "$dest" || -f "$dest" ) ]] || return 1
    stage=$(mktemp "$(dirname "$dest")/.autoscript-xray.XXXXXXXX") || return 1
    if install -m "$mode" "$from" "$stage" && mv -fT -- "$stage" "$dest"; then return 0; fi
    rm -f -- "$stage"; return 1
}
xray_release_payload() {
    local work=$1 bin=$2 geo=$3 pinroot=$4 base actual expected f
    base=https://github.com/XTLS/Xray-core/releases/download/v1.8.24/Xray-linux-64.zip
    # Old installer-script pins are not equivalent to a release ZIP pin.
    if [[ ( -e "$pinroot/xray-install.sha256" || -L "$pinroot/xray-install.sha256" ) && ! -e "$pinroot/xray-core-1.8.24.sha256" && ! -L "$pinroot/xray-core-1.8.24.sha256" ]]; then
        report_event FAILED 'Xray release pin' 1 'Existing installer pin requires a separately trusted xray-core-1.8.24.sha256 archive pin'
        return 1
    fi
    external_asset xray-core-1.8.24 "$base" "$work/xray.zip" || { report_guard 'Download/verify Xray 1.8.24 archive' 1; return 1; }
    curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 --connect-timeout 15 --max-time 120 "$base.dgst" -o "$work/xray.dgst" || { report_guard 'Download Xray release checksum' 1; return 1; }
    # XTLS .dgst is an OpenSSL digest list. Require exactly one SHA256 value.
    expected=$(python3 - "$work/xray.dgst" <<'PYXRAYDIGEST'
import re,sys
from pathlib import Path
p=Path(sys.argv[1])
if p.stat().st_size > 65536: sys.exit(1)
hits=[]
for line in p.read_text().splitlines():
    match=re.fullmatch(r'\s*SHA(?:2-)?256(?:\s*\([^)]*\))?\s*=\s*([0-9a-fA-F]{64})\s*',line,re.I)
    if match: hits.append(match[1].lower())
if len(hits)!=1: sys.exit(1)
print(hits[0])
PYXRAYDIGEST
    ) || { report_guard 'Invalid Xray release checksum' 1; return 1; }
    actual=$(sha256sum "$work/xray.zip") || return 1
    [[ "${actual%% *}" == "$expected" ]] || { report_guard 'Xray release SHA256 mismatch' 1; return 1; }
    # Extract only the three fixed regular files, not arbitrary archive paths.
    python3 - "$work/xray.zip" "$work" <<'PYXRAYRELEASE' || { report_guard 'Xray release archive invalid' 1; return 1; }
import shutil,stat,sys,zipfile
from pathlib import Path
archive, dest=map(Path,sys.argv[1:])
with zipfile.ZipFile(archive) as z:
    for name in ('xray','geoip.dat','geosite.dat'):
        hits=[i for i in z.infolist() if i.filename==name]
        if len(hits)!=1: raise ValueError('missing or duplicate release asset: '+name)
        i=hits[0]; mode=stat.S_IFMT(i.external_attr>>16)
        if i.is_dir() or mode not in (0,stat.S_IFREG) or i.flag_bits&1 or not 0<i.file_size<=128*1024*1024:
            raise ValueError('invalid release asset: '+name)
        if name!='xray' and i.file_size<=100000: raise ValueError('geodata too small')
        with z.open(i) as incoming,(dest/name).open('xb') as out:
            shutil.copyfileobj(incoming,out)
PYXRAYRELEASE
    chmod 700 "$work/xray" && xray_version_ok "$work/xray" || { report_guard 'Xray binary version is not 1.8.24' 1; return 1; }
    [[ ! -L "$geo" && ( ! -e "$geo" || -d "$geo" ) ]] || { report_guard 'Unsafe Xray geodata directory' 1; return 1; }
    mkdir -p -- "$geo" || return 1
    for f in "$bin" "$geo/geoip.dat" "$geo/geosite.dat"; do
        [[ ! -L "$f" && ( ! -e "$f" || -f "$f" ) ]] || { report_guard 'Unsafe Xray asset target' 1; return 1; }
    done
    # Like the manual helper, preserve usable existing geodata.
    for f in geoip.dat geosite.dat; do
        if [[ ! -s "$geo/$f" ]] || [[ $(stat -c%s "$geo/$f") -le 100000 ]]; then
            xray_stage_file "$work/$f" "$geo/$f" 644 || { report_guard "Install Xray $f" 1; return 1; }
        fi
    done
    xray_stage_file "$work/xray" "$bin" 755 || { report_guard 'Install Xray binary' 1; return 1; }
    xray_version_ok "$bin" || { report_guard 'Check installed Xray version' 1; return 1; }
    echo "Xray 1.8.24 official release SHA256 verified and installed."
}
xray_install_release() {
    local work rc
    # The installer preflight already supports x86_64 only.
    if systemctl is-active --quiet xray; then
        if xray_version_ok /usr/local/bin/xray && [[ -s /usr/local/share/xray/geosite.dat && -s /usr/local/share/xray/geoip.dat ]]; then
            report_event WARN 'Existing Xray' 0 'Active Xray 1.8.24 retained; binary not replaced'
            return 0
        fi
        report_guard 'Active Xray not safe to replace during fresh install' 1
        return 1
    fi
    work=$(mktemp -d) || { report_guard 'Create Xray release staging' 1; return 1; }
    if xray_release_payload "$work" /usr/local/bin/xray /usr/local/share/xray /etc/autoscript-optional/dependency-pins; then rc=0; else rc=$?; fi
    rm -rf -- "$work"
    return "$rc"
}
xray_setup_runtime() {
    local logdir=$1 runtime=$2 tmpfiles=$3 f
    id www-data >/dev/null 2>&1 || { report_guard 'Xray www-data user missing' 1; return 1; }
    for f in "$logdir" "$runtime"; do
        [[ ! -L "$f" && ( ! -e "$f" || -d "$f" ) ]] || { report_guard 'Unsafe Xray log/runtime directory' 1; return 1; }
        mkdir -p -- "$f" && chown www-data:www-data "$f" && chmod 755 "$f" || return 1
    done
    for f in "$logdir/access.log" "$logdir/error.log"; do
        [[ ! -L "$f" && ( ! -e "$f" || -f "$f" ) ]] || { report_guard 'Unsafe Xray log file' 1; return 1; }
        touch "$f" && chown www-data:www-data "$f" && chmod 640 "$f" || return 1
    done
    # As in fixxray.sh, create /run/xray again after reboot. Preserve a custom
    # tmpfiles entry instead of replacing it silently.
    if [[ -e "$tmpfiles" || -L "$tmpfiles" ]]; then
        [[ -f "$tmpfiles" && ! -L "$tmpfiles" ]] || return 1
        if ! grep -Fxq 'd /run/xray 0755 www-data www-data -' "$tmpfiles"; then
            report_event WARN 'Xray runtime tmpfiles' 0 'Existing custom tmpfiles entry preserved; verify reboot behavior'
        fi
    else
        local stage
        stage=$(mktemp "$(dirname "$tmpfiles")/.autoscript-xray.XXXXXXXX") || return 1
        if printf 'd /run/xray 0755 www-data www-data -\n' > "$stage" && chmod 644 "$stage" && mv -fT -- "$stage" "$tmpfiles"; then :; else rm -f -- "$stage"; return 1; fi
    fi
}
xray_prepare_config() {
    local conf=$1 bin=$2 stage
    [[ ! -L "$conf" && ( ! -e "$conf" || -f "$conf" ) ]] || { report_guard 'Unsafe Xray config target' 1; return 1; }
    if [[ ! -s "$conf" ]]; then
        stage=$(mktemp --suffix=.json "$(dirname "$conf")/.autoscript-config.XXXXXXXX") || return 1
        if repo_get Cfg/config.json "$stage" && chown root:www-data "$stage" && chmod 640 "$stage" &&
            runuser -u www-data -- "$bin" run -test -config "$stage" && mv -fT -- "$stage" "$conf"; then :;
        else rm -f -- "$stage"; report_guard 'Download/validate default Xray config' 1; return 1; fi
    else
        # Never reset an existing non-empty config, even if invalid.
        chown root:www-data "$conf" && chmod 640 "$conf" || return 1
    fi
    if grep -Eq '"protocol"[[:space:]]*:[[:space:]]*"shadowsocks"' "$conf"; then
        report_guard 'Existing Shadowsocks config preserved; use update rather than fresh installer' 1
        return 1
    fi
    runuser -u www-data -- "$bin" run -test -config "$conf" || { report_guard 'Xray config validation as www-data' 1; return 1; }
}

function xray_install_core() {
clear
print_install "Core Xray 1.8.24 Latest Version"
# Recover indispensable downloader/extractor if an earlier APT group failed.
# If an Xray step fails, record it and let remaining installer stages continue.
if ! command -v curl >/dev/null 2>&1 || ! command -v unzip >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
    report_install_group curl unzip ca-certificates python3 || :
fi
if ! command -v curl >/dev/null 2>&1 || ! command -v unzip >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
    report_guard "Xray required curl/unzip/python3 missing" 1
    return 1
fi
xray_install_release || return 1
xray_setup_runtime /var/log/xray /run/xray /etc/tmpfiles.d/xray.conf || { report_guard 'Xray log/runtime setup' 1; return 1; }
xray_prepare_config /etc/xray/config.json /usr/local/bin/xray || return 1
# Preserve custom drop-ins; fresh installation does not need to delete them.
[[ ! -L /etc/systemd/system/xray.service && ( ! -e /etc/systemd/system/xray.service || -f /etc/systemd/system/xray.service ) ]] || { report_guard 'Unsafe Xray unit target' 1; return 1; }
local unit_stage
unit_stage=$(mktemp /etc/systemd/system/.autoscript-xray.XXXXXXXX) || return 1
cat >"$unit_stage" <<EOF || { rm -f -- "$unit_stage"; report_guard 'Write Xray systemd unit' 1; return 1; }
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
RestartSec=3
RestartPreventExitStatus=23
LimitNOFILE=1000000
LimitNPROC=65535
[Install]
WantedBy=multi-user.target
EOF
chmod 644 "$unit_stage" && mv -fT -- "$unit_stage" /etc/systemd/system/xray.service || { rm -f -- "$unit_stage"; report_guard 'Publish Xray systemd unit' 1; return 1; }
systemctl daemon-reload && systemctl enable --now xray || { report_guard 'Start Xray 1.8.24' 1; return 1; }
systemctl is-active --quiet xray || { report_guard 'Check Xray service after start' 1; return 1; }
# Validate the stock loopback listener as in fixxray.sh without killing
# unrelated services or trying to reset existing configurations.
if command -v ss >/dev/null 2>&1; then
    local attempt listening=0
    for attempt in 1 2 3 4 5; do
        if systemctl is-active --quiet xray && ss -ltnH "sport = :10001" | grep -Fq '127.0.0.1:10001'; then listening=1; break; fi
        sleep 1
    done
    (( listening )) || { report_guard 'Xray loopback listener 127.0.0.1:10001 not ready' 1; return 1; }
    echo "Xray 1.8.24 service active; loopback listener present."
else
    report_event WARN 'Xray loopback listener' 0 'ss unavailable; listener not checked'
    echo "Xray 1.8.24 service active."
fi
print_success "Core Xray 1.8.24 Latest Version"
}
function xray_install_proxy() {
repo_get Fls/runn.service /etc/systemd/system/runn.service >/dev/null 2>&1
domain=$(cat /etc/xray/domain)
IPVS=$(cat /etc/xray/ipvps)
clear
curl -s ipinfo.io/city >>/etc/xray/city
curl -s ipinfo.io/org | cut -d " " -f 2-10 >>/etc/xray/isp
print_install "Memasang Konfigurasi Packet"
repo_get Cfg/haproxy.cfg /etc/haproxy/haproxy.cfg || { report_guard "Download Cfg/haproxy.cfg" "$?"; return 1; }
repo_get Cfg/xray.conf /etc/nginx/conf.d/xray.conf || { report_guard "Download Cfg/xray.conf" "$?"; return 1; }
sed -i "s/xxx/${domain}/g" /etc/haproxy/haproxy.cfg
sed -i "s/xxx/${domain}/g" /etc/nginx/conf.d/xray.conf
repo_get Cfg/nginx.conf /etc/nginx/nginx.conf || { report_guard "Download Cfg/nginx.conf" "$?"; return 1; }
test -s /etc/xray/xray.crt && test -s /etc/xray/xray.key || { report_guard "SSL certificate files unavailable for HAProxy" 1; return 1; }
(umask 077; cat /etc/xray/xray.crt /etc/xray/xray.key > /etc/haproxy/hap.pem.new) && chmod 600 /etc/haproxy/hap.pem.new && mv -f /etc/haproxy/hap.pem.new /etc/haproxy/hap.pem || { report_guard "Build HAProxy certificate bundle" "$?"; return 1; }
nginx -t && haproxy -c -f /etc/haproxy/haproxy.cfg || { report_guard "Validate Nginx / HAProxy configuration" "$?"; return 1; }
chmod +x /etc/systemd/system/runn.service
print_success "Konfigurasi Packet"
}
function install_xray() {
    local core_rc=0 proxy_rc=0
    if systemctl is-active --quiet xray; then
        report_event WARN 'Existing active Xray' 0 'Live Xray configuration and service preserved; use original Update Script for existing servers'
        if xray_version_ok /usr/local/bin/xray; then return 0; else return 1; fi
    fi
    xray_install_core || core_rc=$?
    if (( core_rc )); then report_guard 'Xray core setup' "$core_rc"; fi
    xray_install_proxy || proxy_rc=$?
    if (( proxy_rc )); then report_guard 'Nginx / HAProxy setup' "$proxy_rc"; fi
    (( core_rc == 0 && proxy_rc == 0 ))
}

function ssh(){
clear
print_install "Memasang Password SSH"
repo_get Fls/password /etc/pam.d/common-password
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
echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6
sed -i '$ i\echo 1 > /proc/sys/net/ipv6/conf/all/disable_ipv6' /etc/rc.local
ln -fs /usr/share/zoneinfo/Asia/Jakarta /etc/localtime
sed -i 's/AcceptEnv/#AcceptEnv/g' /etc/ssh/sshd_config
print_success "Password SSH"
}
function core_limit(){
local tmp; tmp=$(mktemp) || return 1
repo_get Fls/limit.sh "$tmp" && grep -q 'Core quota only' "$tmp" && AUTOSCRIPT_REPO="$REPO" AUTOSCRIPT_SOURCE="$V5_SOURCE" AUTOSCRIPT_RELEASE_MANIFEST="$RELEASE_MANIFEST_FILE" bash "$tmp"; local rc=$?; rm -f "$tmp"; return "$rc"
}
function ins_SSHD(){
clear
print_install "Memasang SSHD"
repo_get Fls/sshd /etc/ssh/sshd_config >/dev/null 2>&1
chmod 700 /etc/ssh/sshd_config
/etc/init.d/ssh restart
systemctl restart ssh
/etc/init.d/ssh status
print_success "SSHD"
}
clear
function ins_dropbear(){
clear
print_install "Menginstall Dropbear"
report_retry apt-get install dropbear -y || : 
repo_get Cfg/dropbear.conf /etc/default/dropbear
chmod +x /etc/default/dropbear
echo "KizaruVpn Server" > /etc/handeling
echo "Yellow" >> /etc/handeling
print_success "Dropbear"
}
clear
vnstat_register_interface() {
    local iface=$1 version major
    [[ $iface =~ ^[a-zA-Z0-9_.:-]{1,15}$ && $iface != lo ]] || return 1
    version=$(vnstat --version) || return 1
    [[ $version =~ [Vv][Nn][Ss]tat[[:space:]]+([0-9]+)\. ]] || return 1
    major=${BASH_REMATCH[1]}
    if (( major >= 2 )); then
        # Query only one day of the selected interface. Existing databases
        # are left intact; --add creates a missing entry, never removes one.
        if vnstat -i "$iface" --json d 1 >/dev/null 2>&1; then return 0; fi
        if vnstat --add -i "$iface"; then return 0; fi
        # Handle an auto-initialized interface added by vnstatd meanwhile.
        vnstat -i "$iface" --json d 1 >/dev/null 2>&1
    elif (( major == 1 )); then
        if vnstat -i "$iface" --query >/dev/null 2>&1; then return 0; fi
        vnstat -u -i "$iface"
    else return 1; fi
}
function ins_vnstat(){
clear
print_install "Menginstall Vnstat"
NET=$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')
[ -z "$NET" ] && NET=$(ls /sys/class/net 2>/dev/null | grep -v '^lo$' | head -n1)
report_retry apt -y install vnstat || :
/etc/init.d/vnstat restart
report_retry apt -y install libsqlite3-dev || :
# Keep the distribution package if the independently pinned source cannot be installed.
if vnstat_work=$(mktemp -d); then
    if external_asset vnstat-2.6 https://humdi.net/vnstat/vnstat-2.6.tar.gz "$vnstat_work/vnstat-2.6.tar.gz"; then
        (cd "$vnstat_work" && tar xzf vnstat-2.6.tar.gz && cd vnstat-2.6 && ./configure --prefix=/usr --sysconfdir=/etc && make && make install) || report_guard "VnStat compile/install" "$?"
    else report_guard "VnStat upstream source" "$?"; fi
    rm -rf -- "$vnstat_work"
else report_guard "VnStat staging" "$?"; fi
cd
local vnstat_rc=0
if [[ $NET =~ ^[a-zA-Z0-9_.:-]{1,15}$ && $NET != lo && -d "/sys/class/net/$NET" ]]; then
    if vnstat_register_interface "$NET"; then :; else report_guard "Register VnStat interface" "$?"; vnstat_rc=1; fi
    # Change only the stock default interface, not a custom selection.
    if [[ -f /etc/vnstat.conf && ! -L /etc/vnstat.conf ]]; then
        sed -i -E "s/^([[:blank:]]*Interface[[:blank:]]+)\"eth0\"/\1\"$NET\"/" /etc/vnstat.conf || { report_guard "VnStat interface configuration" "$?"; vnstat_rc=1; }
    fi
else
    report_event FAILED "VnStat interface" 1 "No usable network interface detected"
    vnstat_rc=1
fi
# Retain the original database directory and all historical counters.
chown vnstat:vnstat /var/lib/vnstat -R || { report_guard "VnStat database permissions" "$?"; vnstat_rc=1; }
systemctl enable vnstat || { report_guard "Enable VnStat" "$?"; vnstat_rc=1; }
/etc/init.d/vnstat restart || { report_guard "Restart VnStat" "$?"; vnstat_rc=1; }
/etc/init.d/vnstat status || { report_guard "Verify VnStat status" "$?"; vnstat_rc=1; }
if (( vnstat_rc == 0 )); then print_success "Vnstat"; fi
return "$vnstat_rc"
}
function ins_backup(){
clear
print_install "Memasang Backup Server"
report_retry apt install rclone -y || :
printf "q\n" | rclone config
if [[ -f /root/.config/rclone/rclone.conf && ! -L /root/.config/rclone/rclone.conf && -O /root/.config/rclone/rclone.conf ]]; then
    chmod 600 /root/.config/rclone/rclone.conf || report_guard "Secure rclone config" "$?"
    grep -q '^\[dr\]' /root/.config/rclone/rclone.conf || report_event WARN "rclone" 0 "Configure remote dr locally before using backup"
else
    report_event WARN "rclone" 0 "No local rclone remote dr; configure it locally before cloud backup"
fi
# Stage Wondershaper in a private directory; never clone/execute over /bin.
if wonder_work=$(mktemp -d); then
    wonder_pin=/etc/autoscript-optional/dependency-pins/wondershaper.commit
    wonder_rc=0
    if [[ -e "$wonder_pin" || -L "$wonder_pin" ]]; then
        if [[ -f "$wonder_pin" && ! -L "$wonder_pin" && -O "$wonder_pin" && $(stat -c %a "$wonder_pin") == 600 ]]; then
            wonder_commit=$(cat -- "$wonder_pin")
            if [[ "$wonder_commit" =~ ^[0-9a-f]{40}$ ]]; then
                git -C "$wonder_work" init -q && GIT_TERMINAL_PROMPT=0 timeout 120 git -C "$wonder_work" -c transfer.fsckObjects=true fetch --depth=1 https://github.com/magnific0/wondershaper.git "$wonder_commit" && [[ $(git -C "$wonder_work" rev-parse FETCH_HEAD) == "$wonder_commit" ]] && git -C "$wonder_work" -c core.hooksPath=/dev/null checkout --detach "$wonder_commit" || wonder_rc=1
            else wonder_rc=1; fi
        else wonder_rc=1; fi
    elif [[ -e /etc/autoscript-optional/require-pinned-dependencies || -L /etc/autoscript-optional/require-pinned-dependencies ]]; then wonder_rc=1
    else
        report_event WARN "Wondershaper" 0 "Independent commit pin not configured"
        GIT_TERMINAL_PROMPT=0 timeout 120 git clone --depth=1 https://github.com/magnific0/wondershaper.git "$wonder_work" || wonder_rc=1
    fi
    if (( wonder_rc == 0 )); then (cd "$wonder_work" && make install) || report_guard "Wondershaper upstream install" "$?"
    else report_guard "Wondershaper upstream source or pin" 1; fi
    rm -rf -- "$wonder_work"
else report_guard "Wondershaper staging" "$?"; fi
cd
echo > /home/files
report_retry apt install msmtp-mta ca-certificates bsd-mailx -y || :
if [[ -f /etc/msmtprc && ! -L /etc/msmtprc ]]; then
    report_event WARN "SMTP" 0 "Existing SMTP configuration preserved; verify owner and permissions"
elif [[ -f /etc/autoscript-optional/msmtprc && ! -L /etc/autoscript-optional/msmtprc && -O /etc/autoscript-optional/msmtprc && $(stat -c %a /etc/autoscript-optional/msmtprc) == 600 ]]; then
    install -m 600 /etc/autoscript-optional/msmtprc /etc/msmtprc || report_guard "Install local SMTP config" "$?"
else
    report_event WARN "SMTP" 0 "Configure local SMTP credentials before using email backup"
fi
repo_get Fls/ipserver /etc/ipserver && bash /etc/ipserver || { report_guard "Backup IP server helper" "$?"; return 1; }
print_success "Backup Server"
}
clear
function ins_swab(){
clear
print_install "Memasang Swap 1 G"
gotop_latest="$(curl -s https://api.github.com/repos/xxxserxxx/gotop/releases | grep tag_name | sed -E 's/.*"v(.*)".*/\1/' | head -n 1)"
gotop_link="https://github.com/xxxserxxx/gotop/releases/download/v$gotop_latest/gotop_v"$gotop_latest"_linux_amd64.deb"
if gotop_work=$(mktemp -d); then
    if external_asset gotop "$gotop_link" "$gotop_work/gotop.deb"; then
        report_retry dpkg -i "$gotop_work/gotop.deb" || :
    else report_guard "Gotop upstream package" "$?"; fi
    rm -rf -- "$gotop_work"
else report_guard "Gotop staging" "$?"; fi
if ! swapon --show=NAME --noheadings 2>/dev/null | grep -qx '/swapfile'; then
  if [ ! -f /swapfile ]; then
    fallocate -l 1G /swapfile 2>/dev/null || dd if=/dev/zero of=/swapfile bs=1M count=1024 status=none
  fi
  chown root:root /swapfile
  chmod 0600 /swapfile
  mkswap /swapfile >/dev/null 2>&1
  swapon /swapfile >/dev/null 2>&1 || report_guard "Activate swapfile" "$?"
fi
grep -qE '^/swapfile[[:space:]]' /etc/fstab || echo '/swapfile swap swap defaults 0 0' >> /etc/fstab
chronyd -q 'server 0.id.pool.ntp.org iburst'
chronyc sourcestats -v
chronyc tracking -v
local bbr_tmp
if bbr_tmp=$(mktemp); then
    repo_get Fls/bbr.sh "$bbr_tmp" && bash "$bbr_tmp" || { report_guard "Adaptive BBR" "$?"; echo "BBR tuning gagal; konfigurasi kernel diperiksa secara terpisah" >&2; }
    rm -f -- "$bbr_tmp"
else
    report_guard "Temporary BBR file" 1; echo "Gagal membuat file sementara BBR" >&2
fi
print_success "Swap 1 G"
}
function ins_Fail2ban(){
clear
print_install "Menginstall Fail2ban"
clear
echo "Banner /etc/banner.txt" >>/etc/ssh/sshd_config
sed -i 's@DROPBEAR_BANNER=""@DROPBEAR_BANNER="/etc/banner.txt"@g' /etc/default/dropbear
repo_get Bnr/issue.net /etc/banner.txt
if repo_get Fls/setrsyslog.sh setrsyslog.sh && chmod +x setrsyslog.sh && ./setrsyslog.sh; then
    print_success "Fail2ban"
else
    report_guard "Configure rsyslog" "$?"
fi
}
function ins_epro(){
clear
print_install "Menginstall ePro WebSocket Proxy"
repo_get Fls/ws /usr/bin/ws >/dev/null 2>&1
repo_get Cfg/tun.conf /usr/bin/tun.conf || return 1
repo_get Fls/ws.service /etc/systemd/system/ws.service >/dev/null 2>&1
chmod +x /etc/systemd/system/ws.service
chmod +x /usr/bin/ws
chmod 644 /usr/bin/tun.conf
systemctl disable ws
systemctl stop ws
systemctl enable ws
systemctl start ws
systemctl restart ws
external_asset geosite "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat" /usr/local/share/xray/geosite.dat || report_guard "Xray geosite data" "$?"
external_asset geoip "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat" /usr/local/share/xray/geoip.dat || report_guard "Xray geoip data" "$?"
repo_get Fls/ftvpn /usr/sbin/ftvpn >/dev/null 2>&1
chmod +x /usr/sbin/ftvpn
iptables -w 5 -C FORWARD -m string --string "get_peers" --algo bm -j DROP 2>/dev/null || iptables -w 5 -A FORWARD -m string --string "get_peers" --algo bm -j DROP || report_guard "Install existing FORWARD policy rule" "$?"
iptables -w 5 -C FORWARD -m string --string "announce_peer" --algo bm -j DROP 2>/dev/null || iptables -w 5 -A FORWARD -m string --string "announce_peer" --algo bm -j DROP || report_guard "Install existing FORWARD policy rule" "$?"
iptables -w 5 -C FORWARD -m string --string "find_node" --algo bm -j DROP 2>/dev/null || iptables -w 5 -A FORWARD -m string --string "find_node" --algo bm -j DROP || report_guard "Install existing FORWARD policy rule" "$?"
iptables -w 5 -C FORWARD -m string --algo bm --string "BitTorrent" -j DROP 2>/dev/null || iptables -w 5 -A FORWARD -m string --algo bm --string "BitTorrent" -j DROP || report_guard "Install existing FORWARD policy rule" "$?"
iptables -w 5 -C FORWARD -m string --algo bm --string "BitTorrent protocol" -j DROP 2>/dev/null || iptables -w 5 -A FORWARD -m string --algo bm --string "BitTorrent protocol" -j DROP || report_guard "Install existing FORWARD policy rule" "$?"
iptables -w 5 -C FORWARD -m string --algo bm --string "peer_id=" -j DROP 2>/dev/null || iptables -w 5 -A FORWARD -m string --algo bm --string "peer_id=" -j DROP || report_guard "Install existing FORWARD policy rule" "$?"
iptables -w 5 -C FORWARD -m string --algo bm --string ".torrent" -j DROP 2>/dev/null || iptables -w 5 -A FORWARD -m string --algo bm --string ".torrent" -j DROP || report_guard "Install existing FORWARD policy rule" "$?"
iptables -w 5 -C FORWARD -m string --algo bm --string "announce.php?passkey=" -j DROP 2>/dev/null || iptables -w 5 -A FORWARD -m string --algo bm --string "announce.php?passkey=" -j DROP || report_guard "Install existing FORWARD policy rule" "$?"
iptables -w 5 -C FORWARD -m string --algo bm --string "torrent" -j DROP 2>/dev/null || iptables -w 5 -A FORWARD -m string --algo bm --string "torrent" -j DROP || report_guard "Install existing FORWARD policy rule" "$?"
iptables -w 5 -C FORWARD -m string --algo bm --string "announce" -j DROP 2>/dev/null || iptables -w 5 -A FORWARD -m string --algo bm --string "announce" -j DROP || report_guard "Install existing FORWARD policy rule" "$?"
iptables -w 5 -C FORWARD -m string --algo bm --string "info_hash" -j DROP 2>/dev/null || iptables -w 5 -A FORWARD -m string --algo bm --string "info_hash" -j DROP || report_guard "Install existing FORWARD policy rule" "$?"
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
/etc/init.d/nginx restart
/etc/init.d/ssh restart
/etc/init.d/dropbear restart
/etc/init.d/fail2ban restart
/etc/init.d/vnstat restart
systemctl restart haproxy
/etc/init.d/cron restart
systemctl daemon-reload
systemctl start netfilter-persistent
systemctl enable --now nginx
systemctl enable --now xray
systemctl enable --now rc-local
systemctl enable --now dropbear
systemctl enable --now cron
systemctl enable --now haproxy
systemctl enable --now netfilter-persistent
systemctl enable --now ws
systemctl enable --now fail2ban
# Preserve administrator shell history.
# Do not disable future administrator shell history.
cd
rm -f /root/openvpn
rm -f /root/key.pem
rm -f /root/cert.pem
print_success "All Packet"
}
function menu(){
clear
print_install "Memasang Menu Packet"
local tmp; tmp=$(mktemp -d) || { report_guard "Create temporary menu directory" "$?"; return 1; }
repo_get Cdy/menu.zip "$tmp/menu.zip" && (cd "$tmp" && 7z x -y -pHeyHeyMauDecryptYaAwokawok menu.zip >/dev/null) || { report_guard "Download/extract menu archive" "$?"; rm -rf "$tmp"; return 1; }
[[ -f "$tmp/menu/optional-features" && -f "$tmp/menu/optional-lib/common.sh" ]] || { echo "Arsip menu bukan versi optional"; rm -rf "$tmp"; return 1; }
install -d -m 755 /usr/local/sbin /usr/local/lib/autoscript-optional
cp -a "$tmp/menu/optional-lib/." /usr/local/lib/autoscript-optional/ || { report_guard "Copy menu files" "$?"; return 1; }
rm -rf "$tmp/menu/optional-lib"
chmod +x "$tmp/menu/"*; cp -a "$tmp/menu/." /usr/local/sbin/ || { report_guard "Copy menu files" "$?"; return 1; }
install -d -m 700 /etc/autoscript-optional
printf '%s\n' "$REPO_BRANCH" >/etc/autoscript-optional/repo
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
cat >/etc/cron.d/logclean <<-END
SHELL=/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
*/10 * * * * root truncate -s 0 /var/log/syslog && truncate -s 0 /var/log/nginx/error.log && truncate -s 0 /var/log/nginx/access.log && truncate -s 0 /var/log/xray/error.log && truncate -s 0 /var/log/xray/access.log
END
chmod 644 /root/.profile
cat >/etc/cron.d/daily_reboot <<-END
SHELL=/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
0 3 * * * root /sbin/reboot
END
echo "*/1 * * * * root echo -n > /var/log/nginx/access.log" >/etc/cron.d/log.nginx
echo "*/1 * * * * root echo -n > /var/log/xray/access.log" >>/etc/cron.d/log.xray
# Preserve stock cron as fallback if the GitHub log manager cannot be installed.
log_tmp=$(mktemp) && {
    repo_get Fls/log-management.sh "$log_tmp" && bash -n "$log_tmp" && bash "$log_tmp" --install || { report_guard "Smart Log Management" "$?"; echo "Log management gagal; konfigurasi cron lama dipertahankan" >&2; }
    rm -f -- "$log_tmp"
} || report_guard "Create/install log manager temporary file" "$?"
service cron restart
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
systemctl daemon-reload
systemctl start netfilter-persistent
systemctl enable --now rc-local
systemctl enable --now cron
systemctl enable --now netfilter-persistent
systemctl restart nginx
systemctl restart xray
systemctl restart cron
systemctl restart haproxy
print_success "Enable Service"
clear
}
function instal(){
clear
report_stage "HAProxy dependencies"
first_setup
report_stage "Xray folders"
make_folder_xray || { report_event FATAL "Existing account database" 1 "Fresh install blocked to protect subscriber records"; exit 1; }
report_stage "Domain"
report_private pasang_domain
report_stage "Nginx package"
nginx_install
report_stage "Main packages"
base_package
if declare -F password_default >/dev/null 2>&1; then
  report_stage "Default password"
  report_private password_default
fi
report_stage "SSL"
report_continue_stage "SSL" report_private pasang_ssl
report_stage "Xray and proxy configuration"
report_continue_stage "Xray / proxy configuration" install_xray
report_stage "SSH authentication setup"
report_private ssh
report_stage "Core Limit"
report_continue_stage "Core Limit" core_limit
report_stage "SSHD"
ins_SSHD
report_stage "Dropbear"
ins_dropbear
report_stage "VnStat"
ins_vnstat
report_stage "Backup configuration"
report_private ins_backup
report_stage "Swap and adaptive kernel"
ins_swab
report_stage "Fail2ban"
ins_Fail2ban
report_stage "WebSocket proxy"
ins_epro
report_stage "Restart services"
ins_restart
report_stage "Menu"
report_continue_stage "Menu optional" report_private menu
report_stage "Profile and Smart Log Management"
profile
report_stage "Enable services"
enable_services
report_stage "Service health management"
# Deploy through the same GitHub/local source path, never alter daily_reboot.
health_tmp=$(mktemp) && {
    repo_get Fls/health-management.sh "$health_tmp" && grep -qx '# AUTOSCRIPT SERVICE HEALTH V1' "$health_tmp" && bash -n "$health_tmp" && bash "$health_tmp" --install || { report_guard "Service health management" "$?"; echo "Health management gagal; jadwal reboot original tetap berlaku" >&2; }
    rm -f -- "$health_tmp"
} || report_guard "Create health manager temporary file" "$?"
report_stage "Firewall policy review"
if command -v iptables >/dev/null 2>&1; then
    if iptables -S INPUT 2>/dev/null | grep -qx -- '-P INPUT ACCEPT'; then
        report_event WARN "Firewall INPUT" 0 "INPUT policy ACCEPT; review exposed ports and custom firewall before production"
    fi
fi
report_stage "Installation notification"
report_private restart_system
}
instal
report_stage "Final system configuration"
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
# Preserve administrator shell history.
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
REPORT_REACHED_END=1
report_finish 0
if (( REPORT_FINAL_RC != 0 )); then
    echo "Installation finished with incomplete critical operations. Check the report above; automatic reboot skipped." >&2
    # Screen otherwise closes as soon as the installer exits, hiding the report.
    if [[ -t 0 ]]; then read -rp "Press [ Enter ] to exit (no reboot): " || :; fi
    exit "$REPORT_FINAL_RC"
fi
read -p "Press [ Enter ]  TO REBOOT"
clear
reboot || {
    reboot_rc=$?
    report_event FAILED "reboot" "$reboot_rc" "Reboot command failed after final report"
    if (( REPORT_READY )); then printf '\nREBOOT FAILED (exit %s)\n' "$reboot_rc" >> "$REPORT_SUMMARY"; fi
    exit "$reboot_rc"
}
