#!/usr/bin/env bash
#
# Run pulzr-seed against a sandbox.
#
#   scripts/test-seed.sh
#
# A seed names the manager an unadopted gateway trusts and the adoption code
# it spends, so: that a good one is applied once and only once, that one bad
# field applies nothing, that an adopted gateway reads none, that the code is
# kept through no answer and dropped on a refusal, and that the seed is
# deleted from the card and /etc once the gateway is adopted. With uci,
# jsonfilter, logger, pulzr-claim and pulzr-adopt stubbed.

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SEED="${ROOT_DIR}/feed/pulzr-adopt/files/usr/sbin/pulzr-seed"

command -v python3 >/dev/null 2>&1 || { echo "python3 is required" >&2; exit 2; }

SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT
STUBS="${SANDBOX}/bin"
mkdir -p "${STUBS}"
export SANDBOX UCI_DB="${SANDBOX}/uci.db"

# ── stubs ───────────────────────────────────────────────────────────────────

cat > "${STUBS}/uci" <<'EOF'
#!/usr/bin/env python3
import os, sys
db_path = os.environ['UCI_DB']
args = [a for a in sys.argv[1:] if a != '-q']
db = {}
if os.path.exists(db_path):
    for line in open(db_path):
        k, _, v = line.rstrip('\n').partition('=')
        db[k] = v
cmd, rest = args[0], args[1:]
if cmd == 'get':
    if rest[0] not in db: sys.exit(1)
    print(db[rest[0]])
elif cmd == 'set':
    k, _, v = rest[0].partition('='); db[k] = v
elif cmd == 'delete':
    for k in [k for k in db if k == rest[0] or k.startswith(rest[0] + '.')]: del db[k]
elif cmd != 'commit':
    sys.exit(1)
with open(db_path, 'w') as f:
    for k, v in db.items(): f.write(f'{k}={v}\n')
EOF

cat > "${STUBS}/jsonfilter" <<'EOF'
#!/usr/bin/env python3
import json, re, sys
args = sys.argv[1:]
expr = args[args.index('-e') + 1]
src = open(args[args.index('-i') + 1]) if '-i' in args else sys.stdin
try:
    value = json.load(src)
    for dotted, quoted in re.findall(r"\.([^.\[]+)|\['([^']*)'\]", expr[1:]):
        value = value[dotted or quoted]
except Exception:
    sys.exit(1)
if value is None: sys.exit(1)
if '-t' in args:
    print({str: 'string', bool: 'boolean', int: 'int', float: 'double',
           dict: 'object', list: 'array'}[type(value)])
    sys.exit(0)
if isinstance(value, bool): print('true' if value else 'false')
elif isinstance(value, (dict, list)): print(json.dumps(value))
else: print(value)
EOF

# The image's BusyBox tr has no classes: '[:space:]' is a set of letters. A
# host tr would pass a script that fails on the box, so this one refuses.
REAL_TR="$(command -v tr)"
cat > "${STUBS}/tr" <<EOF
#!/bin/sh
for a in "\$@"; do case "\${a}" in *'[:'*) echo "tr: no classes in BusyBox" >&2; exit 1 ;; esac; done
exec "${REAL_TR}" "\$@"
EOF

cat > "${STUBS}/logger" <<'EOF'
#!/bin/sh
echo "$*" >> "${SANDBOX}/log"
EOF

# pulzr-claim manager set -: the manager it was given, and ${CLAIM_REFUSE}
# as the reason when it refuses.
cat > "${STUBS}/pulzr-claim" <<'EOF'
#!/bin/sh
# redeem: what it was given, then ${REDEEM_RC}, adopted on 0.
if [ "$1" = redeem ]; then
    cat > "${SANDBOX}/redeem.json"
    rc="${REDEEM_RC:-0}"
    [ "${rc}" != 0 ] || uci set pulzr.adoption.state=adopted
    exit "${rc}"
fi
[ "$1 $2 $3" = "manager set -" ] || exit 2
cat > "${SANDBOX}/manager.json"
echo x >> "${SANDBOX}/manager-sets"
if [ -n "${CLAIM_REFUSE:-}" ]; then echo "${CLAIM_REFUSE}" >&2; exit 1; fi
EOF


chmod +x "${STUBS}"/*
export PATH="${STUBS}:${PATH}"
export PULZR_SEED_BOOT="${SANDBOX}/boot" PULZR_SEED_ETC="${SANDBOX}/etc-seed.json" \
    PULZR_SEED_DIR="${SANDBOX}/state"

# ── helpers ─────────────────────────────────────────────────────────────────

pass=0 fail=0
check() {
    local what="$1"; shift
    if "$@" >/dev/null 2>&1; then pass=$((pass + 1)); else echo "FAIL: ${what}"; fail=1; fi
}
not() { ! "$@"; }
get() { "${STUBS}/uci" -q get "$1"; }
is() { [ "$(get "$1")" = "$2" ]; }
unset_() { not get "$1"; }
sets() { [ "$(wc -l < "${SANDBOX}/manager-sets" 2>/dev/null | tr -d ' ')" = "$1" ]; }
seed() { sh "${SEED}" "$@" > "${SANDBOX}/out" 2>&1; }

fresh() {
    rm -rf "${SANDBOX}/boot" "${SANDBOX}/state" "${SANDBOX}/log" "${SANDBOX}/manager.json" \
        "${SANDBOX}/manager-sets" "${SANDBOX}/redeem.json" "${SANDBOX}/etc-seed.json"
    mkdir -p "${SANDBOX}/boot"
    printf '%s\n' 'pulzr.adoption.state=unadopted' 'network.wwan=interface' > "${UCI_DB}"
    unset CLAIM_REFUSE REDEEM_RC
}

# A seed with these top-level fields over a whole one; `field=` drops it.
write_seed() {
    python3 - "$@" <<'PY'
import json, sys
out, *edits = sys.argv[1:]
s = {
    'seedVersion': 1,
    'manager': {'url': 'https://manager.example.org', 'sshUserCAs': [], 'fleetKeys': [],
                'recoveryPublicKey': 'ssh-ed25519 AAAA recovery'},
    'claim': {'code': 'ABCD-EFGH-JKLM'},
    'name': 'Lot "4" north',
    'location': {'description': 'Pole 12', 'latitude': 34.02, 'longitude': -118.28},
    'uplink': {'wifi': {'ssid': 'site-ops', 'psk': 'a passphrase'}, 'cellular': {'apn': 'iot.example'}},
    'labels': {'site': 'lot-4', 'crew/lead': 'sam'},
}
for e in edits:
    k, _, v = e.partition('=')
    if v == '': s.pop(k, None)
    else: s[k] = json.loads(v)
open(out, 'w').write(json.dumps(s))
PY
}
CARD="${SANDBOX}/boot/pulzr-seed.json"

# ── nothing to read ─────────────────────────────────────────────────────────

fresh
check "no seed: boots" seed boot
check "no seed: nothing loaded" grep -q '"loaded":false' <(sh "${SEED}" status)
check "no seed: no manager set" not sets 1

# ── a card's seed ───────────────────────────────────────────────────────────

fresh
write_seed "${CARD}"
check "a card's seed: loads" seed boot
check "the manager goes to pulzr-claim" grep -q '"url": "https://manager.example.org"' "${SANDBOX}/manager.json"
check "once" sets 1
check "the code waits" [ "$(cat "${SANDBOX}/state/code")" = ABCD-EFGH-JKLM ]
check "and is not world-readable" [ "$(stat -c %a "${SANDBOX}/state/code" 2>/dev/null || stat -f %Lp "${SANDBOX}/state/code")" = 600 ]
check "its name" is pulzr.seed.name 'Lot "4" north'
check "its location" is pulzr.seed.location "Pole 12"
check "its coordinates" is pulzr.seed.latitude 34.02
check "where it came from" is pulzr.seed.from fat
check "its APN" is network.wwan.apn iot.example
check "its labels, as they came" grep -q '"crew/lead": "sam"' "${SANDBOX}/state/labels.json"
check "the card's seed stays until adoption" [ -f "${CARD}" ]

check "the next boot: loads nothing again" seed boot
check "the manager is not set twice" sets 1

# ── spending the code ───────────────────────────────────────────────────────

export REDEEM_RC=1
check "offline: not spent" not seed spend
body() { python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))[sys.argv[2]]))' "${SANDBOX}/redeem.json" "$1"; }
check "it was tried, with the code" [ "$(body code)" = '"ABCD-EFGH-JKLM"' ]
check "the name goes with it, escaped" [ "$(body name)" = '"Lot \"4\" north"' ]
check "and the labels" [ "$(body labels)" = '{"site": "lot-4", "crew/lead": "sam"}' ]
check "offline: the code is kept" [ -s "${SANDBOX}/state/code" ]
check "offline: the seed is kept" [ -f "${CARD}" ]
unset REDEEM_RC
check "online: spent" seed spend
check "adopted" is pulzr.adoption.state adopted
check "the seed is deleted from the card" [ ! -e "${CARD}" ]
check "and the code" [ ! -e "${SANDBOX}/state/code" ]
check "what it said is kept" is pulzr.seed.name 'Lot "4" north'

fresh
write_seed "${CARD}" name= labels=
seed boot
export REDEEM_RC=3
check "a refused code: not spent" not seed spend
check "and dropped" [ ! -e "${SANDBOX}/state/code" ]
check "says so" grep -q "refused" "${SANDBOX}/log"
check "with no name or labels, only the code" [ "$(cat "${SANDBOX}/redeem.json")" = '{"code":"ABCD-EFGH-JKLM"}' ]
unset REDEEM_RC
rm -f "${SANDBOX}/redeem.json"
check "with no code, spend has nothing to do" seed spend
check "and redeems nothing" [ ! -e "${SANDBOX}/redeem.json" ]
check "and does not adopt" is pulzr.adoption.state unadopted

# ── its Wi-Fi, joined by the claim loop (pulzr-setup wifi-set) ──────────────

cat > "${STUBS}/pulzr-setup" <<'EOF'
#!/bin/sh
echo "$*" >> "${SANDBOX}/setup-calls"
cat > "${SANDBOX}/wifi.json"
[ -z "${WIFI_FAILS:-}" ] || { echo '{"error":"This board has no WiFi radio."}'; exit 1; }
echo '{"ok":true}'
EOF
chmod +x "${STUBS}/pulzr-setup"
joins() { cat "${SANDBOX}/setup-calls" 2>/dev/null | grep -c wifi-set || true; }
wifi() { python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])), sort_keys=True, ensure_ascii=False))' "${SANDBOX}/wifi.json"; }

fresh
rm -f "${SANDBOX}/setup-calls"
write_seed "${CARD}" 'uplink={"wifi":{"ssid":"Site \\ \"9\"","psk":"pass \\ \"word\""}}'
seed boot
check "wifi: not joined while loading" [ "$(joins)" = 0 ]
check "wifi: its passphrase is root's alone" [ "$(ls -l "${SANDBOX}/state/wifi" | cut -c1-10)" = "-rw-------" ]
export REDEEM_RC=1
seed spend
check "wifi: joined on the first tick, before the code" [ "$(joins)" = 1 ]
check "wifi: as it was written" [ "$(wifi)" = '{"key": "pass \\ \"word\"", "saveToOrg": false, "ssid": "Site \\ \"9\""}' ]
check "wifi: not on a command line" [ "$(cat "${SANDBOX}/setup-calls")" = wifi-set ]
seed spend
check "wifi: once" [ "$(joins)" = 1 ]
check "wifi: and its passphrase is not kept here" [ ! -e "${SANDBOX}/state/wifi" ]
unset REDEEM_RC

fresh
rm -f "${SANDBOX}/setup-calls"
write_seed "${CARD}" 'uplink={"wifi":{"ssid":"open"}}' claim=
seed boot
seed spend
check "wifi: an open network, with no code to spend" [ "$(wifi)" = '{"allowOpen": true, "saveToOrg": false, "ssid": "open"}' ]

fresh
rm -f "${SANDBOX}/setup-calls"
write_seed "${CARD}" 'uplink={"wifi":{"ssid":"site","psk":"a passphrase"}}' claim=
seed boot
export WIFI_FAILS=1
for _ in $(seq 25); do seed spend; done
check "wifi: a board with no radio is not asked forever" [ "$(joins)" = 20 ]
check "wifi: and says why" grep -q "no WiFi radio" "${SANDBOX}/log"
unset WIFI_FAILS

# ── a code that led to another manager (pulzr-claim redeem exits 4) ─────────

fresh
write_seed "${CARD}" name= labels=
seed boot
export REDEEM_RC=4
check "another manager: done with" seed spend
check "the seed is deleted from the card" [ ! -e "${CARD}" ]
check "and that manager's code is left to spend" [ -e "${SANDBOX}/state/code" ]
check "it is not adopted yet" is pulzr.adoption.state unadopted
unset REDEEM_RC

# ── /etc/pulzr/seed.json, from a config archive ─────────────────────────────

fresh
rmdir "${SANDBOX}/boot"
write_seed "${SANDBOX}/etc-seed.json" uplink= labels=
check "a config archive's seed: loads" seed boot
check "from etc" is pulzr.seed.from etc
check "no labels file without labels" [ ! -e "${SANDBOX}/state/labels.json" ]
"${STUBS}/uci" set pulzr.adoption.state=adopted
check "adopted by a scan instead: forgets" seed spend
check "the archive's seed is deleted" [ ! -e "${SANDBOX}/etc-seed.json" ]

# ── refused whole ───────────────────────────────────────────────────────────

refused() {
    local what="$1"; shift
    fresh
    write_seed "${CARD}" "$@"
    check "${what}: refused" not seed boot
    check "${what}: no manager set" not sets 1
    check "${what}: no code" [ ! -e "${SANDBOX}/state/code" ]
    check "${what}: no name" unset_ pulzr.seed.name
    check "${what}: no APN" unset_ network.wwan.apn
}
refused "version 2" 'seedVersion=2'
refused "a bad claim code" 'claim={"code":"ABCD-EFGH-JKL0"}'
refused "a name with a newline" 'name="a\nb"'
refused "a long name" "name=\"$(printf 'x%.0s' $(seq 65))\""
refused "half a coordinate" 'location={"latitude":34.0}'
refused "a latitude off the earth" 'location={"latitude":134.0,"longitude":1}'
refused "an APN with a space" 'uplink={"cellular":{"apn":"iot example"}}'
refused "an upper-case label key" 'labels={"Site":"x"}'
refused "a label key with a space" 'labels={"a b":"x"}'
refused "a number for a label" 'labels={"site":4}'
refused "a label over 256 characters" "labels={\"site\":\"$(printf 'x%.0s' $(seq 257))\"}"
refused "labels that are a list" 'labels=["site"]'
fresh
write_seed "${CARD}" 'labels={}'
check "no labels at all: loaded" seed boot
refused "33 labels" "labels={$(for i in $(seq 33); do printf '"k%s":"v",' "$i"; done | sed 's/,$//')}"

# Keys made of the letters BusyBox's tr took '[:space:]' to mean, and an
# accented name of 64 characters (more bytes than that).
fresh
write_seed "${CARD}" 'labels={"c/1":"a","a-b":"b","space.ace":"c"}' "name=\"$(printf 'é%.0s' $(seq 64))\""
check "keys of any of its letters: loaded" seed boot
check "a 64-character accented name: kept" [ "$(get pulzr.seed.name)" = "$(printf 'é%.0s' $(seq 64))" ]
refused "a 65-character accented name" "name=\"$(printf 'é%.0s' $(seq 65))\""
fresh
python3 -c "print('{\"seedVersion\":1,\"name\":\"' + 'x' * 17000 + '\"}')" > "${CARD}"
check "over 16 KiB: refused" not seed boot

fresh
write_seed "${CARD}"
export CLAIM_REFUSE="the manager's URL is not an https:// URL"
check "a manager pulzr-claim refuses: refused" not seed boot
check "with its reason" grep -q "not an https:// URL" "${SANDBOX}/log"
check "no code" [ ! -e "${SANDBOX}/state/code" ]
check "no name" unset_ pulzr.seed.name
check "not loaded" [ ! -e "${SANDBOX}/state/loaded" ]

fresh
write_seed "${CARD}" manager=
check "no manager: loads" seed boot
check "no manager: pulzr-claim not asked" not sets 1
check "no manager: the code still waits" [ -s "${SANDBOX}/state/code" ]

# ── an adopted gateway reads none ───────────────────────────────────────────

fresh
write_seed "${CARD}"
write_seed "${SANDBOX}/etc-seed.json"
"${STUBS}/uci" set pulzr.adoption.state=adopted
check "adopted: boots" seed boot
check "adopted: no manager set" not sets 1
check "adopted: no code" [ ! -e "${SANDBOX}/state/code" ]
check "adopted: the card's seed is deleted" [ ! -e "${CARD}" ]
check "adopted: and the archive's" [ ! -e "${SANDBOX}/etc-seed.json" ]

# ── a seed posted to the console (pulzr-seed take) ──────────────────────────

fresh
write_seed "${CARD}" 'name="the card"'
write_seed "${SANDBOX}/posted.json" 'name="posted"'
check "take: from a file" seed take "${SANDBOX}/posted.json"
check "take: it is applied" is pulzr.seed.name posted
check "take: from /etc" is pulzr.seed.from etc
check "take: kept where boot reads it" cmp -s "${SANDBOX}/posted.json" "${SANDBOX}/etc-seed.json"
check "take: the card's is gone, so boot does not read it first" [ ! -e "${CARD}" ]
check "take: its code waits" [ -s "${SANDBOX}/state/code" ]
check "take: boot again changes nothing" seed boot
check "take: still the posted one" is pulzr.seed.name posted
check "take: once" sets 1

fresh
write_seed "${SANDBOX}/posted.json" 'name="from stdin"'
check "take: from stdin" sh -c 'sh "$1" take - < "$2" >/dev/null 2>&1' sh "${SEED}" "${SANDBOX}/posted.json"
check "take: applied" is pulzr.seed.name "from stdin"

fresh
write_seed "${SANDBOX}/posted.json" 'seedVersion=2'
check "take: a bad seed is refused" not seed take "${SANDBOX}/posted.json"
check "take: with why" grep -q "not a version 1 seed" "${SANDBOX}/out"
check "take: nothing kept" [ ! -e "${SANDBOX}/etc-seed.json" ]
check "take: nothing applied" not sets 1

fresh
write_seed "${SANDBOX}/posted.json"
export CLAIM_REFUSE="the manager's URL is not an https:// URL"
check "take: a manager pulzr-claim refuses: refused" not seed take "${SANDBOX}/posted.json"
unset CLAIM_REFUSE
check "take: and not kept for the next boot" [ ! -e "${SANDBOX}/etc-seed.json" ]

# A new seed replaces the old one's code, and a refused one keeps it.
fresh
write_seed "${SANDBOX}/posted.json" 'claim={"code":"AAAA-BBBB-CCCC"}'
seed take "${SANDBOX}/posted.json"
write_seed "${SANDBOX}/posted.json" 'claim=' 'name="no code"'
check "take: a seed without a code over one with" seed take "${SANDBOX}/posted.json"
check "take: leaves no old code to spend with the new manager" [ ! -e "${SANDBOX}/state/code" ]
check "take: nor one aside" [ ! -e "${SANDBOX}/state/code.old" ]

fresh
write_seed "${SANDBOX}/posted.json" 'claim={"code":"AAAA-BBBB-CCCC"}'
seed take "${SANDBOX}/posted.json"
write_seed "${SANDBOX}/posted.json" 'claim={"code":"DDDD-EEEE-FFFF"}' 'name="next"'
export CLAIM_REFUSE="the manager's URL is not an https:// URL"
check "take: a refused manager" not seed take "${SANDBOX}/posted.json"
unset CLAIM_REFUSE
check "take: keeps the old code" grep -qx AAAA-BBBB-CCCC "${SANDBOX}/state/code"
check "take: and none aside" [ ! -e "${SANDBOX}/state/code.old" ]

fresh
write_seed "${SANDBOX}/posted.json" 'claim={"code":"AAAA-BBBB-CCCC"}'
seed take "${SANDBOX}/posted.json"
write_seed "${SANDBOX}/posted.json" 'claim={"code":"DDDD-EEEE-FFFF"}' 'name="next"'
check "take: a new code" seed take "${SANDBOX}/posted.json"
check "take: replaces the old" grep -qx DDDD-EEEE-FFFF "${SANDBOX}/state/code"

# Posted again after its code was refused: applied again.
fresh
write_seed "${SANDBOX}/posted.json"
seed take "${SANDBOX}/posted.json"
rm -f "${SANDBOX}/state/code"
check "take: the same seed again" seed take "${SANDBOX}/posted.json"
check "take: is applied again" sets 2
check "take: its code waits again" [ -s "${SANDBOX}/state/code" ]

# A card seed that cannot be deleted would win at the next boot.
fresh
mkdir -p "${CARD}/stuck"
write_seed "${SANDBOX}/posted.json"
check "take: a card seed that will not go: refused" not seed take "${SANDBOX}/posted.json"
check "take: says to delete it" grep -q "could not be deleted" "${SANDBOX}/out"
check "take: nothing kept" [ ! -e "${SANDBOX}/etc-seed.json" ]
check "take: nothing applied" not sets 1
rm -rf "${CARD}"

fresh
python3 -c "print('{\"seedVersion\":1,\"name\":\"' + 'x' * 17000 + '\"}')" > "${SANDBOX}/posted.json"
check "take: over 16 KiB: refused" not seed take "${SANDBOX}/posted.json"

fresh
write_seed "${SANDBOX}/posted.json"
"${STUBS}/uci" set pulzr.adoption.state=adopted
seed take "${SANDBOX}/posted.json"; rc=$?
check "take: adopted exits 3" [ "${rc}" = 3 ]
check "take: adopted applies nothing" not sets 1

echo "${pass} passed"
exit "${fail}"
