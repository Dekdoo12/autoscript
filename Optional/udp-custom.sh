#!/bin/bash
install_udp_custom() (
 local tmp
 tmp=$(mktemp -d) || return 1
 trap 'rm -rf -- "$tmp"' EXIT
 # Verify both assets in private staging before touching the installed directory.
 curl -fLsS --proto '=https' --proto-redir '=https' --retry 2 --max-time 120 'https://drive.google.com/uc?export=download&id=1_VyhL5BILtoZZTW4rhnUiYzc4zHOsXQ8' -o "$tmp/udp-custom" && [[ $(head -c4 "$tmp/udp-custom") == $'\x7fELF' ]] || { echo 'Binary UDP-Custom tidak valid / URL berubah'; return 1; }
 curl -fLsS --proto '=https' --proto-redir '=https' --retry 2 --max-time 120 'https://drive.google.com/uc?export=download&id=1_XNXsufQXzcTUVVKQoBeX5Ig0J7GngGM' -o "$tmp/config.json" && jq -e 'type=="object"' "$tmp/config.json" >/dev/null || return 1
 optional_external_verify udp-custom "$tmp/udp-custom" && optional_external_verify udp-custom-config "$tmp/config.json" || return 1
 mkdir -p /root/udp && install -m 755 "$tmp/udp-custom" /root/udp/udp-custom && install -m 600 "$tmp/config.json" /root/udp/config.json || return 1
 cat >/etc/systemd/system/udp-custom.service <<'EOF'
[Unit]
Description=UDP Custom by ePro Dev. Team
After=network-online.target
[Service]
User=root
Type=simple
ExecStart=/root/udp/udp-custom server
WorkingDirectory=/root/udp/
Restart=always
RestartSec=2s
[Install]
WantedBy=multi-user.target
EOF
)
remove_udp_custom() { rm -rf /root/udp /etc/systemd/system/udp-custom.service.d /var/log/udp-custom; rm -f /etc/systemd/system/udp-custom.service /var/log/udp.log; }
