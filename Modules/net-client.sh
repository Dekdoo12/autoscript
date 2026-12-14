# Bounded interactive network calls, without altering the system curl/wget binaries.
curl() {
    # Preserve explicit timeouts (e.g. 600s for Telegram backup uploads).
    command curl -q --connect-timeout 5 --max-time 30 "$@"
}
wget() {
    # wget timeout is per I/O; outer timeout also limits the total duration.
    command timeout --kill-after=5s 180s wget --timeout=10 --tries=2 "$@"
}
kizaru_ip() { /usr/local/sbin/kizaru-info ip; }
kizaru_authorize() { /usr/local/sbin/kizaru-info authorize || { echo 'Izin tidak valid atau server izin tidak tersedia; operasi dibatalkan.' >&2; return 1; }; }
kizaru_license_display() {
    # Display only. Never treat a missing/expired record as authorization.
    local line
    line=$(/usr/local/sbin/kizaru-info license) || return 1
    read -r username valid <<< "$line"
    [[ -n $username && -n $valid ]]
}
