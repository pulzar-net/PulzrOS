#!/usr/bin/env bash
#
# The config pulzr-ble writes for pulzr-edge-ble, from
# /usr/libexec/pulzr/edge-config, against a uci stub.
#
#   scripts/test-ble-config.sh
#
# pulzr-edge refuses unknown keys and an empty admit list without admit_all,
# so a config that parses as TOML can still stop the service; the keys and
# their types are checked here against what pulzr-edge's [ble] takes.

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT_DIR}/feed/pulzr-probe/files/usr/libexec/pulzr/edge-config"

command -v python3 >/dev/null 2>&1 || { echo "python3 is required (tomllib)" >&2; exit 2; }

SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT
mkdir -p "${SANDBOX}/bin"
export SANDBOX

# `uci -q get pulzr.<section>.<option>` from ${SANDBOX}/uci/<section>.<option>.
cat > "${SANDBOX}/bin/uci" <<'EOF'
#!/bin/sh
[ "$1" = "-q" ] && shift
[ "$1" = get ] || exit 1
f="${SANDBOX}/uci/${2#pulzr.}"
[ -f "${f}" ] && cat "${f}"
EOF
printf '#!/bin/sh\necho "$*" >> "${SANDBOX}/log"\n' > "${SANDBOX}/bin/logger"
chmod +x "${SANDBOX}/bin/"*
export PATH="${SANDBOX}/bin:${PATH}"

set_uci() { mkdir -p "${SANDBOX}/uci"; printf '%s\n' "$2" > "${SANDBOX}/uci/$1"; }
clear_uci() { rm -rf "${SANDBOX}/uci" "${SANDBOX}/log"; }

FAIL=0
check() {
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2], got [$3]"; FAIL=1; fi
}

# The whole config, as pulzr-ble writes it, in a sandboxed run directory.
config() {
    sh -c '
        . "$1"
        EDGE_RUNDIR="${SANDBOX}/run" EDGE_PASSWORD="${SANDBOX}/run/password"
        top="$(edge_common)" || exit 1
        printf "%s\n\n" "${top}"; edge_firmware; edge_ble
    ' sh "${LIB}"
}

# Checks the TOML against pulzr-edge's Config and BleCfg; prints one
# `key=value` line per [ble] key, sorted, or the reason it would be refused.
validate() {
    python3 -c '
import sys, tomllib
c = tomllib.loads(sys.stdin.read())
top = {"gateway_eui": str, "state_dir": str, "broker": dict, "firmware": dict, "ble": dict}
broker = {"host": str, "port": int, "ca": str, "username": str, "password_file": str}
ble = {"enabled": bool, "transport": str, "interval_secs": int, "admit": list,
       "admit_all": bool, "min_rssi": int, "active": bool, "parsed": bool,
       "commands": bool, "random_address": bool, "long_range": bool}
for table, keys in ((c, top), (c["broker"], broker), (c["ble"], ble)):
    for k, v in table.items():
        if k not in keys: sys.exit(f"unknown key {k}")
        if not isinstance(v, keys[k]): sys.exit(f"{k} is {type(v).__name__}")
b = c["ble"]
if not b.get("admit") and not b.get("admit_all"): sys.exit("admit empty without admit_all")
if not -128 <= b.get("min_rssi", -100) <= 127: sys.exit("min_rssi out of i8")
for k in sorted(b): print(f"{k}={b[k]}")
'
}

adopted() {
    set_uci adoption.state adopted
    set_uci identity.gateway_eui 0016C001F1500ABC
    set_uci mqtt.host mqtt.example.net
    set_uci mqtt.username gw-0016c001f1500abc
    set_uci mqtt.password 'not-a-real-secret'
}

# --- the defaults 45-pulzr-ble seeds ----------------------------------------
clear_uci; adopted
set_uci ble.oui BC5729; set_uci ble.min_rssi -100; set_uci ble.interval 10
out="$(config | validate 2>&1)"
check "defaults: KKM's prefix, passive, hci0" \
    "$(printf 'admit=[%s]\nenabled=True\ninterval_secs=10\nmin_rssi=-100\ntransport=hci0' "'BC5729'")" "${out}"
check "the EUI in lower case" 'gateway_eui = "0016c001f1500abc"' "$(config | head -n1)"
check "the password beside the config, not in it" "not-a-real-secret" "$(cat "${SANDBOX}/run/password")"
check "the password file is the owner's only" "600" "$(stat -c %a "${SANDBOX}/run/password" 2>/dev/null || stat -f %Lp "${SANDBOX}/run/password")"
check "no password in the config" "0" "$(config | grep -c 'not-a-real-secret')"

# --- several prefixes, lower case, one not hex -------------------------------
clear_uci; adopted
set_uci ble.oui 'bc5729 ac233f XYZ'
out="$(config | validate 2>&1)"
check "prefixes upper-cased, the bad one skipped" "admit=['BC5729', 'AC233F']" "$(echo "${out}" | grep '^admit=')"
check "the bad prefix is logged" "1" "$(grep -c 'XYZ is not hex' "${SANDBOX}/log")"

# --- no prefix: every device -------------------------------------------------
clear_uci; adopted
out="$(config | validate 2>&1)"
check "empty oui is admit_all" "admit_all=True" "$(echo "${out}" | grep '^admit')"
check "unset interval and min_rssi take the seeded defaults" "interval_secs=10 min_rssi=-100" \
    "$(echo "${out}" | grep -E '^(interval_secs|min_rssi)=' | tr '\n' ' ' | sed 's/ $//')"

# --- garbage in the numbers --------------------------------------------------
clear_uci; adopted
set_uci ble.oui BC5729; set_uci ble.interval '10; rm -rf /'; set_uci ble.min_rssi abc
out="$(config | validate 2>&1)"
check "a bad interval or min_rssi falls back" "interval_secs=10 min_rssi=-100" \
    "$(echo "${out}" | grep -E '^(interval_secs|min_rssi)=' | tr '\n' ' ' | sed 's/ $//')"
for bad in 0 5- -200 --5; do
    set_uci ble.interval "${bad}"; set_uci ble.min_rssi "${bad}"
    out="$(config | validate 2>&1)"
    check "${bad}: falls back" "interval_secs=10 min_rssi=-100" \
        "$(echo "${out}" | grep -E '^(interval_secs|min_rssi)=' | tr '\n' ' ' | sed 's/ $//')"
done
set_uci ble.interval 30; set_uci ble.min_rssi -85
out="$(config | validate 2>&1)"
check "good values kept" "interval_secs=30 min_rssi=-85" \
    "$(echo "${out}" | grep -E '^(interval_secs|min_rssi)=' | tr '\n' ' ' | sed 's/ $//')"

# --- long range ----------------------------------------------------------------
clear_uci; adopted; set_uci ble.oui BC5729
check "long range unset: pulzr-edge's default, Coded where the controller has it" "" \
    "$(config | validate 2>&1 | grep '^long_range=')"
set_uci ble.long_range 1
check "long_range 1 scans Coded too" "long_range=True" "$(config | validate 2>&1 | grep '^long_range=')"
set_uci ble.long_range 0
check "long_range 0 opts out: 1M only" "long_range=False" "$(config | validate 2>&1 | grep '^long_range=')"

# --- the controller -----------------------------------------------------------
clear_uci; adopted; set_uci ble.oui BC5729
transport() { sh -c '. "$1"; edge_ble "$2"' sh "${LIB}" "$1" | sed -n 's/^transport = "\(.*\)"$/\1/p'; }
check "the controller given is the transport" "hci1" "$(transport hci1)"
check "no controller given is hci0" "hci0" "$(transport '')"
check "a name that is not hciN is hci0" "hci0" "$(transport 'hci0"; x')"
controller() {
    rm -rf "${SANDBOX}/bt"; mkdir -p "${SANDBOX}/bt"
    for e in "$@"; do mkdir "${SANDBOX}/bt/${e}"; done
    EDGE_BT_CLASS="${SANDBOX}/bt" sh -c '. "$1"; edge_ble_controller' sh "${LIB}"
}
check "a dongle btusb re-registered as hci1" "hci1" "$(controller hci1)"
check "the lowest index of several, numerically" "hci2" "$(controller hci10 hci2)"
check "a connection entry is not a controller" "hci0" "$(controller hci0 hci0:12)"
check "no controller: nothing" "" "$(controller)"
# hciN's device link: a UART chip's is under the SoC, a dongle's under a USB bus.
controller_on() {
    rm -rf "${SANDBOX}/bt" "${SANDBOX}/dev"; mkdir -p "${SANDBOX}/bt"
    for e in "$@"; do
        mkdir -p "${SANDBOX}/dev/${e#*=}" "${SANDBOX}/bt/${e%%=*}"
        ln -s "${SANDBOX}/dev/${e#*=}" "${SANDBOX}/bt/${e%%=*}/device"
    done
    EDGE_BT_CLASS="${SANDBOX}/bt" sh -c '. "$1"; edge_ble_controller' sh "${LIB}"
}
check "a dongle plugged in after the board's chip wins" "hci1" \
    "$(controller_on hci0=soc/3f215040.serial/serial0 hci1=soc/usb1/1-1/1-1.2/1-1.2:1.0)"
check "the board's chip alone" "hci0" "$(controller_on hci0=soc/3f215040.serial/serial0)"
check "the lowest of two dongles" "hci1" \
    "$(controller_on hci0=soc/serial0 hci2=soc/usb1/1-1.3/1-1.3:1.0 hci1=soc/usb1/1-1.2/1-1.2:1.0)"

# --- registered devices and active scanning ----------------------------------
clear_uci; adopted
set_uci ble.oui BC5729; set_uci ble.mac 'D1:22:33:44:55:66 c0ffee000001 nothex000000'; set_uci ble.active 1
out="$(config | validate 2>&1)"
check "registered MACs join the prefixes, colons dropped, upper case" \
    "admit=['BC5729', 'D12233445566', 'C0FFEE000001']" "$(echo "${out}" | grep '^admit=')"
check "a bad MAC is logged" "1" "$(grep -c 'is not a MAC' "${SANDBOX}/log")"
check "active scanning" "active=True" "$(echo "${out}" | grep '^active=')"
set_uci ble.active 0
check "active off is passive" "" "$(config | validate 2>&1 | grep '^active=')"
clear_uci; adopted; set_uci ble.mac D12233445566
check "empty oui still sends every device" "admit_all=True" "$(config | validate 2>&1 | grep '^admit')"

# --- firmware hosts ------------------------------------------------------------
clear_uci; adopted
check "unset: Pulzr Net's firmware host" 'hosts = ["fw.app.pulzr.net"]' "$(sh -c '. "$1"; edge_firmware' sh "${LIB}" | grep hosts)"
set_uci edge.firmware_hosts 'fw.example.net'
check "set: only what is set" 'hosts = ["fw.example.net"]' "$(sh -c '. "$1"; edge_firmware' sh "${LIB}" | grep hosts)"
clear_uci; adopted; set_uci manager.url 'https://manager.dealer.example:8443/base'
check "unset, adopted into another manager: its fw. host" 'hosts = ["fw.manager.dealer.example"]' "$(sh -c '. "$1"; edge_firmware' sh "${LIB}" | grep hosts)"
set_uci edge.firmware_hosts 'fw.example.net'
check "set still wins over the manager" 'hosts = ["fw.example.net"]' "$(sh -c '. "$1"; edge_firmware' sh "${LIB}" | grep hosts)"

# --- not adopted, or a login that cannot go into TOML --------------------------
clear_uci; adopted; set_uci adoption.state unadopted
config >/dev/null 2>&1; check "unadopted: no config" "1" "$?"
clear_uci; adopted; set_uci mqtt.username 'gw"x'
config >/dev/null 2>&1; check "a quote in the username: no config" "1" "$?"

exit "${FAIL}"
