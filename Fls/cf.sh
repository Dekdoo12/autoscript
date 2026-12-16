#!/bin/bash
MYIP=$(wget -qO- icanhazip.com);
apt install jq curl -y
clear
echo -e ""
echo -e "\033[96;1m============================\033[0m"
echo -e "\033[95;1m      INPUT SUBDOMAIN  \033[0m"
echo -e "\033[96;1m============================\033[0m"
echo -e "\033[91;1m Note. Pilih salah satu domain :\033[0m \033[93m 1. vpnnewbie.my.id  2. newbie-store.my.id\033[0m"
echo -e "\033[91;1m Note. contoh Subdomain :\033[0m \033[93m Newbie \033[0m"
read -p "PILIH DOMAIN    :  " DO
echo -e " "
read -p "SUBDOMAIN		 :  " SUB
echo -e ""
read -p "IP		         :  " IP
echo -e ""
SUB_DOMAIN=${SUB}.${DO}
NS_DOMAIN=*.${SUB_DOMAIN}
CF_TOKEN_FILE=/etc/autoscript-optional/cloudflare-token
if [[ ! -f "$CF_TOKEN_FILE" || -L "$CF_TOKEN_FILE" || ! -O "$CF_TOKEN_FILE" || $(stat -c %a "$CF_TOKEN_FILE") != 600 ]]; then
    echo 'Cloudflare: konfigurasi token lokal privat diperlukan.' >&2; exit 1
fi
CF_KEY=$(cat -- "$CF_TOKEN_FILE") || exit 1
[[ $CF_KEY =~ ^[A-Za-z0-9_-]+$ ]] || { echo 'Cloudflare: format token tidak valid.' >&2; exit 1; }
cf_api() { curl --config <(printf 'header = "Authorization: Bearer %s"
' "$CF_KEY") "$@"; }
set -euo pipefail
echo "Pointing Domain for $SUB_DOMAIN..."
ZONE=$(
		cf_api -sLX GET "https://api.cloudflare.com/client/v4/zones?name=${DO}&status=active" \
		-H "Content-Type: application/json" | jq -r .result[0].id
	)

	RECORD=$(
		cf_api -sLX GET "https://api.cloudflare.com/client/v4/zones/${ZONE}/dns_records?name=${SUB_DOMAIN}" \
		-H "Content-Type: application/json" | jq -r .result[0].id
	)

		RECORD1=$(
		cf_api -sLX GET "https://api.cloudflare.com/client/v4/zones/${ZONE}/dns_records?name=${NS_DOMAIN}" \
		-H "Content-Type: application/json" | jq -r .result[0].id
	)

	if [[ "${#RECORD}" -le 10 ]]; then
		RECORD=$(
			cf_api -sLX POST "https://api.cloudflare.com/client/v4/zones/${ZONE}/dns_records" \
			-H "Content-Type: application/json" \
			--data '{"type":"A","name":"'${SUB_DOMAIN}'","content":"'${IP}'","proxied":false}' | jq -r .result.id
		)
	else
		RESULT=$(
		cf_api -sLX PUT "https://api.cloudflare.com/client/v4/zones/${ZONE}/dns_records/${RECORD}" \
		-H "Content-Type: application/json" \
		--data '{"type":"A","name":"'${SUB_DOMAIN}'","content":"'${IP}'","proxied":false}'
	)
	fi
		
	if [[ "${#RECORD1}" -le 10 ]]; then
		RECORD2=$(
			cf_api -sLX POST "https://api.cloudflare.com/client/v4/zones/${ZONE}/dns_records" \
			-H "Content-Type: application/json" \
			--data '{"type":"A","name":"'${NS_DOMAIN}'","content":"'${IP}'","proxied":true}' | jq -r .result.id
		)
	else

	RESULT2=$(
		cf_api -sLX PUT "https://api.cloudflare.com/client/v4/zones/${ZONE}/dns_records/${RECORD1}" \
		-H "Content-Type: application/json" \
		--data '{"type":"A","name":"'${NS_DOMAIN}'","content":"'${IP}'","proxied":true}'
	)	
	fi
echo "$SUB_DOMAIN" > /root/domain
echo "$SUB_DOMAIN" > /root/scdomain
echo "$SUB_DOMAIN" > /etc/xray/domain
echo "$SUB_DOMAIN" > /etc/v2ray/domain
echo "$SUB_DOMAIN" > /etc/xray/scdomain
echo "IP=$SUB_DOMAIN" > /var/lib/kyt/ipvps.conf
cd
