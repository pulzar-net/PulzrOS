#!/usr/bin/env bash
#
# pulzr-mqtt-agent --push-changed, against stubs.
#
#   scripts/test-push-changed.sh
#
# What it must do: send a document the first time and when it changes, and
# not when only a signal or a tracker's last look moved; a burst of events is
# one push; a push that did not reach the broker is sent again next time; a
# gateway without WiFi pushes no WiFi; an asked-for push counts as sent.
#
# The agent is copied into the sandbox with its /usr/sbin tools and its state
# directory pointed at stubs there: nothing in the agent exists for a test.
set -uo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT
STUBS="${SANDBOX}/bin"
mkdir -p "${STUBS}" "${SANDBOX}/run"
export SANDBOX

AGENT="${SANDBOX}/pulzr-mqtt-agent"
sed -e "s#/usr/sbin/#${STUBS}/#g" -e "s#^STATE_DIR=.*#STATE_DIR=${SANDBOX}/run#" \
    "${ROOT_DIR}/feed/pulzr-mqtt/files/usr/sbin/pulzr-mqtt-agent" > "${AGENT}"
: > "${SANDBOX}/board.conf"

cat > "${STUBS}/uci" <<'STUB'
#!/bin/sh
case "$*" in
    "-q get pulzr.identity.gateway_eui") echo 9483c4fffe9b1876 ;;
    "-q get pulzr.mqtt.host") echo broker.test ;;
    "-q get pulzr.mqtt.username") echo gw ;;
    "-q get pulzr.mqtt.password") echo pw ;;
esac
STUB
# Records each message sent; fails while $SANDBOX/offline exists.
cat > "${STUBS}/mosquitto_pub" <<'STUB'
#!/bin/sh
[ -e "${SANDBOX}/offline" ] && exit 1
echo "$*" >> "${SANDBOX}/argv"
cat "${XDG_CONFIG_HOME:-/nonexistent}/mosquitto_pub" > "${SANDBOX}/login" 2>/dev/null
ls -l "${XDG_CONFIG_HOME:-/nonexistent}/mosquitto_pub" > "${SANDBOX}/login.mode" 2>/dev/null
while [ $# -gt 0 ]; do
    [ "$1" = "-f" ] && { cat "$2" >> "${SANDBOX}/pubs"; echo >> "${SANDBOX}/pubs"; }
    shift
done
STUB
cat > "${STUBS}/pulzr-uplinks" <<'STUB'
#!/bin/sh
cat "${SANDBOX}/uplinks.json"
STUB
cat > "${STUBS}/pulzr-ports" <<'STUB'
#!/bin/sh
cat "${SANDBOX}/ports.json"
STUB
cat > "${STUBS}/pulzr-wireless" <<'STUB'
#!/bin/sh
[ -s "${SANDBOX}/wireless.json" ] || exit 1
cat "${SANDBOX}/wireless.json"
STUB
printf '#!/bin/sh\nexit 0\n' > "${STUBS}/logger"
command -v md5sum >/dev/null 2>&1 || printf '#!/bin/sh\nmd5 -q | sed "s/$/  -/"\n' > "${STUBS}/md5sum"
chmod +x "${STUBS}"/*

export PATH="${STUBS}:${PATH}" PULZR_BOARD_CONF="${SANDBOX}/board.conf" PULZR_PUSH_WAIT=1

pass=0 fail=0
count() { grep -c '"id":"push"' "${SANDBOX}/pubs" 2>/dev/null || echo 0; }
check() {
    local name="$1" want="$2" got
    got="$(count)"
    if [ "${got}" = "${want}" ]; then pass=$((pass + 1)); echo "ok   ${name}"
    else fail=$((fail + 1)); echo "FAIL ${name}: ${got} pushes, wanted ${want}"; fi
}
changed() { sh "${AGENT}" --push-changed "$@"; }
settle() { sleep 3; }

uplinks() {
    printf '{ "order": [ "wan", "wwifi2" ], "active": "wan", "uplinks": [ { "iface": "wan", "up": true, "state": "online", "checkedAt": %s }, { "iface": "wwifi2", "up": %s, "state": "%s", "checkedAt": null } ] }\n' \
        "$1" "$2" "$3" > "${SANDBOX}/uplinks.json"
}

uplinks 100 true online
changed uplinks; settle
check "the first look is sent" 1

changed uplinks; settle
check "the same again is not" 1

uplinks 110 true online
changed uplinks; settle
check "only the tracker's last look moved: not news" 1

uplinks 120 false down
for i in 1 2 3 4 5; do changed uplinks; done; settle
check "a burst with a real change is one push" 2

grep -q '"push":"uplinks"' "${SANDBOX}/pubs" && grep -q '"wwifi2"' "${SANDBOX}/pubs"
[ $? -eq 0 ] && { pass=$((pass + 1)); echo "ok   the push carries the document"; } \
             || { fail=$((fail + 1)); echo "FAIL the push carries the document"; }

touch "${SANDBOX}/offline"
uplinks 130 true online
changed uplinks; settle
check "the broker unreachable: nothing sent" 2
rm -f "${SANDBOX}/offline"
changed uplinks; settle
check "so it is sent at the next look" 3

changed wireless; settle
check "no WiFi radios: no WiFi push" 3

echo '{ "radios": [ { "id": "radio0", "band": "2g" } ], "interfaces": [ { "id": "pulzr_ap_0", "role": "ap", "clients": 1, "signal": -50 } ] }' \
    > "${SANDBOX}/wireless.json"
changed uplinks wireless; settle
check "WiFi pushed, uplinks unchanged" 4

sed -i.bak 's/-50/-71/' "${SANDBOX}/wireless.json"
changed wireless; settle
check "only the signal moved: not news" 4

sed -i.bak 's/"clients": 1/"clients": 2/' "${SANDBOX}/wireless.json"
sh "${AGENT}" --push wireless
check "an asked-for push is sent" 5
changed wireless; settle
check "and counts as the last one sent" 5

changed dns lan; settle
check "kinds it does not compare are ignored" 5

echo '{ "ports": [ { "name": "wan", "uplink": { "state": { "address": "192.168.1.21/24" } } } ] }' > "${SANDBOX}/ports.json"
changed ports; settle
check "the ports are sent" 6
sed -i.bak 's/192.168.1.21/10.0.0.122/' "${SANDBOX}/ports.json"
changed ports; settle
check "and again when an address moves" 7

# The broker login is on no command line, and reaches mosquitto_pub through
# its root-only options file.
if ! grep -q -- '-P' "${SANDBOX}/argv" && ! grep -qw pw "${SANDBOX}/argv" \
    && grep -qx -- '-P pw' "${SANDBOX}/login" && grep -qx -- '-u gw' "${SANDBOX}/login" \
    && grep -q '^-rw-------' "${SANDBOX}/login.mode"; then
    pass=$((pass + 1)); echo "ok   the login is in a 0600 options file, not on the command line"
else
    fail=$((fail + 1)); echo "FAIL the login: argv $(tail -1 "${SANDBOX}/argv"), mode $(cat "${SANDBOX}/login.mode")"
fi

echo; echo "${pass} passed, ${fail} failed"
[ "${fail}" -eq 0 ]
