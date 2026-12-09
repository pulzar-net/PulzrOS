#!/usr/bin/env bash
#
# After a sysupgrade, a board.conf kept from the old image is replaced by the
# new image's, with PULZR_DEV carried over (uci-defaults/03-pulzr-board-conf).
#
#   scripts/test-board-conf.sh

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT_DIR}/feed/pulzr-base/files/etc/uci-defaults/03-pulzr-board-conf"
SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT

pass=0
fail=0
check() {
    local what="$1"; shift
    if "$@" >/dev/null 2>&1; then pass=$((pass + 1)); echo "ok   ${what}"
    else fail=$((fail + 1)); echo "FAIL ${what}"; fi
}

new="BOARD_ID='gl-sft1200'
PULZR_VERSION='0.7.7'"
old="BOARD_ID='gl-sft1200'
PULZR_VERSION='0.7.6'"

# mkroot <name> <image board.conf> [<kept board.conf>]
mkroot() {
    local r="${SANDBOX}/$1"
    mkdir -p "${r}/rom/etc/pulzr" "${r}/etc/pulzr"
    printf '%s\n' "$2" > "${r}/rom/etc/pulzr/board.conf"
    if [ $# -ge 3 ]; then printf '%s\n' "$3" > "${r}/etc/pulzr/board.conf"
    else cp "${r}/rom/etc/pulzr/board.conf" "${r}/etc/pulzr/board.conf"; fi
    echo "${r}"
}
run() { PULZR_ROOT="$1" sh "${SCRIPT}"; }
conf() { cat "$1/etc/pulzr/board.conf"; }

r="$(mkroot dev "${new}" "${old}
PULZR_DEV='1'")"
check "a kept dev board.conf runs" run "${r}"
check "it reports the new version" grep -qx "PULZR_VERSION='0.7.7'" "${r}/etc/pulzr/board.conf"
check "and keeps PULZR_DEV" grep -qx "PULZR_DEV='1'" "${r}/etc/pulzr/board.conf"
check "once" test "$(grep -c PULZR_DEV "${r}/etc/pulzr/board.conf")" = 1
check "the old version is gone" bash -c "! grep -q 0.7.6 '${r}/etc/pulzr/board.conf'"

r="$(mkroot kept "${new}" "${old}")"
run "${r}"
check "a kept board.conf without PULZR_DEV becomes the image's" test "$(conf "${r}")" = "${new}"

r="$(mkroot devimage "${new}
PULZR_DEV='1'" "${old}
PULZR_DEV='1'")"
run "${r}"
check "a dev image's own PULZR_DEV is not doubled" test "$(grep -c PULZR_DEV "${r}/etc/pulzr/board.conf")" = 1

r="$(mkroot clean "${new}")"
before="$(conf "${r}")"
run "${r}"
check "an unkept board.conf is left alone" test "$(conf "${r}")" = "${before}"

r="${SANDBOX}/norom"; mkdir -p "${r}/etc/pulzr"; printf '%s\n' "${old}" > "${r}/etc/pulzr/board.conf"
run "${r}"
check "no /rom: untouched" test "$(conf "${r}")" = "${old}"

r="$(mkroot build "${new}" "${old}")"
IPKG_INSTROOT=/x PULZR_ROOT="${r}" sh "${SCRIPT}"
check "image assembly does nothing" test "$(conf "${r}")" = "${old}"

echo "${pass} ok, ${fail} failed"
[ "${fail}" -eq 0 ]
