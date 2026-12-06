#!/usr/bin/env bash
#
# pulzr-firmware verify refuses a signed image older than the running release
# unless --allow-downgrade names who asked, and logs that it let one through.
# A development build (-dev) takes any release; an image whose manifest names
# no release is refused like an older one. (Audit 4 Dec 2026, G4.)
#
#   UCODE=/path/to/ucode scripts/test-firmware-downgrade.sh
#
# Real signatures: a throwaway Ed25519 key signs each manifest the way the
# release job does, and the script checks it with the openssl it runs on a
# gateway. jsonfilter and logger are stubbed; the ordering is the shipped
# release.uc, run by the given ucode.

set -uo pipefail

UCODE="${UCODE:-ucode}"
command -v "${UCODE}" >/dev/null 2>&1 || { echo "ucode not found; set UCODE=/path/to/ucode" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "python3 is required (for the jsonfilter stub)" >&2; exit 2; }
UCODE="$(command -v "${UCODE}")"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASE="${ROOT_DIR}/feed/pulzr-base/files"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT
STUBS="${SANDBOX}/bin"
mkdir -p "${STUBS}"

openssl genpkey -algorithm ed25519 -out "${SANDBOX}/key.pem" 2>/dev/null \
    && openssl pkey -in "${SANDBOX}/key.pem" -pubout -out "${SANDBOX}/pub.pem" 2>/dev/null \
    || { echo "this openssl cannot make Ed25519 keys" >&2; exit 2; }

cat > "${STUBS}/jsonfilter" <<'PY'
#!/usr/bin/env python3
import json, sys
args = sys.argv[1:]
expr = args[args.index('-e') + 1]
src = open(args[args.index('-i') + 1]) if '-i' in args else sys.stdin
try:
    value = json.load(src)
    for part in filter(None, expr[2:].split('.')):
        value = value[part]
except Exception:
    sys.exit(1)
print(value)
PY
chmod +x "${STUBS}/jsonfilter"
printf '#!/bin/sh\nshift 4\necho "$*" >> "%s/log"\n' "${SANDBOX}" > "${STUBS}/logger"
chmod +x "${STUBS}/logger"
command -v sha256sum >/dev/null || { printf '#!/bin/sh\nshasum -a 256 "$@"\n' > "${STUBS}/sha256sum"; chmod +x "${STUBS}/sha256sum"; }

# The ordering as shipped, from the sandbox rather than /usr/share.
sed "s#/usr/share/pulzr/release.uc#${SANDBOX}/release.uc#" \
    "${BASE}/usr/libexec/pulzr/release-older" > "${SANDBOX}/release-older.uc"
cp "${BASE}/usr/share/pulzr/release.uc" "${SANDBOX}/release.uc"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "${UCODE}" "${SANDBOX}/release-older.uc" > "${SANDBOX}/release-older"
chmod +x "${SANDBOX}/release-older"

# pulzr-firmware, with its gateway paths pointed into the sandbox. The running
# release comes from the environment instead of board.conf.
sed -e 's|^\. /etc/pulzr/board.conf|:|' \
    -e "s|/etc/pulzr/firmware.pub|${SANDBOX}/pub.pem|" \
    -e "s|/usr/libexec/pulzr/release-older|${SANDBOX}/release-older|" \
    "${BASE}/usr/sbin/pulzr-firmware" > "${SANDBOX}/pulzr-firmware"

IMAGE="${SANDBOX}/image.img"
head -c 8192 /dev/urandom > "${IMAGE}"
sha="$(sha256sum "${IMAGE}" | cut -d' ' -f1)"

# A manifest the way the release job writes one: the body base64, signed as
# that text.
manifest() {
    local out="${SANDBOX}/$1.json"
    printf '{"sha256":"%s","version":"%s","tag":"%s"}' "${2:-${sha}}" "$1" "$1" \
        | openssl base64 -A > "${SANDBOX}/body"
    openssl pkeyutl -sign -inkey "${SANDBOX}/key.pem" -rawin -in "${SANDBOX}/body" \
        | openssl base64 -A > "${SANDBOX}/sig"
    printf '{"manifest":"%s","signature":"%s"}' "$(cat "${SANDBOX}/body")" "$(cat "${SANDBOX}/sig")" > "${out}"
    echo "${out}"
}

fail=0
# expect <want rc> <running> <manifest> [extra args] — runs verify, checks rc.
expect() {
    local want="$1" running="$2" mani="$3"; shift 3
    local err rc
    err="$(PULZR_VERSION="${running}" PATH="${STUBS}:${PATH}" sh "${SANDBOX}/pulzr-firmware" \
              verify "${IMAGE}" "${mani}" "$@" 2>&1 >/dev/null)"
    rc=$?
    if [ "${rc}" -ne "${want}" ]; then
        echo "FAIL: running ${running}, $(basename "${mani}" .json) $*: exit ${rc}, want ${want} (${err})"
        fail=1
    fi
    LAST="${err}"
}

expect 0 0.4.0 "$(manifest 0.4.1)"
expect 0 0.4.0 "$(manifest 0.4.0)"
expect 0 0.4.0-rc8 "$(manifest v0.4.0-rc.9)"
expect 3 0.4.1 "$(manifest 0.4.0)"
case "${LAST}" in *"older than this gateway's 0.4.1"*) ;; *) echo "FAIL: refusal says: ${LAST}"; fail=1 ;; esac
expect 3 v0.4.0-rc.10 "$(manifest 0.4.0-rc9)"

: > "${SANDBOX}/log"
expect 0 0.4.1 "$(manifest 0.4.0)" --allow-downgrade 'staff@pulzr.net'
grep -q "downgrade allowed by staff@pulzr.net: 0.4.0 is older than this gateway's 0.4.1" "${SANDBOX}/log" \
    || { echo "FAIL: an allowed downgrade was not logged: $(cat "${SANDBOX}/log")"; fail=1; }
expect 0 0.4.1 "$(manifest 0.4.0)" --allow-downgrade 'x;rm -rf /'
grep -q "downgrade allowed by xrm-rf:" "${SANDBOX}/log" \
    || { echo "FAIL: who asked was not reduced to a safe name: $(cat "${SANDBOX}/log")"; fail=1; }
expect 1 0.4.1 "$(manifest 0.4.0)" --allow-downgrade ''

expect 3 0.4.1 "$(manifest garbage)"
case "${LAST}" in *"does not say which release"*) ;; *) echo "FAIL: refusal says: ${LAST}"; fail=1 ;; esac

expect 0 0.4.1-dev "$(manifest 0.3.6)"

# Still a signature check first: a newer release that is not this image fails.
expect 1 0.4.0 "$(manifest 0.4.1 0000000000000000000000000000000000000000000000000000000000000000)"

[ "${fail}" -eq 0 ] && echo "firmware downgrade: ok"
exit "${fail}"
