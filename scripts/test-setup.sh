#!/usr/bin/env bash
#
# pulzr-setup and the console's setup calls (lib/setup.uc): what the Pulzar
# app reaches over Bluetooth and the setup AP while a gateway is unadopted,
# against a JSON uci, a fake pulzr-claim and pulzr-adopt and iwinfo's scan.
#
#   UCODE=/path/to/ucode scripts/test-setup.sh
#
# What this guards: a gateway that answers the app once it is adopted, a
# refusal the phone never hears about (Bluetooth has no reply to a write),
# a scan that does not fit its characteristic, and a setup route open to a
# caller who is not on the setup AP.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UCODE="${UCODE:-ucode}"
command -v "${UCODE}" >/dev/null 2>&1 || { echo "ucode not found; set UCODE=/path/to/ucode" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "jq not found" >&2; exit 2; }
MODULES="$(dirname "$(command -v "${UCODE}")")/*.so"
CONSOLE="${ROOT}/feed/pulzr-console/files"

T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT
export T UCI_JSON="${T}/uci.json"
export PATH="${ROOT}/scripts/wifi-fixture/bin:${PATH}"
mkdir -p "${T}/run" "${T}/lib" "${T}/sbin" "${T}/etc" "${T}/sys/class/ieee80211/phy0" "${T}/sys/class/net"

relocate() {
    sed -e "s#/usr/share/pulzr/console/lib/#${T}/lib/#g" \
        -e "s#/usr/sbin/#${T}/sbin/#g" \
        -e "s#/etc/pulzr/#${T}/etc/#g" \
        -e "s#/var/run/#${T}/run/#g" \
        -e "s#/tmp/#${T}/#g" \
        -e "s#'/sys/class/#'${T}/sys/class/#g" "$1"
}
for f in "${CONSOLE}"/usr/share/pulzr/console/lib/*.uc; do relocate "${f}" > "${T}/lib/$(basename "${f}")"; done
relocate "${CONSOLE}/usr/sbin/pulzr-setup" > "${T}/pulzr-setup"

cat > "${T}/sbin/pulzr-claim" <<'EOF'
#!/bin/sh
[ "$1" = status ] && cat "${T}/claim-status.json"
EOF
# Applies a bundle when it is the one Pulzr signed: here, one that says so.
cat > "${T}/sbin/pulzr-adopt" <<'EOF'
#!/bin/sh
echo "$*" >> "${T}/adopt.log"
grep -q signed "$2" || { echo "That bundle's signature is not valid for this fleet."; exit 1; }
EOF
chmod +x "${T}/sbin/"*
printf 'BOARD_ID="rpi3"\nBOARD_NAME="Raspberry Pi 3"\n' > "${T}/etc/board.conf"

setup() { "${UCODE}" -R -L "${ROOT}/scripts/router-fixture/*.uc" -L "${MODULES}" "${T}/pulzr-setup" "$@"; }

fail=0
check() {
    if [ "$3" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "     expected: $2"; echo "     actual:   $3"; fail=1; fi
}

unadopted() {
    cat > "${UCI_JSON}" <<EOF
{"pulzr": {"adoption": {".type": "adoption", ".name": "adoption", "state": "$1"},
           "identity": {".type": "identity", ".name": "identity", "gateway_eui": "869aee12599cc5bb", "board_name": "Raspberry Pi 3"}},
 "network": {"setup": {".type": "interface", ".name": "setup", "ipaddr": "192.168.62.1"}},
 "firewall": {"wan": {".type": "zone", ".name": "wan", "network": "wan"}},
 "wireless": {"radio0": {".type": "wifi-device", ".name": "radio0"},
              "pulzr_sta": {".type": "wifi-iface", ".name": "pulzr_sta", "ssid": "${2:-}"}}}
EOF
    echo "{\"claimId\":\"ABCD-EFGH-JKMN\",\"state\":\"$1\",\"registered\":true,\"url\":\"https://app.pulzr.net/adopt#ABCD-EFGH-JKMN\",\"online\":true}" \
        > "${T}/claim-status.json"
}

# ── status ──────────────────────────────────────────────────────────────────

unadopted unadopted
out="$(setup status)"
check "status: unadopted, advertised" true "$(jq -r .advertise <<< "${out}")"
check "status: service data is the EUI and the board's first bytes" "869aee12599cc5bb72706933" \
    "$(jq -r .service_data <<< "${out}")"
check "status: identity" "869aee12599cc5bb rpi3 Raspberry Pi 3 ABCD-EFGH-JKMN https://app.pulzr.net/adopt#ABCD-EFGH-JKMN" \
    "$(jq -r '.identity | [.eui, .board, .model, .claim, .url] | join(" ")' <<< "${out}")"
check "status: state" '{"state":"unadopted","online":true,"wifi":null}' "$(jq -c .state <<< "${out}")"

# ── bundle ──────────────────────────────────────────────────────────────────

echo '{"bundle":"forged","signature":"x"}' > "${T}/b.json"
setup bundle "${T}/b.json" >/dev/null && rc=0 || rc=$?
check "bundle: refused, exit 1" 1 "${rc}"
check "bundle: verified the way pulzr-claim's is" "--from-bundle ${T}/.claim-bundle-in --verify-signature" "$(tail -n1 "${T}/adopt.log")"
check "bundle: the refusal reaches the phone in state" "That bundle was rejected. Check it was issued for this gateway and has not already been used." \
    "$(setup status | jq -r .state.error)"
echo '{"bundle":"signed","signature":"x"}' > "${T}/b.json"
setup bundle "${T}/b.json" >/dev/null && rc=0 || rc=$?
check "bundle: accepted" 0 "${rc}"
check "bundle: and the old refusal is gone" null "$(setup status | jq -r .state.error)"

# ── Wi-Fi ───────────────────────────────────────────────────────────────────

nets='['
for i in $(seq 1 30); do nets="${nets}{\"ssid\": \"Network number ${i}\", \"signal\": -$((40 + i)), \"quality\": 50, \"encryption\": {\"enabled\": true, \"wpa\": [2], \"authentication\": [\"psk\"]}},"; done
echo "{\"results\": ${nets%,}]}" > "${T}/scan.json"
out="$(setup wifi-scan 512)"
check "wifi-scan: fits the characteristic" yes "$([ "${#out}" -le 512 ] && echo yes || echo no)"
check "wifi-scan: strongest first, whole entries" "Network number 1 -41" "$(jq -r '.[0] | "\(.ssid) \(.signal)"' <<< "${out}")"
check "wifi-scan: as many as fit" yes "$([ "$(jq length <<< "${out}")" -ge 5 ] && echo yes || echo no)"

echo '{"ssid": "Bench", "key": "short"}' | setup wifi-set >/dev/null && rc=0 || rc=$?
check "wifi-set: a bad passphrase refused" 1 "${rc}"
check "wifi-set: and said in state" "A WPA passphrase is 8 to 63 characters." "$(setup status | jq -r .state.error)"
echo '{"ssid": "Bench", "key": "correct horse"}' | setup wifi-set >/dev/null && rc=0 || rc=$?
check "wifi-set: joined" 0 "${rc}"
check "wifi-set: the station is set" "Bench psk" "$(jq -r '.wireless.pulzr_sta | "\(.ssid) \(.encryption | sub("\\+.*"; "") | sub("psk2"; "psk"))"' "${UCI_JSON}")"
check "wifi-set: state names the network" '{"ssid":"Bench","state":"joining"}' "$(setup status | jq -c .state.wifi)"

# ── adopted: nothing answers ────────────────────────────────────────────────

unadopted adopted Bench
check "adopted: not advertised" '{"advertise":false,"state":{"state":"adopted"}}' "$(setup status | jq -c .)"
echo '{"ssid": "Evil", "key": "correct horse"}' | setup wifi-set >/dev/null && rc=0 || rc=$?
check "adopted: wifi-set refused" 1 "${rc}"
check "adopted: the station is left alone" Bench "$(jq -r .wireless.pulzr_sta.ssid "${UCI_JSON}")"
setup wifi-scan 512 >/dev/null && rc=0 || rc=$?
check "adopted: wifi-scan refused" 1 "${rc}"

# ── the setup AP's routes answer its clients alone ──────────────────────────

cat > "${T}/ap.uc" <<EOF
let setup = loadfile('${T}/lib/setup.uc', { raw_mode: true })();
print(join(' ', map(ARGV, (a) => setup.fromSetupAp(a) ? 'yes' : 'no')));
EOF
check "fromSetupAp: a client, the gateway itself, the site's LAN, nobody" "yes no no no" \
    "$("${UCODE}" -R -L "${ROOT}/scripts/router-fixture/*.uc" -L "${MODULES}" "${T}/ap.uc" 192.168.62.23 192.168.62.1 10.0.0.5 '')"

exit "${fail}"
