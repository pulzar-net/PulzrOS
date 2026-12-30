#!/usr/bin/env bash
#
# A manager's own HTTPS CA (tlsCa), with the curl an image really has.
#
#   scripts/test-manager-tls.sh
#
# manager_tls says what curl trusts through a curlrc, and what curl does with
# one is curl's: it adds a CA file to the directory of public CAs it was built
# with, and skips a file that is not there and goes on with those. Both let
# somebody between a gateway and its manager with any public certificate, and
# neither shows with a stub. So: OpenWrt's root filesystem, its curl, a server
# with a certificate from a private CA, and a public site. Needs docker.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="${OPENWRT_ROOTFS:-openwrt/rootfs:x86-64-v25.12.0}"
PUBLIC="${PUBLIC_URL:-https://openwrt.org/}"

dir="$(mktemp -d)"
trap 'rm -rf "${dir}"' EXIT
cp "${ROOT_DIR}/feed/pulzr-base/files/usr/share/pulzr/manager.sh" "${dir}/manager.sh"
cd "${dir}"
ec="-newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes"
# shellcheck disable=SC2086
openssl req -x509 ${ec} -days 30 -keyout ca.key -out ca.pem -subj /CN=private-ca 2>/dev/null
# shellcheck disable=SC2086
openssl req ${ec} -keyout server.key -out server.csr -subj /CN=manager.test 2>/dev/null
printf 'subjectAltName=DNS:manager.test' > ext
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 30 -extfile ext \
    -out server.pem 2>/dev/null
openssl x509 -in ca.pem -outform DER | openssl base64 -A > ca.b64
chmod -R a+rX . ; chmod a+r server.key

docker run --rm -e PUBLIC="${PUBLIC}" -v "${dir}:/t:ro" "${IMAGE}" sh -c '
mkdir -p /var/lock /var/run
{ apk update && apk add curl openssl-util ca-bundle; } >/dev/null 2>&1 || { echo "could not install curl"; exit 2; }
curl -V | head -n1
echo "127.0.0.1 manager.test" >> /etc/hosts
openssl s_server -accept 8443 -cert /t/server.pem -key /t/server.key -www >/dev/null 2>&1 &
sleep 1
. /t/manager.sh
fail=0
# want <reached|refused> <what> <url>
want() {
    got=refused
    curl -sS -o /dev/null -m 20 "$3" 2>/tmp/err && got=reached
    if [ "${got}" = "$1" ]; then echo "ok   $2: ${got}"
    else echo "FAIL $2: ${got}, not $1: $(cat /tmp/err)"; fail=1; fi
}
touch /etc/config/pulzr
uci set pulzr.manager=manager
manager_tls
want reached "no CA of its own: a public site" "${PUBLIC}"
want refused "no CA of its own: a private one" https://manager.test:8443/
uci set pulzr.manager.tls_ca="$(cat /t/ca.b64)"
manager_tls
want reached "its own CA: the manager" https://manager.test:8443/
want refused "its own CA: a public site" "${PUBLIC}"
uci set pulzr.manager.tls_ca=bm8=
manager_tls
want refused "a CA that cannot be read: the manager" https://manager.test:8443/
want refused "a CA that cannot be read: a public site" "${PUBLIC}"
uci delete pulzr.manager.tls_ca
manager_tls
want reached "taken away again: a public site" "${PUBLIC}"
exit "${fail}"'
