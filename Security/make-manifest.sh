#!/bin/bash
# Run in repository after reviewed edits, not on a VPS to bypass integrity failure.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
find Bnr Bot Cdy Cfg Enc Fls Modules Security Vpn -type f ! -name SHA256SUMS ! -name SHA256SUMS.new ! -name '*.pyc' ! -path '*/__pycache__/*' -print0 | sort -z | xargs -0 sha256sum > Security/SHA256SUMS.new
# output temp file may have appeared during find; do not hash the manifest itself.
sed -i '/  Security\/SHA256SUMS\.new$/d' Security/SHA256SUMS.new
sha256sum v5.sh update.sh >> Security/SHA256SUMS.new
mv -f Security/SHA256SUMS.new Security/SHA256SUMS
