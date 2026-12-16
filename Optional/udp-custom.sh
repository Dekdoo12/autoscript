#!/bin/bash
install_udp_custom() {
 mkdir -p /root/udp || return
 curl -fLsS --retry 2 --connect-timeout 15 --max-time 120 'https://drive.google.com/uc?export=download&id=1_VyhL5BILtoZZTW4rhnUiYzc4zHOsXQ8' -o /root/udp/udp-custom && optional_binary /root/udp/udp-custom || { echo 'Binary UDP-Custom tidak valid / URL berubah'; return 1; }
 curl -fLsS --retry 2 --connect-timeout 15 --max-time 120 'https://drive.google.com/uc?export=download&id=1_XNXsufQXzcTUVVKQoBeX5Ig0J7GngGM' -o /root/udp/config.json && jq -e 'type=="object"' /root/udp/config.json >/dev/null || return
 chmod 755 /root/udp/udp-custom; chmod 600 /root/udp/config.json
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
}
remove_udp_custom() { rm -rf /root/udp /etc/systemd/system/udp-custom.service.d /var/log/udp-custom; rm -f /etc/systemd/system/udp-custom.service /var/log/udp.log; }
