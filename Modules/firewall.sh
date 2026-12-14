#!/bin/bash
# Stage 5: preserve existing firewall policies. Only original forwarding filters.
set -euo pipefail
managed() {
    systemctl is-active --quiet firewalld || systemctl is-active --quiet nftables || (command -v ufw >/dev/null && LC_ALL=C ufw status | grep -q '^Status: active')
}
case ${1:-} in
managed) managed ;;
legacy-filter)
    if managed; then echo 'Firewall dikelola UFW/firewalld/nftables; rule legacy tidak dipasang.'; exit 0; fi
    # No flush or default-policy changes; preserve original filter semantics.
    for pattern in get_peers announce_peer find_node BitTorrent 'BitTorrent protocol' 'peer_id=' .torrent 'announce.php?passkey=' torrent announce info_hash; do
        rc=0
        iptables -w 5 -C FORWARD -m string --algo bm --string "$pattern" -j DROP 2>/dev/null || rc=$?
        case $rc in
            0) : ;;
            1) iptables -w 5 -A FORWARD -m string --algo bm --string "$pattern" -j DROP ;;
            *) echo "Gagal membaca firewall: $rc" >&2; exit "$rc" ;;
        esac
    done
    netfilter-persistent save ;;
status)
    if managed; then echo 'UFW/firewalld/nftables aktif'; fi
    ss -lntu
    iptables -w 5 -S
    echo 'Duplicate exact FORWARD rules (review only):'
    iptables -w 5 -S FORWARD | sort | uniq -d
    iptables -w 5 -t nat -S
    if command -v ip6tables >/dev/null; then ip6tables -w 5 -S; fi ;;
*) echo 'Usage: firewall.sh managed|legacy-filter|status' >&2; exit 2;;
esac
