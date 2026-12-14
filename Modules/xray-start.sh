#!/bin/bash
# Shared startup checks for the fresh installer and Fix Xray. Source, do not execute.
kizaru_xray_paths() {
    local f
    install -d -m 755 /etc/xray /usr/local/share/xray /etc/tmpfiles.d || return 1
    install -d -o www-data -g www-data -m 755 /var/log/xray /run/xray || return 1
    for f in /var/log/xray/access.log /var/log/xray/error.log; do
        [[ ! -L "$f" ]] || return 1
        touch "$f" && chown www-data:www-data "$f" && chmod 640 "$f" || return 1
    done
    printf 'd /run/xray 0755 www-data www-data -\n' > /etc/tmpfiles.d/xray.conf || return 1
    chown root:www-data /etc/xray/config.json && chmod 640 /etc/xray/config.json || return 1
    chmod 755 /etc/xray || return 1
    for f in /usr/local/share/xray/{geoip,geosite}.dat; do
        test -s "$f" && chmod 644 "$f" || return 1
    done
}
kizaru_xray_test() {
    /usr/local/bin/xray version || return 1
    runuser -u www-data -- env XRAY_LOCATION_ASSET=/usr/local/share/xray /usr/local/bin/xray run -test -format=json -config /etc/xray/config.json
}
kizaru_xray_diagnostics() {
    systemctl status xray --no-pager -l >&2 || true
    journalctl -u xray -n 25 --no-pager >&2 || true
    # Do not print customer access logs.
}
kizaru_xray_ready() {
    local n port ready ports reason="Xray tidak aktif"
    ports=$(/usr/bin/python3 -c 'import json,re; c=json.loads(re.sub(r"(?m)^\s*#[^\n]*", "", open("/etc/xray/config.json").read())); print(" ".join(str(i["port"]) for i in c["inbounds"] if str(i.get("port", "")) in {str(p) for p in range(10001,10009)}))') || return 1
    [[ -n "$ports" ]] || { echo "Tidak ada listener VPN standar yang dapat divalidasi." >&2; return 1; }
    echo "Memastikan listener dan endpoint Xray siap..."
    for ((n=0;n<12;n++)); do
        if systemctl is-active --quiet xray; then
            ready=1
            for port in $ports; do
                if ! ss -H -ltn "sport = :$port" | grep -q .; then reason="Listener TCP $port belum tersedia"; ready=0; break; fi
            done
            if ((ready)); then
                if grep -Fq '/run/kizaru-xray-api/api.sock,0600' /etc/xray/config.json; then
                    [[ -S /run/kizaru-xray-api/api.sock ]] || { reason="Socket API Unix tidak terbentuk: /run/kizaru-xray-api/api.sock"; sleep 1; continue; }
                    if ! /usr/local/bin/xray api statsquery --server=unix:///run/kizaru-xray-api/api.sock -pattern 'user>>>' -timeout 5 >/dev/null; then reason="StatsService tidak merespons melalui Unix socket"; sleep 1; continue; fi
                fi
                return 0
            fi
        fi
        sleep 1
    done
    echo "Xray tidak siap: $reason" >&2
    kizaru_xray_diagnostics
    return 1
}
kizaru_xray_start() {
    kizaru_xray_paths && kizaru_xray_test || return 1
    systemctl daemon-reload || return 1
    systemctl reset-failed xray 2>/dev/null || true
    systemctl enable xray || return 1
    systemctl restart xray || { kizaru_xray_diagnostics; return 1; }
    kizaru_xray_ready
}
