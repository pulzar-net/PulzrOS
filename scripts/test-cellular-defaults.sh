#!/usr/bin/env bash
#
# 25-pulzr-cellular on a first boot, and on the first boot after an install.
#
#   scripts/test-cellular-defaults.sh
#
# An install keeps the settings and runs every uci-defaults script again. This
# one used to delete wwan and write it afresh, so every install turned
# cellular back on and reset the APN: Big RAK came up from 0.7.31 with its
# switched-off modem running ModemManager again (23 Dec 2026).
#
# uci is a stub over one file of key=value lines: enough for get, set, delete
# and commit, which is all the script uses.

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT_DIR}/feed/pulzr-cellular/files/etc/uci-defaults/25-pulzr-cellular"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT
mkdir -p "${SANDBOX}/bin"
export UCI_STATE="${SANDBOX}/uci"

cat > "${SANDBOX}/bin/uci" <<'STUB'
#!/bin/sh
[ "$1" = -q ] && shift
touch "${UCI_STATE}"
case "$1" in
get)
    line="$(grep -F -- "$2=" "${UCI_STATE}" | grep -v -- "^$2\.")"
    [ -n "${line}" ] || exit 1
    printf '%s\n' "${line#*=}" ;;
set)
    key="${2%%=*}"
    grep -v -F -- "${key}=" "${UCI_STATE}" > "${UCI_STATE}.tmp"
    printf '%s\n' "$2" >> "${UCI_STATE}.tmp"
    mv "${UCI_STATE}.tmp" "${UCI_STATE}" ;;
delete)
    grep -v -e "^$2=" -e "^$2\." "${UCI_STATE}" > "${UCI_STATE}.tmp"
    mv "${UCI_STATE}.tmp" "${UCI_STATE}" ;;
commit) ;;
*) exit 1 ;;
esac
STUB
printf '#!/bin/sh\nexit 1\n' > "${SANDBOX}/bin/pidof"
chmod +x "${SANDBOX}/bin/uci" "${SANDBOX}/bin/pidof"
export PATH="${SANDBOX}/bin:${PATH}"

printf 'PULZR_WAN_CELL_ENABLED=1\n' > "${SANDBOX}/board.conf"
sed -e "s|/etc/pulzr/board.conf|${SANDBOX}/board.conf|" -e 's|/usr/sbin/pulzr-modem-detect|true|' \
    "${SCRIPT}" > "${SANDBOX}/25-pulzr-cellular"

pass=0 fail=0
check() {
    if [ "$3" = "$2" ]; then pass=$((pass + 1)); echo "ok   $1"
    else fail=$((fail + 1)); echo "FAIL $1: got [$3], wanted [$2]"; fi
}
run() { sh "${SANDBOX}/25-pulzr-cellular"; wait; }
get() { uci -q get "network.wwan.$1"; }

run
check "first boot: wwan is an interface" interface "$(uci -q get network.wwan)"
check "first boot: on" 0 "$(get disabled)"
check "first boot: 1NCE's APN" iot.1nce.net "$(get apn)"
check "first boot: behind wired" 20 "$(get metric)"
check "first boot: ModemManager's proto" modemmanager "$(get proto)"

uci set network.wwan.disabled=1
uci set network.wwan.apn=em
uci set network.wwan.device=/sys/devices/platform/101c0000.ehci/usb1/1-1/1-1.1
run
check "after an install: still off" 1 "$(get disabled)"
check "after an install: its APN kept" em "$(get apn)"
check "after an install: its modem kept" /sys/devices/platform/101c0000.ehci/usb1/1-1/1-1.1 "$(get device)"

uci delete network.wwan.signalrate
run
check "after an install: a setting it lacked filled in" 60 "$(get signalrate)"
check "and nothing else changed" 1 "$(get disabled)"

printf 'PULZR_WAN_CELL_ENABLED=0\n' > "${SANDBOX}/board.conf"
rm -f "${UCI_STATE}"
run
check "a board with cellular off gets no wwan" "" "$(uci -q get network.wwan)"

echo
echo "${pass} passed, ${fail} failed"
[ "${fail}" -eq 0 ]
