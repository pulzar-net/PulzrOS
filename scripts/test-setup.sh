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
mkdir -p "${T}/run/pulzr" "${T}/lib" "${T}/sbin" "${T}/etc" "${T}/sys/class/ieee80211/phy0" \
    "${T}/sys/class/net/eth0/device" "${T}/sys/class/net/wlan0/device" "${T}/sys/class/net/wlan0/phy80211" \
    "${T}/sys/class/net/br-lan" "${T}/ssl"
echo b8:27:eb:12:34:56 > "${T}/sys/class/net/eth0/address"
echo b8:27:eb:ab:cd:ef > "${T}/sys/class/net/wlan0/address"
echo 02:00:00:00:00:01 > "${T}/sys/class/net/br-lan/address"
echo b8:27:eb:ab:cd:ef > "${T}/sys/class/ieee80211/phy0/macaddress"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=gateway -days 1 \
    -keyout "${T}/ssl/key" -out "${T}/ssl/cert" 2>/dev/null
SHA256="$(command -v sha256sum || echo 'shasum -a 256')"
CERT_SHA="$(openssl x509 -in "${T}/ssl/cert" -outform DER | ${SHA256} | cut -c1-64)"

# /tmp/ first: on Linux ${T} is under /tmp/ itself.
relocate() {
    sed -e "s#/tmp/#${T}/#g" \
        -e "s#/usr/share/pulzr/console/lib/#${T}/lib/#g" \
        -e "s#sha256sum#${SHA256}#g" \
        -e "s#/usr/sbin/#${T}/sbin/#g" \
        -e "s#/etc/pulzr/#${T}/etc/#g" \
        -e "s#/var/run/#${T}/run/#g" \
        -e "s#'/sys/class/#'${T}/sys/class/#g" "$1"
}
for f in "${CONSOLE}"/usr/share/pulzr/console/lib/*.uc; do relocate "${f}" > "${T}/lib/$(basename "${f}")"; done
relocate "${CONSOLE}/usr/sbin/pulzr-setup" > "${T}/pulzr-setup"

# The real hello is test-claim.sh's; this one says what it was asked.
cat > "${T}/sbin/pulzr-claim" <<'EOF'
#!/bin/sh
case "$1" in
    status) cat "${T}/claim-status.json" ;;
    hello) printf '{"nonce":"%s","certSha256":"%s","sig":"x"}\n' "$2" "$3" ;;
esac
EOF
# pulzr-ports: an uplink port, layout in $T/ports.json, what was set in $T/ports-set.json.
cat > "${T}/sbin/pulzr-ports" <<'EOF'
#!/bin/sh
case "$1" in
    status) cat "${T}/ports.json" ;;
    set) cp "$2" "${T}/ports-set.json" ;;
    confirm) echo confirm >> "${T}/ports.log" ;;
esac
EOF
echo '{"ports":[{"name":"eth0","role":"uplink","addressing":{"mode":"dhcp"},"vlans":[]}]}' > "${T}/ports.json"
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
           "identity": {".type": "identity", ".name": "identity", "gateway_eui": "869aee12599cc5bb", "board_name": "Raspberry Pi 3", "hostname": "pulzr-599cc5bb"}},
 "uhttpd": {"main": {".type": "uhttpd", ".name": "main", "cert": "${T}/ssl/cert"}},
 "network": {"setup": {".type": "interface", ".name": "setup", "ipaddr": "192.168.62.1"}},
 "firewall": {"wan": {".type": "zone", ".name": "wan", "network": "wan"}},
 "wireless": {"radio0": {".type": "wifi-device", ".name": "radio0"},
              "pulzr_sta": {".type": "wifi-iface", ".name": "pulzr_sta", "ssid": "${2:-}"}}}
EOF
    echo "{\"claimId\":\"ABCD-EFGH-JKMN\",\"state\":\"$1\",\"registered\":true,\"url\":\"https://app.pulzr.net/adopt#ABCD-EFGH-JKMN\",\"online\":${3:-true}}" \
        > "${T}/claim-status.json"
}

# ── status ──────────────────────────────────────────────────────────────────

unadopted unadopted
out="$(setup status)"
check "status: unadopted, advertised" true "$(jq -r .advertise <<< "${out}")"
check "status: service data is the EUI and the board's first bytes" "869aee12599cc5bb72706933" \
    "$(jq -r .service_data <<< "${out}")"
check "status: identity" "869aee12599cc5bb rpi3 Raspberry Pi 3 pulzr-599cc5bb true" \
    "$(jq -r '.identity | [.eui, .board, .model, .hostname, .registered] | join(" ")' <<< "${out}")"
check "status: never the claim, which adopts the gateway" "" \
    "$(grep -o 'ABCD-EFGH-JKMN' <<< "${out}" || true)"
check "status: the addresses IT registers, wired and radio, no bridges" \
    '{"ethernet":["b8:27:eb:12:34:56"],"wifi":["b8:27:eb:ab:cd:ef"]}' "$(jq -c .identity.macs <<< "${out}")"
check "status: state" '{"state":"unadopted","online":true,"uplink":{"via":"ethernet","hop":null},"wifi":null}' \
    "$(jq -c .state <<< "${out}")"

# ── hello ───────────────────────────────────────────────────────────────────

check "hello: over Bluetooth, no certificate" '{"nonce":"1765100000.Ab3_x","certSha256":"","sig":"x"}' \
    "$(setup hello 1765100000.Ab3_x | jq -c .)"
setup hello "a'b" >/dev/null && rc=0 || rc=$?
check "hello: a nonce that is not one refused" 1 "${rc}"
binding="$(printf 'ab%.0s' $(seq 32))"
check "hello: over Bluetooth, the setup service's binding of both keys is signed" "${binding}" \
    "$(setup hello n2 "${binding}" | jq -r .certSha256)"
setup hello n3 "not-a-binding" >/dev/null && rc=0 || rc=$?
check "hello: a binding that is not one refused" 1 "${rc}"
setup refuse "Send the bundle again: it was not sealed for this gateway."
check "refuse: the phone hears it in state" "Send the bundle again: it was not sealed for this gateway." \
    "$(setup status | jq -r .state.error)"
cat > "${T}/hello.uc" <<EOF
let setup = loadfile('${T}/lib/setup.uc', { raw_mode: true })();
print(setup.hello('n1', setup.certSha256()).certSha256);
EOF
check "hello: on the setup Wi-Fi, the console certificate's DER hash" "${CERT_SHA}" \
    "$("${UCODE}" -R -L "${ROOT}/scripts/router-fixture/*.uc" -L "${MODULES}" "${T}/hello.uc")"

# ── which hop is failing ────────────────────────────────────────────────────

hop() { setup status | jq -c '.state.uplink'; }
unadopted unadopted '' false
check "uplink: no cable" '{"via":"ethernet","hop":"link"}' "$(hop)"
unadopted unadopted Dorm false
echo '{"up":false}' > "${T}/wwifi.json"
echo 'Dec  7 10:00:00 2026 daemon.notice wpa_supplicant[1]: phy0-sta0: CTRL-EVENT-SSID-TEMP-DISABLED id=0 ssid="Dorm" auth_failures=1 duration=10 reason=WRONG_KEY' > "${T}/logread"
check "uplink: Wi-Fi refused, wififail's reason" '{"via":"wifi","hop":"auth","detail":"wrong_passphrase"}' "$(hop)"
: > "${T}/logread"
check "uplink: Wi-Fi not associated, no reason" '{"via":"wifi","hop":"link"}' "$(hop)"
echo '{"up":true}' > "${T}/wwifi.json"
echo '{"state":"offline","ssid":"Dorm","step":"no_gateway"}' > "${T}/run/pulzr/wifi-uplink.json"
check "uplink: associated, no DHCP lease" '{"via":"wifi","hop":"dhcp","detail":"no_gateway"}' "$(hop)"
echo '{"state":"portal","ssid":"Dorm","step":"portal","url":"https://register.example.edu/"}' > "${T}/run/pulzr/wifi-uplink.json"
check "uplink: a registration page" '{"via":"wifi","hop":"portal","detail":"https://register.example.edu/"}' "$(hop)"
echo '{"state":"offline","ssid":"Dorm","step":"connect_timeout"}' > "${T}/run/pulzr/wifi-uplink.json"
check "uplink: the internet does not answer" '{"via":"wifi","hop":"internet","detail":"connect_timeout"}' "$(hop)"
echo '{"state":"open","ssid":"Dorm"}' > "${T}/run/pulzr/wifi-uplink.json"
check "uplink: the internet answers, Pulzr Cloud does not" '{"via":"wifi","hop":"reach"}' "$(hop)"
rm -f "${T}/run/pulzr/wifi-uplink.json" "${T}/wwifi.json"

# ── enterprise Wi-Fi: the certificate, then the join ────────────────────────

unadopted unadopted
echo '{"state":"done","ssid":"eduroam","chain":[{"subject":"CN=radius.example.edu","hash":"'"${CERT_SHA}"'"}]}' > "${T}/pulzr-wifi-probe.json"
check "probe: the server certificate reaches the phone" "radius.example.edu ${CERT_SHA}" \
    "$(setup status | jq -r '.state.probe | "\(.subject | ltrimstr("CN=")) \(.certHash)"')"
rm -f "${T}/pulzr-wifi-probe.json"
echo '{"ssid": "eduroam", "eap": {"method": "peap", "identity": "jdoe", "password": "pw", "certHash": "nothex"}}' | setup wifi-set >/dev/null && rc=0 || rc=$?
check "wifi-set: enterprise with no pinned certificate refused" 1 "${rc}"
echo '{"ssid": "eduroam", "eap": {"method": "peap", "identity": "jdoe", "password": "pw", "certHash": "'"${CERT_SHA}"'", "certSubject": "CN=radius.example.edu"}}' | setup wifi-set >/dev/null && rc=0 || rc=$?
check "wifi-set: enterprise joined" 0 "${rc}"
check "wifi-set: PEAP with the pinned certificate" "eduroam jdoe" \
    "$(jq -r '.wireless.pulzr_sta | "\(.ssid) \(.identity)"' "${UCI_JSON}")"

# ── Ethernet ────────────────────────────────────────────────────────────────

unadopted unadopted
echo '{"ethernet": {"vid": 30, "addressing": {"mode": "static", "address": "10.30.0.9", "netmask": "255.255.255.0", "gateway": "10.30.0.1", "dns": ["10.30.0.1"]}}}' | setup wifi-set >/dev/null && rc=0 || rc=$?
check "ethernet: a static address on VLAN 30" 0 "${rc}"
check "ethernet: the layout pulzr-ports was given" '{"vid":30,"role":"uplink","addressing":{"mode":"static","address":"10.30.0.9","netmask":"255.255.255.0","gateway":"10.30.0.1","dns":["10.30.0.1"]}}' \
    "$(jq -c '.ports[0].vlans[0]' "${T}/ports-set.json")"
check "ethernet: kept, not held for a confirmation" confirm "$(cat "${T}/ports.log")"
echo '{"ethernet": {"vid": 5000, "addressing": {"mode": "dhcp"}}}' | setup wifi-set >/dev/null && rc=0 || rc=$?
check "ethernet: a VLAN out of range refused" 1 "${rc}"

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
