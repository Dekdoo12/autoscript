#!/bin/bash
MYIP=$(curl -q -fsS --connect-timeout 5 --max-time 15 https://ipv4.icanhazip.com) || exit 1;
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
[[ $DO =~ ^[A-Za-z0-9.-]+$ && $DO == *.* && $DO != *..* && $SUB =~ ^[A-Za-z0-9-]+$ ]] || { echo 'Domain tidak valid.' >&2; exit 1; }
python3 - "$IP" <<'PYIP' || exit 1
import ipaddress,sys
ipaddress.IPv4Address(sys.argv[1])
PYIP
SUB_DOMAIN=${SUB}.${DO}
NS_DOMAIN=*.${SUB_DOMAIN}
# Use administrator's own local token; do not ship a shared credential.
CF_KEY="${KIZARU_CF_TOKEN:-}"
if [[ -z $CF_KEY ]]; then read -r -s -p "Cloudflare API token (DNS zone own): " CF_KEY; echo; fi
[[ -n $CF_KEY ]] || { echo 'Token Cloudflare diperlukan.' >&2; exit 1; }
set -euo pipefail
echo "Pointing Domain for $SUB_DOMAIN..."
ZONE=$(
		curl -q -fsS --connect-timeout 5 --max-time 30 -X GET "https://api.cloudflare.com/client/v4/zones?name=${DO}&status=active" \
		-H "Authorization: Bearer ${CF_KEY}" \
		-H "Content-Type: application/json" | jq -r .result[0].id
	)

	RECORD=$(
		curl -q -fsS --connect-timeout 5 --max-time 30 -X GET "https://api.cloudflare.com/client/v4/zones/${ZONE}/dns_records?name=${SUB_DOMAIN}" \
		-H "Authorization: Bearer ${CF_KEY}" \
		-H "Content-Type: application/json" | jq -r .result[0].id
	)

		RECORD1=$(
		curl -q -fsS --connect-timeout 5 --max-time 30 -X GET "https://api.cloudflare.com/client/v4/zones/${ZONE}/dns_records?name=${NS_DOMAIN}" \
		-H "Authorization: Bearer ${CF_KEY}" \
		-H "Content-Type: application/json" | jq -r .result[0].id
	)

	if [[ "${#RECORD}" -le 10 ]]; then
		RECORD=$(
			curl -q -fsS --connect-timeout 5 --max-time 30 -X POST "https://api.cloudflare.com/client/v4/zones/${ZONE}/dns_records" \
			-H "Authorization: Bearer ${CF_KEY}" \
			-H "Content-Type: application/json" \
			--data '{"type":"A","name":"'${SUB_DOMAIN}'","content":"'${IP}'","proxied":false}' | jq -r .result.id
		)
	else
		RESULT=$(
		curl -q -fsS --connect-timeout 5 --max-time 30 -X PUT "https://api.cloudflare.com/client/v4/zones/${ZONE}/dns_records/${RECORD}" \
		-H "Authorization: Bearer ${CF_KEY}" \
		-H "Content-Type: application/json" \
		--data '{"type":"A","name":"'${SUB_DOMAIN}'","content":"'${IP}'","proxied":false}'
	)
	fi
		
	if [[ "${#RECORD1}" -le 10 ]]; then
		RECORD2=$(
			curl -q -fsS --connect-timeout 5 --max-time 30 -X POST "https://api.cloudflare.com/client/v4/zones/${ZONE}/dns_records" \
			-H "Authorization: Bearer ${CF_KEY}" \
			-H "Content-Type: application/json" \
			--data '{"type":"A","name":"'${NS_DOMAIN}'","content":"'${IP}'","proxied":true}' | jq -r .result.id
		)
	else

	RESULT2=$(
		curl -q -fsS --connect-timeout 5 --max-time 30 -X PUT "https://api.cloudflare.com/client/v4/zones/${ZONE}/dns_records/${RECORD1}" \
		-H "Authorization: Bearer ${CF_KEY}" \
		-H "Content-Type: application/json" \
		--data '{"type":"A","name":"'${NS_DOMAIN}'","content":"'${IP}'","proxied":true}'
	)	
	fi
echo "$SUB_DOMAIN" > /root/domain
echo "$SUB_DOMAIN" > /root/scdomain
echo "$SUB_DOMAIN" > /etc/xray/domain
[[ ! -d /etc/v2ray ]] || echo "$SUB_DOMAIN" > /etc/v2ray/domain
echo "$SUB_DOMAIN" > /etc/xray/scdomain
echo "IP=$SUB_DOMAIN" > /var/lib/kyt/ipvps.conf
cd
