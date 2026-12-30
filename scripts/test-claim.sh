#!/usr/bin/env bash
#
# Drive pulzr-claim through a revoked claim and back, against a sandbox.
#
#   scripts/test-claim.sh
#
# The part of the claim that decides things — when an answer counts as a
# revocation, when a second claim is minted, which claim is shown, polled and
# promoted — is shell that otherwise only runs on a gateway, against
# Pulzr Cloud. Getting it wrong costs either a gateway nobody can adopt again
# or one that shows a claim code to whoever reports during a bad deploy, and
# neither is found on a bench. So it runs here, with curl, uci, jsonfilter and
# the scripts it calls replaced by stubs that answer what each case needs.
#
# Run under bash, standing in for busybox ash: the script uses the substring
# expansion ash has and dash does not.

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLAIM="${ROOT_DIR}/feed/pulzr-adopt/files/usr/sbin/pulzr-claim"

command -v python3 >/dev/null 2>&1 || { echo "python3 is required (for the jsonfilter stub)" >&2; exit 2; }

SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT
STUBS="${SANDBOX}/bin"
STATE="${SANDBOX}/claim"
mkdir -p "${STUBS}" "${SANDBOX}/curl"

# ── stubs ───────────────────────────────────────────────────────────────────

cat > "${STUBS}/uci" <<'EOF'
#!/bin/sh
# uci -q get <key>, from a key=value file.
[ "$1" = "-q" ] && shift
case "$1" in
    # set lines from stdin, as `uci batch` takes them; the last one wins.
    batch) sed -n "s/^set \([^=]*\)='\(.*\)'$/\1=\2/p" | while IFS= read -r kv; do
               grep -v "^${kv%%=*}=" "${UCI_DB}" > "${UCI_DB}.new" 2>/dev/null; echo "${kv}" >> "${UCI_DB}.new"
               mv "${UCI_DB}.new" "${UCI_DB}"
           done; exit 0 ;;
    commit) exit 0 ;;
    get) ;;
    # set / add_list / del_list <key>=<value>; a list is its values, space-separated.
    set|add_list|del_list)
        k="${2%%=*}" v="${2#*=}"
        old="$(awk -v k="${k}" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }' "${UCI_DB}" 2>/dev/null)"
        case "$1" in
            add_list) v="$(echo ${old} ${v})" ;;
            del_list) v="$(for w in ${old}; do [ "${w}" = "${v}" ] || printf '%s ' "${w}"; done | sed 's/ $//')" ;;
        esac
        awk -v k="${k}" 'index($0, k "=") != 1' "${UCI_DB}" > "${UCI_DB}.new" 2>/dev/null; echo "${k}=${v}" >> "${UCI_DB}.new"
        mv "${UCI_DB}.new" "${UCI_DB}"; exit 0 ;;
    *) exit 1 ;;
esac
awk -v k="$2" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }' "${UCI_DB}" 2>/dev/null | grep . || exit 1
EOF

cat > "${STUBS}/jsonfilter" <<'EOF'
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
if isinstance(value, bool):
    print('true' if value else 'false')
elif isinstance(value, (dict, list)):
    print(json.dumps(value))
else:
    print(value)
EOF

# Answers from ${CURL_DIR}/<last path segment>: the status on the first line,
# the body after it. No file is no answer. Every request is logged.
cat > "${STUBS}/curl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "${CURL_LOG}.argv"
url="" body="" write="" fail="" out=""
while [ $# -gt 0 ]; do
    case "$1" in
        -d) body="$2"; shift ;;
        --data-binary) case "$2" in @-) body="$(cat)" ;; @*) body="$(cat "${2#@}")" ;; *) body="$2" ;; esac; shift ;;
        -w) write="$2"; shift ;;
        -o) out="$2"; shift ;;
        -X|-H|--max-time|-m|--interface) shift ;;
        -f*) fail=1 ;;
        http*) url="$1" ;;
    esac
    shift
done
endpoint="${url##*/}"
printf '%s %s\n' "${endpoint}" "${body}" >> "${CURL_LOG}"
answer="${CURL_DIR}/${endpoint}"
[ -f "${answer}" ] || { echo "curl: (7) Failed to connect" >&2; exit 7; }
status="$(head -n1 "${answer}")"
[ -n "${fail}" ] && [ "${status}" -ge 400 ] && exit 22
if [ -n "${out}" ]; then
    tail -n +2 "${answer}" > "${out}"
    [ -n "${write}" ] && printf '%s' "${status}"
    exit 0
fi
tail -n +2 "${answer}"
[ -n "${write}" ] && printf '\n%s' "${status}"
exit 0
EOF

cat > "${STUBS}/logger" <<'EOF'
#!/bin/sh
echo "$*" >> "${SANDBOX}/log"
EOF

cat > "${STUBS}/pulzr-adopt" <<'EOF'
#!/bin/sh
echo "$*" >> "${SANDBOX}/adopt.log"
[ "$1" = "--from-bundle" ] && cp "$2" "${SANDBOX}/installed-bundle.json"
exit 0
EOF

# Whether the broker takes the login: fails while ${SANDBOX}/broker-refuses exists.
cat > "${STUBS}/pulzr-mqtt-agent" <<'EOF'
#!/bin/sh
[ "$1" = "--check-login" ] && [ ! -e "${SANDBOX}/broker-refuses" ]
EOF

cat > "${STUBS}/pulzr-wireguard-enroll" <<'EOF'
#!/bin/sh
echo "$*" >> "${SANDBOX}/enroll.log"
EOF

printf '#!/bin/sh\necho "{\\"present\\":false}"\n' > "${STUBS}/pulzr-modem-detect"
printf '#!/bin/sh\necho "{\\"wiredUsable\\":true,\\"via\\":\\"wired\\"}"\n' > "${STUBS}/pulzr-wireguard-route"
printf '#!/bin/sh\necho up\n' > "${STUBS}/pulzr-backhaul-check"
# ifstatus <iface>: ${SANDBOX}/ifstatus.<iface> when it exists, else down.
cat > "${STUBS}/ifstatus" <<'EOF'
#!/bin/sh
[ -f "${SANDBOX}/ifstatus.$1" ] && cat "${SANDBOX}/ifstatus.$1" || { echo '{"up":false}'; exit 0; }
EOF
cat > "${STUBS}/pulzr-ssh-setup" <<'EOF'
#!/bin/sh
case "$1" in
    --host-key)  echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITEST" ;;
    --trusts-ca) exit 0 ;;
esac
EOF

# A Mac has hexdump and sha256sum; a minimal Linux may lack hexdump.
if ! command -v hexdump >/dev/null 2>&1; then
    cat > "${STUBS}/hexdump" <<'EOF'
#!/bin/sh
od -An -v -tx1 | tr -d ' \n'
EOF
fi

printf '#!/bin/sh\nexec bash "%s" "$@"\n' "${CLAIM}" > "${STUBS}/pulzr-claim"

chmod +x "${STUBS}"/*

cat > "${SANDBOX}/board.conf" <<'EOF'
BOARD_ID='rak7289cv2'
PULZR_VERSION='0.4.0'
EOF

export PATH="${STUBS}:${PATH}"
export SANDBOX UCI_DB="${SANDBOX}/uci" CURL_DIR="${SANDBOX}/curl" CURL_LOG="${SANDBOX}/curl.log"
export PULZR_CLAIM_DIR="${STATE}" PULZR_BOARD_CONF="${SANDBOX}/board.conf"
export PULZR_SHARE_DIR="${ROOT_DIR}/feed/pulzr-base/files/usr/share/pulzr"
export PULZR_UMDNS_DIR="${SANDBOX}"
export PULZR_NET_URL="https://net.test"

# ── helpers ─────────────────────────────────────────────────────────────────

fail=0
pass=0
check() {
    local what="$1"; shift
    if "$@"; then pass=$((pass + 1)); else echo "FAIL: ${what}"; fail=1; fi
}

claim() { bash "${CLAIM}" "$@" 2>/dev/null; }
not() { ! "$@"; }
answer() { printf '%s\n%s' "$2" "$3" > "${CURL_DIR}/$1"; }
silent() { rm -f "${CURL_DIR}/$1"; }
requests() { grep -c "^$1 " "${CURL_LOG}" 2>/dev/null || true; }
last_body() { grep "^$1 " "${CURL_LOG}" | tail -n1 | cut -d' ' -f2-; }
field() { printf '%s' "$1" | jsonfilter -e "@.$2"; }

adopted_gateway() {
    rm -rf "${STATE}" "${SANDBOX}"/*.log "${SANDBOX}/installed-bundle.json" "${CURL_DIR}"/*
    : > "${CURL_LOG}"
    cat > "${UCI_DB}" <<'EOF'
pulzr.adoption.state=adopted
pulzr.identity.gateway_eui=ac1f09fffe0a1b2c
pulzr.identity.serial=1234abcd
EOF
    mkdir -p "${STATE}"
    echo "OLD0-CLAI-M000" > "${STATE}/id"
    printf 'oldsecret' > "${STATE}/secret"
    touch "${STATE}/registered"
}

aged_marker() { echo $(( $(date +%s) - 120 )) > "${STATE}/revoked"; }

REVOKED_REPORT='{"error":"No such gateway."}'
CLAIM_ID_FORMAT='^[0-9A-HJKMNP-TV-Z]{4}-[0-9A-HJKMNP-TV-Z]{4}-[0-9A-HJKMNP-TV-Z]{4}$'

# ── an adopted gateway whose reports are accepted ───────────────────────────

adopted_gateway
answer report 200 '{"state":"adopted","backhaul":"ethernet"}'
claim report; rc=$?
check "accepted report exits 0" [ "${rc}" = 0 ]
check "accepted report leaves no revoked marker" [ ! -e "${STATE}/revoked" ]
check "the report is valid JSON" python3 -c 'import json,sys; json.loads(sys.argv[1])' "$(last_body report)"
check "report carries the serial" [ "$(field "$(last_body report)" facts.serial)" = 1234abcd ]
check "report carries sshCa" [ "$(field "$(last_body report)" facts.sshCa)" = true ]
check "report carries the host key" \
    [ "$(field "$(last_body report)" facts.sshHostKey)" = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITEST" ]
check "a board without a RAK power board reports it as null" \
    python3 -c 'import json,sys; assert json.loads(sys.argv[1])["facts"]["rakPower"] is None' "$(last_body report)"

# A broker password rotation: fetched when the report says so, installed,
# confirmed once the broker takes it, and on no command line or log line.
NEWPW='NEWpw_abcdefghijklmnopqrstuvwxyz0123'
answer report 200 '{"state":"adopted","backhaul":"ethernet","brokerPassword":"rotate"}'
answer broker-password 200 "{\"username\":\"0b1c2d3e-uuid\",\"password\":\"${NEWPW}\"}"
PULZR_CLAIM_SLEEP=0 claim report
check "a rotation is fetched" [ "$(requests broker-password)" = 2 ]
check "the new password is installed" grep -qx "pulzr.mqtt.password=${NEWPW}" "${UCI_DB}"
check "with its username" grep -qx "pulzr.mqtt.username=0b1c2d3e-uuid" "${UCI_DB}"
check "and confirmed" [ "$(field "$(last_body broker-password)" confirm)" = true ]
check "the password is on no command line" not grep -q "${NEWPW}" "${CURL_LOG}.argv"
check "nor in the log" not grep -q "${NEWPW}" "${SANDBOX}/log"
: > "${CURL_LOG}"; touch "${SANDBOX}/broker-refuses"; export PULZR_CLAIM_SLEEP=0
claim report
check "a login the broker refuses is not confirmed" [ "$(requests broker-password)" = 1 ]
rm -f "${SANDBOX}/broker-refuses"
answer broker-password 200 '{"username":"u","password":"x y'"'"'z"}'
: > "${CURL_LOG}"; cp "${UCI_DB}" "${UCI_DB}.before"
claim report
check "an answer that is not a password installs nothing" cmp -s "${UCI_DB}" "${UCI_DB}.before"
answer report 200 '{"state":"adopted","backhaul":"ethernet"}'
: > "${CURL_LOG}"
claim report
check "no rotation asked, none fetched" [ "$(requests broker-password)" = 0 ]

# The organization's Wi-Fi networks: fetched when a report's answer names a
# revision other than the one held, handed to pulzr-wifi-org as a file, and
# the networks' keys on no command line or log line. Networks joined here to
# be saved there are sent once each, and kept only when not answered.
WIFIKEY='SiteKey_0123456789abcdef'
mkdir -p "${SANDBOX}/wifi-save"
cat > "${STUBS}/pulzr-wifi-org" <<'STUB'
#!/bin/sh
case "$1" in
    apply)   cp "$2" "${SANDBOX}/wifi-applied.json"; echo "1 network" ;;
    pending) for f in "${SANDBOX}"/wifi-save/*.json; do
                 [ -e "${f}" ] || continue
                 case "${f}" in *drop*) echo "${f} drop" ;; *) echo "${f} ready" ;; esac
             done ;;
    body)    cut -c2- "$2" > "$3" ;;
esac
STUB
chmod +x "${STUBS}/pulzr-wifi-org"
export PULZR_WIFI_ORG="${STUBS}/pulzr-wifi-org" PULZR_RUN_DIR="${SANDBOX}/run"
answer report 200 '{"state":"adopted","backhaul":"ethernet","wifiNetworks":"0123456789abcdef"}'
answer wifi-networks 200 "{\"revision\":\"0123456789abcdef\",\"networks\":[{\"id\":\"n1\",\"ssid\":\"Site\",\"security\":\"psk\",\"key\":\"${WIFIKEY}\"}]}"
: > "${CURL_LOG}"; : > "${CURL_LOG}.argv"; rm -f "${SANDBOX}/log"
claim report
check "wifi: a new revision is fetched" [ "$(requests wifi-networks)" = 1 ]
check "wifi: with the claim proof" [ "$(field "$(last_body wifi-networks)" claimId)" = "$(cat "${STATE}/id")" ]
check "wifi: the answer is applied as it came" grep -q "${WIFIKEY}" "${SANDBOX}/wifi-applied.json"
check "wifi: the key is on no command line" not grep -q "${WIFIKEY}" "${CURL_LOG}.argv"
check "wifi: nor in the log" not grep -q "${WIFIKEY}" "${SANDBOX}/log"
check "wifi: no lock left behind" [ ! -e "${SANDBOX}/run/wifi-networks.lock" ]
echo 'pulzr.wifi_org.revision=0123456789abcdef' >> "${UCI_DB}"
: > "${CURL_LOG}"
claim report
check "wifi: the revision held is not fetched again" [ "$(requests wifi-networks)" = 0 ]
mkdir "${SANDBOX}/run/wifi-networks.lock"
claim wifi-networks
check "wifi: one fetch at a time" [ "$(requests wifi-networks)" = 0 ]
rmdir "${SANDBOX}/run/wifi-networks.lock"
answer wifi-networks 503 '{"error":"unavailable"}'
rm -f "${SANDBOX}/wifi-applied.json"
claim wifi-networks
check "wifi: asked for, it is fetched" [ "$(requests wifi-networks)" = 1 ]
check "wifi: an answer that is not 200 applies nothing" [ ! -e "${SANDBOX}/wifi-applied.json" ]

printf '{"ssid":"Site","security":"psk","key":"%s"}' "${WIFIKEY}" > "${SANDBOX}/wifi-save/1-a.json"
printf '{"ssid":"Old"}' > "${SANDBOX}/wifi-save/2-drop.json"
answer save 201 '{"saved":"added"}'
: > "${CURL_LOG}"; : > "${CURL_LOG}.argv"; rm -f "${SANDBOX}/log"
claim report
check "wifi save: a queued network is sent" [ "$(requests save)" = 1 ]
check "wifi save: as one JSON body with the claim" \
    [ "$(field "$(last_body save)" claimId)" = "$(cat "${STATE}/id")" ]
check "wifi save: and the network" [ "$(field "$(last_body save)" ssid)" = Site ]
check "wifi save: the key on no command line" not grep -q "${WIFIKEY}" "${CURL_LOG}.argv"
check "wifi save: nor in the log" not grep -q "${WIFIKEY}" "${SANDBOX}/log"
check "wifi save: saved, it leaves the queue" [ ! -e "${SANDBOX}/wifi-save/1-a.json" ]
check "wifi save: one past its time is dropped unsent" [ ! -e "${SANDBOX}/wifi-save/2-drop.json" ]
printf '{"ssid":"Site"}' > "${SANDBOX}/wifi-save/3-b.json"
answer save 502 ''
claim wifi-save
check "wifi save: not answered, it waits" [ -e "${SANDBOX}/wifi-save/3-b.json" ]
answer save 409 '{"error":"Site is saved with another key."}'
claim wifi-save
check "wifi save: refused, it is not sent again" [ ! -e "${SANDBOX}/wifi-save/3-b.json" ]
unset PULZR_WIFI_ORG PULZR_RUN_DIR
answer report 200 '{"state":"adopted","backhaul":"ethernet"}'

# A SIM proof asked for (a SIM behind a router-mode stick): fetched once
# through usbwan's own device, then reported again; never to a public address
# or another shape, never without usbwan, and never twice for one report.
TOKEN="$(printf 'ab%.0s' $(seq 32))"
PROOF="http://10.70.219.33:5201/p/${TOKEN}"
answer "${TOKEN}" 204 ''
printf '{"up":true,"l3_device":"eth1"}' > "${SANDBOX}/ifstatus.usbwan"
answer report 200 "{\"state\":\"adopted\",\"backhaul\":\"ethernet\",\"simProof\":\"${PROOF}\"}"
: > "${CURL_LOG}"; : > "${CURL_LOG}.argv"
claim report
check "the SIM proof is fetched once" [ "$(requests "${TOKEN}")" = 1 ]
check "through usbwan's device" grep -q -- "--interface eth1 .*${PROOF}" "${CURL_LOG}.argv"
check "then reported again, once" [ "$(requests report)" = 2 ]
answer "${TOKEN}" 502 ''
: > "${CURL_LOG}"
claim report
check "a proof that did not land is not reported again" [ "$(requests report)" = 1 ]
answer "${TOKEN}" 204 ''
for bad in "http://8.8.8.8:5201/p/${TOKEN}" "http://10.70.219.33:5201/p/short" \
           "https://10.70.219.33:5201/p/${TOKEN}" "http://10.70.219.33:5201/q/${TOKEN}" \
           "http://10.70.219.33.evil.test:5201/p/${TOKEN}" "http://100.128.0.1:5201/p/${TOKEN}"; do
    answer report 200 "{\"state\":\"adopted\",\"backhaul\":\"ethernet\",\"simProof\":\"${bad}\"}"
    : > "${CURL_LOG}"
    claim report
    check "no proof fetched from ${bad}" [ "$(requests "${bad##*/}")" = 0 ]
done
rm -f "${SANDBOX}/ifstatus.usbwan"
answer report 200 "{\"state\":\"adopted\",\"backhaul\":\"ethernet\",\"simProof\":\"${PROOF}\"}"
: > "${CURL_LOG}"
claim report
check "no proof without usbwan" [ "$(requests "${TOKEN}")" = 0 ]
answer report 200 '{"state":"adopted","backhaul":"ethernet"}'

# The management ports listening beyond loopback, from the socket table: SSH
# and the tunnel console on any address, never telnet on 127.0.0.1, nor a
# connection that is not listening, nor the IPv6 loopback.
mkdir -p "${SANDBOX}/proc"
printf '  sl  local_address rem_address   st\n   0: 00000000:0016 00000000:0000 0A\n   1: 0100007F:0017 00000000:0000 0A\n   2: 00000000:1F90 00000000:0000 0A\n   3: 0A00007A:01BB 0A000001:C000 01\n   4: 00000000:0BB8 00000000:0000 0A\n' > "${SANDBOX}/proc/tcp"
printf '  sl  local_address rem_address   st\n   0: 00000000000000000000000000000000:0016 00000000000000000000000000000000:0000 0A\n   1: 00000000000000000000000001000000:01BB 00000000000000000000000000000000:0000 0A\n' > "${SANDBOX}/proc/tcp6"
PULZR_PROC_NET="${SANDBOX}/proc" claim report
check "the report lists what listens: SSH and 8080, not loopback, not 3000" \
    python3 -c 'import json,sys; assert json.loads(sys.argv[1])["facts"]["listening"] == [22, 8080]' "$(last_body report)"

printf '#!/bin/sh\necho "{\\"running\\":true,\\"watchdog\\":{\\"state\\":\\"failing\\"}}"\n' > "${STUBS}/pulzr-rak-power"
chmod +x "${STUBS}/pulzr-rak-power"
claim report
check "the power board record rides the report" \
    [ "$(field "$(last_body report)" facts.rakPower.watchdog.state)" = failing ]

printf '#!/bin/sh\necho "{\\"running\\":tr"\n' > "${STUBS}/pulzr-rak-power"
claim report
check "an unreadable power board record is null, and the report still parses" \
    python3 -c 'import json,sys; assert json.loads(sys.argv[1])["facts"]["rakPower"] is None' "$(last_body report)"
rm -f "${STUBS}/pulzr-rak-power"

# Radios plugged in (pulzr-radios): the list as it says it, null when it is
# absent or unreadable, and an empty list kept as one, since that is the
# report that says the last radio was pulled out.
check "a gateway without pulzr-radios reports radios as null" \
    python3 -c 'import json,sys; assert json.loads(sys.argv[1])["facts"]["radios"] is None' "$(last_body report)"
printf '#!/bin/sh\nshift; exec "$@"\n' > "${STUBS}/pulzr-timeout"
printf '#!/bin/sh\necho "{\\"detected\\":[{\\"id\\":\\"usb-10c4_ea60-1\\",\\"bus\\":\\"usb\\",\\"state\\":\\"free\\"}]}"\n' > "${STUBS}/pulzr-radios"
chmod +x "${STUBS}/pulzr-timeout" "${STUBS}/pulzr-radios"
claim report
check "the detected radios ride the report" \
    python3 -c 'import json,sys; assert json.loads(sys.argv[1])["facts"]["radios"]["detected"][0]["id"] == "usb-10c4_ea60-1"' "$(last_body report)"
printf '#!/bin/sh\necho "{\\"detected\\":[]}"\n' > "${STUBS}/pulzr-radios"
claim report
check "no radios is an empty list, not null" \
    python3 -c 'import json,sys; assert json.loads(sys.argv[1])["facts"]["radios"] == {"detected": []}' "$(last_body report)"
printf '#!/bin/sh\necho "{\\"detected\\":[{"\n' > "${STUBS}/pulzr-radios"
claim report
check "an unreadable radio list is null, and the report still parses" \
    python3 -c 'import json,sys; assert json.loads(sys.argv[1])["facts"]["radios"] is None' "$(last_body report)"

# The Thread border router (pulzr-thread): its brief status, null without it.
check "a gateway without pulzr-thread reports thread as null" \
    python3 -c 'import json,sys; assert json.loads(sys.argv[1])["facts"]["thread"] is None' "$(last_body report)"
printf '#!/bin/sh\necho "{\\"enabled\\":true,\\"agent\\":\\"running\\",\\"role\\":\\"leader\\"}"\n' > "${STUBS}/pulzr-thread"
chmod +x "${STUBS}/pulzr-thread"
claim report
check "the border router's status rides the report" \
    python3 -c 'import json,sys; assert json.loads(sys.argv[1])["facts"]["thread"]["role"] == "leader"' "$(last_body report)"
rm -f "${STUBS}/pulzr-thread"
rm -f "${STUBS}/pulzr-radios" "${STUBS}/pulzr-timeout"

# The list alone, from hotplug: what pulzr-radios lists (pulzr-probe's radios
# and the modems), under the claim's proof. Its stand-in prints the file.
export PULZR_PROBE_RUN="${SANDBOX}/probe"
mkdir -p "${PULZR_PROBE_RUN}"
printf '#!/bin/sh\n[ "$1" = list ] && cat "%s/radios.json"\n' "${PULZR_PROBE_RUN}" > "${STUBS}/pulzr-radios"
chmod +x "${STUBS}/pulzr-radios"
echo '{"detected":[{"id":"usb-10c4_ea60-1","bus":"usb","state":"free"}]}' > "${PULZR_PROBE_RUN}/radios.json"
answer radios 200 '{"changes":[]}'
claim radios; rc=$?
check "radios alone is accepted" [ "${rc}" = 0 ]
check "and carries the claim's proof and the list" python3 -c '
import json, sys
b = json.loads(sys.argv[1])
assert b["claimId"] == "OLD0-CLAI-M000" and b["secret"] == "oldsecret"
assert b["radios"]["detected"][0]["id"] == "usb-10c4_ea60-1"' "$(last_body radios)"
echo '{"detected":[{' > "${PULZR_PROBE_RUN}/radios.json"
before="$(requests radios)"
claim radios; rc=$?
check "an unreadable list is an error" [ "${rc}" != 0 ]
check "and is not sent" [ "$(requests radios)" = "${before}" ]

check "a gateway without pulzr-apply reports apply as 0" [ "$(field "$(last_body report)" facts.apply)" = 0 ]
printf '#!/bin/sh\nexit 0\n' > "${STUBS}/pulzr-apply"; chmod +x "${STUBS}/pulzr-apply"
claim report
check "a gateway with pulzr-apply reports apply as 1" [ "$(field "$(last_body report)" facts.apply)" = 1 ]
rm -f "${STUBS}/pulzr-apply"

# ── a 404 that is not the revoked answer ────────────────────────────────────

answer report 404 '{"error":"Not found"}'
claim report; rc=$?
check "a generic 404 is not a revocation" [ "${rc}" = 1 ]
check "a generic 404 leaves no marker" [ ! -e "${STATE}/revoked" ]

silent report
claim report; rc=$?
check "no answer is not a revocation" [ "${rc}" = 1 ]
check "no answer leaves no marker" [ ! -e "${STATE}/revoked" ]

# ── the revoked answer, once, then again too soon ───────────────────────────

answer report 404 "${REVOKED_REPORT}"
claim report; rc=$?
check "the revoked answer exits 3" [ "${rc}" = 3 ]
check "the first revoked answer is remembered" [ -s "${STATE}/revoked" ]
check "the first revoked answer mints nothing" [ ! -e "${STATE}/next" ]

claim report
check "a second answer inside a minute mints nothing" [ ! -e "${STATE}/next" ]

# ── confirmed: a second claim beside the first ──────────────────────────────

answer register 200 '{"state":"pending"}'
aged_marker
claim report; rc=$?
next_id="$(cat "${STATE}/next/id" 2>/dev/null)"
check "the confirmed answer still exits 3" [ "${rc}" = 3 ]
check "a new claim is minted" [ -s "${STATE}/next/secret" ]
check "the new claim id is a claim id" grep -qE "${CLAIM_ID_FORMAT}" <<< "${next_id}"
check "the old claim is kept" [ "$(cat "${STATE}/id")" = "OLD0-CLAI-M000" ]
check "the old secret is kept" [ "$(cat "${STATE}/secret")" = "oldsecret" ]
check "the marker is cleared" [ ! -e "${STATE}/revoked" ]
check "the new claim is registered" [ -e "${STATE}/next/registered" ]
check "registration names the new claim" [ "$(field "$(last_body register)" claimId)" = "${next_id}" ]
check "registration commits to the new secret" \
    [ "$(field "$(last_body register)" commitment)" = "$(sha256sum "${STATE}/next/secret" | cut -d' ' -f1)" ]
check "registration names this gateway" [ "$(field "$(last_body register)" eui)" = "ac1f09fffe0a1b2c" ]
check "pulzr-claim reclaiming says so" claim reclaiming

registered_once="$(requests register)"
claim report
check "one waiting claim at a time" [ "$(cat "${STATE}/next/id")" = "${next_id}" ]
check "it is not registered again" [ "$(requests register)" = "${registered_once}" ]
check "no marker while one waits" [ ! -e "${STATE}/revoked" ]

# ── shown where the first claim was ─────────────────────────────────────────

status="$(claim status)"
check "status says reclaiming" [ "$(field "${status}" state)" = reclaiming ]
check "status shows the new claim" [ "$(field "${status}" claimId)" = "${next_id}" ]
check "status says it is registered" [ "$(field "${status}" registered)" = true ]
check "the QR is the new claim's" [ "$(claim qr)" = "https://net.test/adopt#${next_id}" ]

# ── polled while it waits ───────────────────────────────────────────────────

answer poll 200 '{"state":"pending"}'
claim poll; rc=$?
check "a pending poll exits 0" [ "${rc}" = 0 ]
check "the poll asks with the new claim" [ "$(field "$(last_body poll)" claimId)" = "${next_id}" ]
check "the poll proves the new secret" [ "$(field "$(last_body poll)" secret)" = "$(cat "${STATE}/next/secret")" ]

answer poll 404 '{"error":"No such claim."}'
claim poll
check "a forgotten claim is registered again" [ ! -e "${STATE}/next/registered" ]
check "under the same code" [ "$(cat "${STATE}/next/id")" = "${next_id}" ]

answer register 409 '{"error":"That claim was revoked when this gateway changed hands. Generate a new claim on the gateway."}'
claim poll
check "a refused claim is replaced" [ "$(cat "${STATE}/next/id")" != "${next_id}" ]
check "the replacement is not yet registered" [ ! -e "${STATE}/next/registered" ]
check "the old claim is still kept" [ "$(cat "${STATE}/id")" = "OLD0-CLAI-M000" ]

backoff="$(claim backoff)"
check "polled every 30s at first" [ "${backoff}" = 30 ]
echo $(( $(date +%s) - 1000 )) > "${STATE}/next/since"
check "every 5 minutes after fifteen" [ "$(claim backoff)" = 300 ]
echo $(( $(date +%s) - 4000 )) > "${STATE}/next/since"
check "hourly after an hour" [ "$(claim backoff)" = 3600 ]

# ── the old claim accepted again ────────────────────────────────────────────

answer report 200 '{"state":"adopted","backhaul":"ethernet"}'
claim report
check "an accepted report drops the waiting claim" [ ! -e "${STATE}/next" ]
check "and the gateway is not reclaiming" not claim reclaiming

# ── adopted by the new owner ────────────────────────────────────────────────

adopted_gateway
answer report 404 "${REVOKED_REPORT}"
answer register 200 '{"state":"pending"}'
aged_marker
claim report
next_id="$(cat "${STATE}/next/id")"
next_secret="$(cat "${STATE}/next/secret")"
answer poll 200 '{"state":"adopted","eui":"ac1f09fffe0a1b2c","org":"new-owner","recoveryPublicKey":"x","mqtt":{"username":"u","password":"p"}}'
claim poll; rc=$?
check "adoption exits 0" [ "${rc}" = 0 ]
check "the new claim replaces the old" [ "$(cat "${STATE}/id")" = "${next_id}" ]
check "with its secret" [ "$(cat "${STATE}/secret")" = "${next_secret}" ]
check "nothing waits any more" [ ! -e "${STATE}/next" ]
check "the bundle is installed" grep -q -- "--from-bundle" "${SANDBOX}/adopt.log"
check "it is the new owner's" [ "$(jsonfilter -i "${SANDBOX}/installed-bundle.json" -e '@.org')" = "new-owner" ]
check "the bundle is not left on disk" [ ! -e "${STATE}/bundle.json" ]
check "the tunnel enrols again" grep -q -- "--background" "${SANDBOX}/enroll.log"
answer report 200 '{"state":"adopted","backhaul":"ethernet"}'
claim report
check "reports use the new claim" [ "$(field "$(last_body report)" claimId)" = "${next_id}" ]

# Collected by a poll whose answer was lost: still the live claim.
adopted_gateway
answer report 404 "${REVOKED_REPORT}"
answer register 200 '{"state":"pending"}'
aged_marker
claim report
next_id="$(cat "${STATE}/next/id")"
answer poll 409 '{"error":"This gateway collected its bundle already.","state":"collected"}'
claim poll
check "a collected claim still replaces the revoked one" [ "$(cat "${STATE}/id")" = "${next_id}" ]
check "and nothing waits" [ ! -e "${STATE}/next" ]

# ── the tunnel enrolment's revoked answer counts too ────────────────────────

adopted_gateway
claim note-revoked
check "note-revoked remembers the first answer" [ -s "${STATE}/revoked" ]
answer register 200 '{"state":"pending"}'
aged_marker
claim note-revoked
check "note-revoked confirms the second" claim reclaiming

# ── an unadopted gateway with a revoked claim ───────────────────────────────

adopted_gateway
sed -i.bak 's/^pulzr.adoption.state=.*/pulzr.adoption.state=unadopted/' "${UCI_DB}"
answer report 404 "${REVOKED_REPORT}"
aged_marker
claim note-revoked
check "an unadopted gateway mints no second claim" [ ! -e "${STATE}/next" ]

answer poll 404 '{"error":"No such claim."}'
claim poll
check "an unknown claim is registered again" [ ! -e "${STATE}/registered" ]
answer register 409 '{"error":"That claim was revoked when this gateway changed hands. Generate a new claim on the gateway."}'
claim poll
check "a revoked claim is replaced on an unadopted gateway" [ "$(cat "${STATE}/id")" != "OLD0-CLAI-M000" ]
check "with a new secret" [ "$(cat "${STATE}/secret")" != "oldsecret" ]
answer register 200 '{"state":"pending"}'
answer poll 200 '{"state":"pending"}'
claim poll
check "which then registers" [ -e "${STATE}/registered" ]
check "status is still unadopted" [ "$(field "$(claim status)" state)" = unadopted ]

# No secret is ever an argument: the process list shows those to anyone who
# may read the gateway.
check "curl was called" [ -s "${CURL_LOG}.argv" ]
check "never with a secret on its command line" not grep -q '"secret"' "${CURL_LOG}.argv"

# ── the hello: proof the app is talking to this gateway ─────────────────────

# What net-api and the app compute: HMAC-SHA256 over the message, keyed by the
# commitment's hex (sig) and its first 24 hex, the QR's (sigQr).
hello_ok() {
    python3 - "$1" "$2" "$3" "$(sha256sum "${STATE}/secret" | cut -d' ' -f1)" <<'PY'
import hashlib, hmac, json, sys
out, nonce, cert, c = json.loads(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
msg = ("pulzar-hello\n%s\n%s\n%s" % ("ac1f09fffe0a1b2c", nonce, cert)).encode()
mac = lambda k: hmac.new(k.encode(), msg, hashlib.sha256).hexdigest()
assert out == {"eui": "ac1f09fffe0a1b2c", "nonce": nonce, "certSha256": cert, "registered": True,
               "sig": mac(c), "sigQr": mac(c[:24])}, out
PY
}
cert_hash="$(printf x | sha256sum | cut -d' ' -f1)"
check "hello: signed by the commitment, as the app and net-api check it" hello_ok "$(claim hello 1765100000.aB-9)" 1765100000.aB-9 ''
check "hello: and over the certificate the app will pin" hello_ok "$(claim hello n2 "${cert_hash}")" n2 "${cert_hash}"
check "hello: a nonce with a quote refused" not claim hello "a'b"
check "hello: an overlong nonce refused" not claim hello "$(printf '%065d' 0)"
check "hello: a certificate hash that is not one refused" not claim hello n3 ABC
check "hello: never the claim or the secret" not grep -q -e "$(cat "${STATE}/id")" -e "$(cat "${STATE}/secret")" <<< "$(claim hello n4)"

# ── the Pulzar app's search on this Wi-Fi (advert) ──────────────────────────

advert_file="${SANDBOX}/pulzar-setup.json"
rm -f "${advert_file}" "${SANDBOX}/log"
echo 'umdns.@umdns[0].network=linklocal devlan' >> "${UCI_DB}"
claim advert on
check "advert: unadopted, the service is written" [ -s "${advert_file}" ]
check "advert: its TXT carries the EUI, the board and registered, never the claim" \
    python3 -c 'import json,sys; t=json.load(open(sys.argv[1]))["pulzar-setup"]; assert t["service"]=="_pulzar-setup._tcp.local" and t["txt"]==["eui=ac1f09fffe0a1b2c","board=rak7289cv2","registered=yes"], t' \
    "${advert_file}"
check "advert: umdns serves the uplink networks too" \
    [ "$(uci -q get 'umdns.@umdns[0].network')" = "linklocal devlan wan wwifi wwifi2" ]
check "advert: mDNS let in from the wan zone" [ "$(uci -q get firewall.setup_mdns.enabled)" = 1 ]
check "advert: one reload" [ "$(grep -c 'setup advert on' "${SANDBOX}/log")" = 1 ]
claim advert on
check "advert: on again changes nothing" [ "$(grep -c 'setup advert' "${SANDBOX}/log")" = 1 ]
uci batch <<'EOF'
set pulzr.adoption.state='adopted'
EOF
claim advert on
check "advert: an adopted gateway is not advertised even if asked" [ ! -e "${advert_file}" ]
check "advert: umdns back to its own networks" [ "$(uci -q get 'umdns.@umdns[0].network')" = "linklocal devlan" ]
check "advert: mDNS from the wan zone shut" [ "$(uci -q get firewall.setup_mdns.enabled)" = 0 ]
claim advert off
check "advert: off again changes nothing" [ "$(grep -c 'setup advert' "${SANDBOX}/log")" = 2 ]

# ── a seed's adoption code, spent on this gateway's own claim ───────────────

adopted_gateway
sed -i.bak 's/^pulzr.adoption.state=.*/pulzr.adoption.state=unadopted/' "${UCI_DB}"
rm -f "${STATE}/registered" "${SANDBOX}/installed-bundle.json"
: > "${CURL_LOG}"; : > "${CURL_LOG}.argv"
answer register 200 '{"state":"pending"}'
silent adopt
export PULZR_RUN_DIR="${SANDBOX}/run"
redeem() { printf '%s' "$1" | bash "${CLAIM}" redeem >/dev/null 2>&1; }
redeem '{"code":"ABCD-EFGH-JKLM","name":"Lot \"4\""}'; rc=$?
check "redeem: no answer exits 1" [ "${rc}" = 1 ]
check "redeem: the claim is registered first" [ -e "${STATE}/registered" ]
check "redeem: the code" [ "$(field "$(last_body adopt)" code)" = ABCD-EFGH-JKLM ]
check "redeem: on this claim" [ "$(field "$(last_body adopt)" claimId)" = OLD0-CLAI-M000 ]
check "redeem: proved by its secret" [ "$(field "$(last_body adopt)" secret)" = oldsecret ]
check "redeem: for this EUI" [ "$(field "$(last_body adopt)" eui)" = ac1f09fffe0a1b2c ]
check "redeem: with the seed's name" [ "$(field "$(last_body adopt)" name)" = 'Lot "4"' ]
check "redeem: the body is JSON" python3 -c 'import json,sys; json.loads(sys.argv[1])' "$(last_body adopt)"
check "redeem: the secret is on no command line" not grep -q oldsecret "${CURL_LOG}.argv"

answer adopt 403 '{"error":"No such adoption code."}'
redeem '{"code":"ABCD-EFGH-JKLM"}'; rc=$?
check "redeem: a refused code exits 3" [ "${rc}" = 3 ]
check "redeem: the claim stays, to be scanned" [ "$(cat "${STATE}/id")" = OLD0-CLAI-M000 ]
check "redeem: and registered" [ -e "${STATE}/registered" ]
check "redeem: nothing installed" [ ! -e "${SANDBOX}/installed-bundle.json" ]

answer adopt 429 '{"error":"Too many requests."}'
redeem '{"code":"ABCD-EFGH-JKLM"}'; rc=$?
check "redeem: rate limited is no answer, exits 1" [ "${rc}" = 1 ]
check "redeem: and waits before the next" [ "$(cat "${PULZR_RUN_DIR}/redeem-after")" -gt "$(date +%s)" ]
check "redeem: in RAM, not beside the claim" [ ! -e "${STATE}/redeem-after" ]
before="$(requests adopt)"
redeem '{"code":"ABCD-EFGH-JKLM"}'
check "redeem: no request while it waits" [ "$(requests adopt)" = "${before}" ]
: > "${PULZR_RUN_DIR}/redeem-after"
redeem '{"code":"ABCD-EFGH-JKLM"}'
check "redeem: an empty wait file still asks" [ "$(requests adopt)" -gt "${before}" ]
echo garbage > "${PULZR_RUN_DIR}/redeem-after"
before="$(requests adopt)"
redeem '{"code":"ABCD-EFGH-JKLM"}'
check "redeem: and so does a garbled one" [ "$(requests adopt)" -gt "${before}" ]
rm -f "${PULZR_RUN_DIR}/redeem-after"

answer adopt 200 '{"state":"adopted","eui":"ac1f09fffe0a1b2c","org":"org-1","recoveryPublicKey":"x","mqtt":{"username":"u","password":"p"}}'
redeem '{"code":"ABCD-EFGH-JKLM"}'; rc=$?
check "redeem: adopted exits 0" [ "${rc}" = 0 ]
check "redeem: the bundle is installed" grep -q '"org-1"' "${SANDBOX}/installed-bundle.json"
check "redeem: the claim is adopted" [ "$(cat "${STATE}/state")" = adopted ]
check "redeem: the bundle does not stay on disk" [ ! -e "${STATE}/bundle.json" ]
check "redeem: anything but pulzr-seed's object is refused" not redeem 'ABCD-EFGH-JKLM'

# ── the button ──────────────────────────────────────────────────────────────

rm -rf "${STATE}" "${CURL_DIR}"/*
printf 'pulzr.identity.gateway_eui=ac1f09fffe0a1b2c\npulzr.identity.serial=1234abcd\n' > "${UCI_DB}"
claim press; rc=$?
check "press: no answer exits 1" [ "${rc}" = 1 ]
answer register 200 '{"state":"pending"}'
answer poll 200 '{"state":"pending","pressed":true}'
claim press; rc=$?
check "press: shown exits 0" [ "${rc}" = 0 ]
check "press: it registers first" [ -e "${STATE}/registered" ]
check "registering says what this release can do" [ "$(field "$(last_body register)" features)" = '["redirect", "restore"]' ]
check "press: and says so with the claim's proof" python3 -c '
import json,sys; b=json.loads(sys.argv[1]); assert b["pressed"] is True and b["claimId"] and len(b["secret"]) == 64' "$(last_body poll)"
answer poll 200 '{"state":"pending"}'
claim press; rc=$?
check "press: a manager that does not know presses exits 2" [ "${rc}" = 2 ]
answer poll 404 '{"error":"No such claim."}'
claim press; rc=$?
check "press: a claim it does not know is no answer" [ "${rc}" = 1 ]
rm -f "${SANDBOX}/installed-bundle.json"
answer poll 200 '{"state":"adopted","eui":"ac1f09fffe0a1b2c","org":"org-1","recoveryPublicKey":"x"}'
claim press; rc=$?
check "press: an adopted answer is left to the poll" [ "${rc}" = 0 ]
check "press: which installs it" [ ! -e "${SANDBOX}/installed-bundle.json" ]
adopted_gateway
claim press; rc=$?
check "press: an adopted gateway asks nothing" [ "${rc}" = 3 ]
check "press: nor polls" [ "$(requests poll)" = 0 ]

# ── sent to its owner's own manager ─────────────────────────────────────────

export PULZR_SEED_DIR="${SANDBOX}/seed" PULZR_RUN_DIR="${SANDBOX}/run-redirect" \
    PULZR_RECOVERY_PUB="${SANDBOX}/recovery.pub"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 \
    -keyout "${SANDBOX}/tls.key" -out "${SANDBOX}/tls.pem" -subj /CN=private-ca 2>/dev/null
TLS_CA="$(openssl x509 -in "${SANDBOX}/tls.pem" -outform DER | openssl base64 -A)"
waiting() {
    rm -rf "${STATE}" "${PULZR_SEED_DIR}" "${PULZR_RUN_DIR}" "${CURL_DIR}"/* "${SANDBOX}/log"
    printf 'pulzr.identity.gateway_eui=ac1f09fffe0a1b2c\npulzr.identity.serial=1234abcd\n' > "${UCI_DB}"
    answer register 200 '{"state":"pending"}'
    claim register
    before="$(cat "${STATE}/id")"
}
manager_is() { [ "$(uci -q get pulzr.manager.url)" = "$1" ]; }
SENT="{\"state\":\"redirect\",\"manager\":{\"url\":\"https://manager.example.net\",\"tlsCa\":\"${TLS_CA}\"},\"code\":\"WXYZ-2345-ABCD\"}"

waiting
answer poll 200 "${SENT}"
claim poll; rc=$?
check "redirect: followed" [ "${rc}" = 0 ]
check "redirect: that manager is the one it answers to" manager_is https://manager.example.net
check "redirect: with a new claim, for it" [ "$(cat "${STATE}/id")" != "${before}" ]
check "redirect: not registered there yet" [ ! -e "${STATE}/registered" ]
check "redirect: its code waits for the claim loop" [ "$(cat "${PULZR_SEED_DIR}/code")" = WXYZ-2345-ABCD ]
answer poll 200 '{"state":"pending"}'
claim poll
curlrc="${PULZR_RUN_DIR}/manager-tls/.curlrc"
check "redirect: its own CA is what curl trusts" grep -qxF "cacert = \"${PULZR_RUN_DIR}/manager-tls/ca.pem\"" "${curlrc}"
check "redirect: and no other" grep -qxF "capath = \"${PULZR_RUN_DIR}/manager-tls/none\"" "${curlrc}"
check "redirect: that CA" [ "$(openssl x509 -in "${PULZR_RUN_DIR}/manager-tls/ca.pem" -outform DER | openssl base64 -A)" = "${TLS_CA}" ]

# curl skips a curlrc's file that is not there and trusts the public CAs.
uci set pulzr.manager.tls_ca=bm8=
claim poll
check "a CA that cannot be read: its file is there" [ -s "${PULZR_RUN_DIR}/manager-tls/ca.pem" ]
check "a CA that cannot be read: with no CA in it" not grep -q CERTIFICATE "${PULZR_RUN_DIR}/manager-tls/ca.pem"
uci set pulzr.manager.tls_ca="${TLS_CA}"

here="$(cat "${STATE}/id")"
answer poll 200 '{"state":"redirect","manager":{"url":"https://third.example"},"code":"AAAA-2345-ABCD"}'
claim poll; rc=$?
check "redirect: not a second time" [ "${rc}" != 0 ]
check "redirect: it stays where it is" manager_is https://manager.example.net
check "redirect: on the same claim" [ "$(cat "${STATE}/id")" = "${here}" ]

waiting
answer poll 200 '{"state":"redirect","manager":{"url":"https://manager.example.net"}}'
mkdir -p "${PULZR_SEED_DIR}"; echo OLD0-2345-ABCD > "${PULZR_SEED_DIR}/code"
claim poll
check "redirect: with no code, none is left" [ ! -e "${PULZR_SEED_DIR}/code" ]
check "redirect: with no CA of its own, the public ones" [ ! -e "${curlrc}" ]

for bad in '{"url":"http://manager.example.net"}' '{"url":"https://manager.example.net","tlsCa":"bm8="}' '{}' '7'; do
    waiting
    answer poll 200 "{\"state\":\"redirect\",\"manager\":${bad},\"code\":\"WXYZ-2345-ABCD\"}"
    claim poll; rc=$?
    check "redirect: ${bad}: refused" [ "${rc}" != 0 ]
    check "redirect: ${bad}: still the image's" not uci -q get pulzr.manager.url
    check "redirect: ${bad}: on its own claim" [ "$(cat "${STATE}/id")" = "${before}" ]
    check "redirect: ${bad}: no code kept" [ ! -e "${PULZR_SEED_DIR}/code" ]
done
waiting
answer poll 200 '{"state":"redirect","manager":{"url":"https://manager.example.net"},"code":"a b"}'
claim poll; rc=$?
check "redirect: a code that is not one: refused" [ "${rc}" != 0 ]
check "redirect: and nothing followed" not uci -q get pulzr.manager.url

waiting
answer adopt 200 "${SENT}"
redeem '{"code":"ABCD-EFGH-JKLM"}'; rc=$?
check "redirect: the answer to a code: exits 4" [ "${rc}" = 4 ]
check "redirect: and is followed" manager_is https://manager.example.net
check "redirect: with that manager's code" [ "$(cat "${PULZR_SEED_DIR}/code")" = WXYZ-2345-ABCD ]

echo "${pass} passed"
exit "${fail}"
