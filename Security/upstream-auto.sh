#!/bin/bash
# Trust only explicit upstream endpoints; never calculate a pin from a downloaded binary.
# Sourced after verify.sh. Runtime checksums from publisher HTTPS are not independent signatures.
kizaru_https() {
    curl --proto '=https' --proto-redir '=https' -fLsS --connect-timeout 15 --max-time 300 --retry 2 -o "$2" "$1"
}
kizaru_publisher_hash() (
    set -e
    local label=$1 url=$2 sidecar name tmp
    case "$label:$url" in
        xray-release:https://github.com/XTLS/Xray-core/releases/download/v1.8.24/Xray-linux-64.zip) sidecar="$url.dgst"; name=Xray-linux-64.zip ;;
        geoip:https://github.com/Loyalsoldier/v2ray-rules-dat/releases/download/*/geoip.dat|geosite:https://github.com/Loyalsoldier/v2ray-rules-dat/releases/download/*/geosite.dat) sidecar="$url.sha256sum"; name=${url##*/} ;;
        *) echo "Hash terpercaya belum tersedia: $label. Isi Security/upstream.sha256 setelah verifikasi publisher." >&2; return 1 ;;
    esac
    tmp=$(mktemp) || exit 1; trap 'rm -f -- "$tmp"' EXIT
    kizaru_https "$sidecar" "$tmp" || exit 1
    python3 - "$tmp" "$name" "$label" <<'PY'
import pathlib,re,sys
p,name,label=sys.argv[1:]
f=pathlib.Path(p)
if f.stat().st_size > 16384: sys.exit('Checksum upstream terlalu besar')
values=[]
for line in f.read_text(encoding='ascii').splitlines():
    if label=='xray-release':
        # OpenSSL dgst output (filename removed by Xray release workflow).
        m=re.fullmatch(r'\s*SHA(?:2-)?256\s*(?:\('+re.escape(name)+r'\))?\s*=\s*([0-9a-fA-F]{64})\s*',line,re.I)
    else:
        m=re.fullmatch(r'([0-9a-fA-F]{64})(?:[ \t]+\*?'+re.escape(name)+r')?\s*',line)
    if m: values.append(m.group(1).lower())
if len(values)!=1: sys.exit('Checksum resmi tidak valid atau ambigu: '+label)
print(values[0])
PY
)
kizaru_geo_tag() (
    set -e
    local tmp; tmp=$(mktemp) || exit 1; trap 'rm -f -- "$tmp"' EXIT
    kizaru_https https://api.github.com/repos/Loyalsoldier/v2ray-rules-dat/releases/latest "$tmp" || exit 1
    python3 - "$tmp" <<'PY'
import json,re,sys
with open(sys.argv[1]) as f: data=json.load(f)
tag=data.get('tag_name','')
if not isinstance(tag,str) or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]{0,79}',tag): sys.exit('Tag GeoData tidak valid')
print(tag)
PY
)
kizaru_git_source() (
    set -e
    local label=$1 dest=$2 url ref work actual
    case "$label" in
        acme) url=https://github.com/acmesh-official/acme.sh.git; ref=refs/tags/3.1.6 ;;
        wondershaper) url=https://github.com/magnific0/wondershaper.git; ref=98792b55c2ebf4ab4cafffb0780e0c4185fdc03d ;;
        *) exit 2 ;;
    esac
    work=$(mktemp -d) || exit 1; trap 'rm -rf -- "$work"' EXIT
    # Ignore user/system Git configuration, hooks and URL rewrites; fetch only HTTPS.
    export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0
    git init -q "$work/repo" || exit 1
    git -C "$work/repo" -c protocol.allow=never -c protocol.https.allow=always -c fetch.fsckObjects=true fetch -q --depth=1 --no-tags "$url" "$ref" || exit 1
    if [[ $label == acme ]]; then
        # Signed annotated tag: verify with the bundled maintainer public key.
        git -C "$work/repo" cat-file tag FETCH_HEAD > "$work/tag" || exit 1
        python3 - "$work/tag" "$work/message" "$work/signature" <<'PY' || exit 1
import pathlib,sys
src,msg,sig=map(pathlib.Path,sys.argv[1:]); b=src.read_bytes(); marker=b'-----BEGIN SSH SIGNATURE-----\n'
if b.count(marker)!=1 or b'\ntag 3.1.6\n' not in b: sys.exit('Tag ACME tidak valid')
a,c=b.split(marker); msg.write_bytes(a); sig.write_bytes(marker+c)
PY
        ssh-keygen -Y verify -f "$V5_ROOT/Security/acme.allowed_signers" -I github@neilpang.com -n git -s "$work/signature" < "$work/message" >&2 || exit 1
    else
        actual=$(git -C "$work/repo" rev-parse FETCH_HEAD^{commit}) || exit 1
        [[ $actual == "$ref" ]] || exit 1
    fi
    git -C "$work/repo" fsck --strict --no-reflogs >&2 || exit 1
    git -C "$work/repo" archive --format=tar.gz --prefix=source/ FETCH_HEAD^{commit} > "$work/source.tar.gz" || exit 1
    install -m 600 "$work/source.tar.gz" "$dest"
)
