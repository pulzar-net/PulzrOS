#!/usr/bin/env bash
#
# Run pulzr-adopt's bundle install and pulzr-fleet-keys against a sandbox.
#
#   scripts/test-adopt.sh
#
# An adoption bundle may name the manager the gateway answers to from then
# on: its URL, the SSH user CAs and fleet keys root trusts, and the CA its
# console certificate must come from. What gets written decides who has root
# on the gateway, so: that a bundle with no manager changes nothing (Pulzr
# Cloud's, every gateway today), that a manager replaces the image's keys
# rather than adding to them, that one bad field refuses the whole adoption,
# and that the manager's URL is where the gateway calls afterwards. With uci,
# jsonfilter, curl and logger stubbed; openssl is the host's.

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADOPT="${ROOT_DIR}/feed/pulzr-adopt/files/usr/sbin/pulzr-adopt"
FLEET_KEYS="${ROOT_DIR}/feed/pulzr-base/files/usr/sbin/pulzr-fleet-keys"
SHIPPED_CA="${ROOT_DIR}/boards/common/ssh/pulzr_user_ca.pub"
SHIPPED_FLEET="${ROOT_DIR}/boards/common/ssh/fleet/pulzr-fleet.pub"

command -v python3 >/dev/null 2>&1 || { echo "python3 is required" >&2; exit 2; }
command -v openssl >/dev/null 2>&1 || { echo "openssl is required" >&2; exit 2; }

SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT
STUBS="${SANDBOX}/bin"
mkdir -p "${STUBS}"
export SANDBOX UCI_DB="${SANDBOX}/uci.db"

# ── stubs ───────────────────────────────────────────────────────────────────

# key=value lines; a list is its values, space-separated, as `uci get` prints.
cat > "${STUBS}/uci" <<'EOF'
#!/usr/bin/env python3
import os, re, sys
db_path = os.environ['UCI_DB']
args = [a for a in sys.argv[1:] if a != '-q']
db = {}
if os.path.exists(db_path):
    for line in open(db_path):
        k, _, v = line.rstrip('\n').partition('=')
        db[k] = v
def value(v):
    v = v.strip()
    return v[1:-1] if len(v) >= 2 and v[0] == v[-1] == "'" else v
def run(cmd, rest):
    if cmd == 'get':
        if rest[0] not in db: sys.exit(1)
        print(db[rest[0]])
    elif cmd == 'set':
        k, _, v = rest[0].partition('='); db[k] = value(v)
    elif cmd == 'add_list':
        k, _, v = rest[0].partition('='); db[k] = (db.get(k, '') + ' ' + value(v)).strip()
    elif cmd == 'delete':
        for k in [k for k in db if k == rest[0] or k.startswith(rest[0] + '.')]: del db[k]
    elif cmd == 'commit':
        with open(db_path + '.committed', 'w') as f:
            for k, v in db.items(): f.write(f'{k}={v}\n')
    elif cmd == 'revert':
        # Back to the last commit: what a failed batch must leave.
        if os.path.exists(db_path + '.committed'):
            db.clear()
            for line in open(db_path + '.committed'):
                k, _, v = line.rstrip('\n').partition('=')
                db[k] = v
    else:
        sys.exit(1)
if args[0] == 'batch' and os.environ.get('UCI_BATCH_FAIL'):
    sys.exit(1)
if args[0] == 'batch':
    for line in sys.stdin:
        parts = line.strip().split(None, 1)
        if parts: run(parts[0], parts[1:])
else:
    run(args[0], args[1:])
with open(db_path, 'w') as f:
    for k, v in db.items(): f.write(f'{k}={v}\n')
EOF

# jsonfilter -e '@.a.b' or '@.a.b[*]', from stdin or -i.
cat > "${STUBS}/jsonfilter" <<'EOF'
#!/usr/bin/env python3
import json, sys
args = sys.argv[1:]
expr = args[args.index('-e') + 1]
src = open(args[args.index('-i') + 1]) if '-i' in args else sys.stdin
each = expr.endswith('[*]')
path = expr[2:-3] if each else expr[2:]
try:
    value = json.load(src)
    for part in filter(None, path.split('.')):
        value = value[part]
except Exception:
    sys.exit(1)
def show(v):
    if isinstance(v, bool): print('true' if v else 'false')
    elif isinstance(v, (dict, list)): print(json.dumps(v))
    elif v is not None: print(v)
if each:
    if not isinstance(value, list): sys.exit(1)
    for v in value: show(v)
else:
    if value is None: sys.exit(1)
    show(value)
EOF

# The URL and body of each request; the answer is ${CURL_ANSWER}.
# pulzr-claim redeem: what pulzr-adopt handed it.
cat > "${STUBS}/pulzr-claim" <<'EOF'
#!/bin/sh
[ "$1" = redeem ] || exit 2
cat > "${SANDBOX}/redeem.json"
EOF
chmod +x "${STUBS}/pulzr-claim"

cat > "${STUBS}/curl" <<'EOF'
#!/bin/sh
for a in "$@"; do case "${a}" in http*) echo "${a}" >> "${SANDBOX}/curl.log" ;; esac; done
cat "${CURL_ANSWER}"
EOF

cat > "${STUBS}/logger" <<'EOF'
#!/bin/sh
echo "$*" >> "${SANDBOX}/log"
EOF

for cmd in pulzr-ssh-setup pulzr-fleet-keys; do
    printf '#!/bin/sh\necho %s >> "${SANDBOX}/calls"\n' "${cmd}" > "${STUBS}/${cmd}"
done
printf '#!/bin/sh\necho "pulzr-reboot $1 $2" >> "${SANDBOX}/calls"\n' > "${STUBS}/pulzr-reboot"
export PULZR_RESTORE_WAIT=0

chmod +x "${STUBS}"/*
export PATH="${STUBS}:${PATH}"

BOARD="${SANDBOX}/board.conf"
cat > "${BOARD}" <<'EOF'
PULZR_NET_URL='https://app.pulzr.net'
BOARD_ID='rpi4'
PULZR_VERSION='0.0.0'
EOF
export PULZR_BOARD_CONF="${BOARD}" PULZR_STATE_DIR="${SANDBOX}/state"
export PULZR_SHARE_DIR="${ROOT_DIR}/feed/pulzr-base/files/usr/share/pulzr"

# ── keys ────────────────────────────────────────────────────────────────────

# An OpenSSH public key line of a type, with made-up key bytes.
key() {
    python3 - "$1" "$2" <<'PY'
import base64, struct, sys
kind, fill = sys.argv[1], sys.argv[2].encode()
s = lambda b: struct.pack('>I', len(b)) + b
if kind == 'ssh-ed25519':
    blob = s(b'ssh-ed25519') + s(fill * 32)
elif kind == 'ssh-rsa':
    blob = s(b'ssh-rsa') + s(b'\x01\x00\x01') + s(b'\x00' + fill * 384)
elif kind == 'ssh-rsa-2048':
    blob = s(b'ssh-rsa') + s(b'\x01\x00\x01') + s(b'\x00' + fill * 256)
    kind = 'ssh-rsa'
elif kind == 'ecdsa-sha2-nistp256':
    blob = s(b'ecdsa-sha2-nistp256') + s(b'nistp256') + s(b'\x04' + fill * 64)
else:
    blob = s(kind.encode()) + s(fill * 32)
print(kind, base64.b64encode(blob).decode(), 'comment@somewhere')
PY
}
blob() { echo "$1" | awk '{ print $2 }'; }

CA1="$(key ssh-ed25519 a)"
CA2="$(key ssh-ed25519 b)"
FLEET_ED="$(key ssh-ed25519 c)"
FLEET_RSA="$(key ssh-rsa d)"
FLEET_P256="$(key ecdsa-sha2-nistp256 e)"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 \
    -keyout "${SANDBOX}/ca.key" -out "${SANDBOX}/ca.pem" -subj /CN=console-ca 2>/dev/null
CONSOLE_CA="$(openssl x509 -in "${SANDBOX}/ca.pem" -outform DER | openssl base64 -A)"
RECOVERY="$(key ssh-ed25519 r | awk '{ print $2 }')"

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
called() { grep -qx "$1" "${SANDBOX}/calls"; }

fresh() {
    rm -rf "${SANDBOX}/state" "${SANDBOX}/calls" "${SANDBOX}/log" "${SANDBOX}/curl.log" "${UCI_DB}.committed"
    mkdir -p "${SANDBOX}/state"
    printf '%s\n' 'pulzr.identity.gateway_eui=0016c001f1500abc' 'pulzr.adoption.state=unadopted' > "${UCI_DB}"
}

# bundle <manager JSON or nothing> [recovery key]: an adoption bundle for
# this gateway.
bundle() {
    python3 - "${1:-}" "${2-${RECOVERY}}" > "${SANDBOX}/bundle.json" <<'PY'
import json, sys
b = {'eui': '0016c001f1500abc', 'org': 'org-1',
     'mqtt': {'username': 'gw', 'password': 'pw', 'host': 'mqtt.example.net', 'topicPrefix': 'gw/x'}}
if sys.argv[2]:
    b['recoveryPublicKey'] = sys.argv[2]
if sys.argv[1]:
    b['manager'] = json.loads(sys.argv[1])
print(json.dumps(b))
PY
}
apply() { sh "${ADOPT}" --from-bundle "${SANDBOX}/bundle.json" > "${SANDBOX}/out" 2>&1; }

manager() {
    python3 - "$@" <<'PY'
import json, sys
m = {}
for arg in sys.argv[1:]:
    k, _, v = arg.partition('=')
    m[k] = json.loads(v) if v[:1] in '[{"' else v
print(json.dumps(m))
PY
}

# ── a bundle with no manager: Pulzr Cloud's, every gateway today ────────────

fresh
bundle
check "adopts" apply
check "adopted" is pulzr.adoption.state adopted
check "no manager is written" unset_ pulzr.manager.url
check "no CA is written" unset_ pulzr.manager.ssh_ca
check "what root trusts is not recomposed" [ ! -e "${SANDBOX}/calls" ]
check "its EUI is its own" is pulzr.identity.gateway_eui 0016c001f1500abc

# ── added again after a reset ───────────────────────────────────────────────

restoring() {
    python3 - "$1" "${SANDBOX}/bundle.json" <<'PY'
import json, sys
b = json.load(open(sys.argv[2])); b['restore'] = {'eui': sys.argv[1]}
json.dump(b, open(sys.argv[2], 'w'))
PY
}
fresh
bundle
restoring 0016c001f1500111
check "a bundle with the EUI it had: adopts" apply
check "takes that EUI" is pulzr.identity.gateway_eui 0016c001f1500111
check "with the rest of the adoption" is pulzr.mqtt.username gw
for _ in 1 2 3 4 5 6 7 8 9 10; do called "pulzr-reboot now asked" && break; sleep 0.2; done
check "and restarts once, as it" called "pulzr-reboot now asked"
fresh
bundle
restoring "0016'; x"
check "an EUI that is not one: refused" not apply
check "with nothing written" is pulzr.identity.gateway_eui 0016c001f1500abc
check "and not adopted" is pulzr.adoption.state unadopted

# ── a bundle that names a manager ───────────────────────────────────────────

fresh
bundle "$(manager url=https://manager.example.org/ \
    "sshUserCAs=[\"${CA1}\", \"${CA2}\"]" \
    "fleetKeys=[\"${FLEET_ED}\", \"${FLEET_RSA}\", \"${FLEET_P256}\"]" \
    "consoleCa=\"${CONSOLE_CA}\"")"
check "adopts" apply
check "adopted" is pulzr.adoption.state adopted
check "the URL, without its trailing slash" is pulzr.manager.url https://manager.example.org
check "both CAs, as their base64" is pulzr.manager.ssh_ca "$(blob "${CA1}") $(blob "${CA2}")"
check "every fleet key, as its base64" is pulzr.manager.fleet_key "$(blob "${FLEET_ED}") $(blob "${FLEET_RSA}") $(blob "${FLEET_P256}")"
check "the console CA" is pulzr.manager.console_ca "${CONSOLE_CA}"
check "the manager's recovery key" [ "$(cat "${SANDBOX}/state/recovery.pub")" = "${RECOVERY}" ]
check "authorized_keys is recomposed now" called pulzr-fleet-keys
check "sshd's CA is rewritten now" called pulzr-ssh-setup

# The next adoption call goes to the manager, not the image's URL.
sh "${ADOPT}" --release >/dev/null 2>&1
check "release keeps the manager" is pulzr.manager.url https://manager.example.org
bundle
cp "${SANDBOX}/bundle.json" "${SANDBOX}/answer.json"
sh "${ADOPT}" ABCD-EFGH-JKLM >/dev/null 2>&1
check "a typed code is spent on the claim" [ "$(cat "${SANDBOX}/redeem.json")" = '{"code":"ABCD-EFGH-JKLM"}' ]
check "and posts nothing itself" not grep -q "gateway-ops/adopt" "${SANDBOX}/curl.log"
rm -f "${SANDBOX}/redeem.json"
check "a malformed code is refused" not sh "${ADOPT}" 'ABCD-EFGH-JKL"' >/dev/null 2>&1
check "before redeeming" [ ! -e "${SANDBOX}/redeem.json" ]
check "a re-adoption with no manager keeps it" is pulzr.manager.url https://manager.example.org
check "and its CAs" is pulzr.manager.ssh_ca "$(blob "${CA1}") $(blob "${CA2}")"

# A new manager replaces the old one whole: no CA of the last survives.
bundle "$(manager url=https://other.example:8443/base "sshUserCAs=[\"${CA2}\"]")"
sh "${ADOPT}" --release >/dev/null 2>&1
check "adopts into another manager" apply
check "its URL" is pulzr.manager.url https://other.example:8443/base
check "only its CA" is pulzr.manager.ssh_ca "$(blob "${CA2}")"
check "no fleet key left from the last" unset_ pulzr.manager.fleet_key
check "no console CA left from the last" unset_ pulzr.manager.console_ca

# A manager uci cannot write: the adoption stops, and the last manager is not
# left deleted for the next commit to apply.
sh "${ADOPT}" --release >/dev/null 2>&1
bundle "$(manager url=https://third.example "sshUserCAs=[\"${CA1}\"]")"
export UCI_BATCH_FAIL=1
check "a manager uci cannot write: not adopted" not apply
unset UCI_BATCH_FAIL
check "says so" grep -q "Could not write the manager" "${SANDBOX}/out"
check "the last manager is not left deleted" is pulzr.manager.url https://other.example:8443/base
check "nor its CA" is pulzr.manager.ssh_ca "$(blob "${CA2}")"

# Named and empty: none, never the image's.
fresh
bundle "$(manager url=https://manager.example.org "sshUserCAs=[]")"
check "a manager with no keys adopts" apply
check "with no CA" unset_ pulzr.manager.ssh_ca
check "and no fleet key" unset_ pulzr.manager.fleet_key
check "and is still the manager" is pulzr.manager.url https://manager.example.org

# ── one bad field refuses the adoption ──────────────────────────────────────

refused() {
    local what="$1"
    fresh
    bundle "$2" "${3-${RECOVERY}}"
    check "${what}: refused" not apply
    check "${what}: says why" grep -q "Refusing to adopt" "${SANDBOX}/out"
    check "${what}: and only why" not grep -q "pulzr.manager" "${SANDBOX}/out"
    check "${what}: left unadopted" is pulzr.adoption.state unadopted
    check "${what}: no manager written" unset_ pulzr.manager.url
    check "${what}: no broker login written" unset_ pulzr.mqtt.username
    check "${what}: local sign-in left on" unset_ pulzr.console.local_login
}

refused "no URL" "$(manager "sshUserCAs=[\"${CA1}\"]")"
refused "an http:// URL" "$(manager url=http://manager.example.org)"
refused "a URL with a quote" "$(manager "url=https://manager.example.org/'x")"
refused "a URL with a space" "$(manager "url=https://manager.example.org/ x")"
refused "an RSA CA" "$(manager url=https://m.example "sshUserCAs=[\"${FLEET_RSA}\"]")"
refused "a CA with a short key" "$(manager url=https://m.example "sshUserCAs=[\"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA\"]")"
refused "a CA whose type and key disagree" "$(manager url=https://m.example "sshUserCAs=[\"ssh-ed25519 $(blob "${FLEET_P256}")\"]")"
refused "an RSA fleet key under 3072 bits" "$(manager url=https://m.example "fleetKeys=[\"$(key ssh-rsa-2048 d)\"]")"
refused "a fleet key of another type" "$(manager url=https://m.example "fleetKeys=[\"$(key ssh-dss f)\"]")"
refused "a fleet key that is the CA" "$(manager url=https://m.example "sshUserCAs=[\"${CA1}\"]" "fleetKeys=[\"${CA1}\"]")"
refused "a console CA that is not a certificate" "$(manager url=https://m.example "consoleCa=\"bm90IGEgY2VydA==\"")"

# The image's recovery key is Pulzr's: kept, it would sign this gateway's
# console sign-ins for Pulzr. An image whose key is on disk still refuses.
fresh
echo "image recovery key" > "${SANDBOX}/state/recovery.pub"
bundle "$(manager url=https://m.example)" ""
check "a manager with no recovery key: refused" not apply
check "says why" grep -q "named no recovery key" "${SANDBOX}/out"
check "no manager written" unset_ pulzr.manager.url
check "left unadopted" is pulzr.adoption.state unadopted
check "the image's key is not replaced by nothing" [ "$(cat "${SANDBOX}/state/recovery.pub")" = "image recovery key" ]
bundle "" ""
check "no manager and no recovery key, with the image's: adopts as before" apply

# ── the LAN's pulzr_dst names ───────────────────────────────────────────────
# Written by 25-pulzr-lan at first boot and by adoption when it names a
# manager, from one list.

fresh
printf '%s\n' 'dhcp.pulzr_dst=ipset' 'dhcp.pulzr_dst.domain=pulzr.net' >> "${UCI_DB}"
bundle "$(manager url=https://manager.example.org:8443 "sshUserCAs=[\"${CA1}\"]")"
check "adopts" apply
check "the set names the manager's host beside Pulzr's domain" is dhcp.pulzr_dst.domain "pulzr.net manager.example.org mqtt.example.net"

fresh
printf '%s\n' 'dhcp.pulzr_dst=ipset' 'dhcp.pulzr_dst.domain=pulzr.net' >> "${UCI_DB}"
bundle
check "a bundle with no manager adopts" apply
check "and leaves the set alone" is dhcp.pulzr_dst.domain pulzr.net

fresh
bundle "$(manager url=https://manager.example.org)"
check "a gateway without the LAN add-on adopts" apply
check "and gets no set" unset_ dhcp.pulzr_dst.domain

domains() { sh -c '. "$1"; . "$2"; pulzr_dst_domains' sh "${BOARD}" "${PULZR_SHARE_DIR}/pulzr-dst.sh"; }
fresh
check "no manager: the image's" [ "$(domains)" = "pulzr.net" ]
"${STUBS}/uci" set pulzr.mqtt.host=mqtt.example.net
check "no manager: the broker's last two labels, as before" [ "$(domains)" = "pulzr.net example.net" ]
"${STUBS}/uci" set pulzr.manager.url=https://x.example.co.uk/x
check "a manager: its host and its broker's whole, not co.uk" [ "$(domains)" = "pulzr.net x.example.co.uk mqtt.example.net" ]

# ── pulzr-claim manager: the manager to claim at, before adoption ──────────

CLAIM="${ROOT_DIR}/feed/pulzr-adopt/files/usr/sbin/pulzr-claim"
if ! command -v hexdump >/dev/null 2>&1; then
    printf '#!/bin/sh\nod -An -v -tx1 | tr -d " \\n"\n' > "${STUBS}/hexdump"
    chmod +x "${STUBS}/hexdump"
fi
export PULZR_CLAIM_DIR="${SANDBOX}/claim" PULZR_RECOVERY_PUB="${SANDBOX}/recovery.pub" \
    PULZR_ROM_RECOVERY_PUB="${SANDBOX}/rom-recovery.pub"
claim() { bash "${CLAIM}" "$@" > "${SANDBOX}/out" 2>&1; }
echo "image recovery key" > "${SANDBOX}/rom-recovery.pub"

fresh
cp "${SANDBOX}/rom-recovery.pub" "${SANDBOX}/recovery.pub"
claim manager
check "show: the image's manager" grep -qx '{"url":"https://app.pulzr.net","named":false}' "${SANDBOX}/out"
bash "${CLAIM}" status >/dev/null 2>&1
old_id="$(cat "${SANDBOX}/claim/id" 2>/dev/null)"
manager url=https://manager.example.org "sshUserCAs=[\"${CA1}\"]" "fleetKeys=[\"${FLEET_ED}\"]" > "${SANDBOX}/m.json"
check "set: takes the manager" claim manager set "${SANDBOX}/m.json"
check "and says so" grep -qx '{"url":"https://manager.example.org","named":true}' "${SANDBOX}/out"
check "its URL" is pulzr.manager.url https://manager.example.org
check "its CA" is pulzr.manager.ssh_ca "$(blob "${CA1}")"
check "its fleet key" is pulzr.manager.fleet_key "$(blob "${FLEET_ED}")"
check "the image's recovery key is gone" [ ! -e "${SANDBOX}/recovery.pub" ]
check "what root trusts is recomposed now" called pulzr-fleet-keys
check "and sshd's CA" called pulzr-ssh-setup
check "a new claim is minted" [ -s "${SANDBOX}/claim/id" ]
check "not the old one" [ "$(cat "${SANDBOX}/claim/id")" != "${old_id}" ]
check "from stdin as well" sh -c 'bash "$1" manager set - < "$2" >/dev/null 2>&1' sh "${CLAIM}" "${SANDBOX}/m.json"
manager url=https://other.example "sshUserCAs=[\"${CA2}\"]" > "${SANDBOX}/m2.json"
export UCI_BATCH_FAIL=1
check "a manager uci cannot write: refused" not claim manager set "${SANDBOX}/m2.json"
unset UCI_BATCH_FAIL
check "says so" grep -q "Could not write the manager" "${SANDBOX}/out"
check "the last manager is not left deleted" is pulzr.manager.url https://manager.example.org
check "nor its CA" is pulzr.manager.ssh_ca "$(blob "${CA1}")"

# A claim at the new manager whose bundle brings no recovery key is no adoption:
# the image's key is gone and the manager's is required.
bundle "" ""
check "its bundle without a recovery key: refused" not apply
check "says why" grep -q "recovery" "${SANDBOX}/out"

manager url=http://manager.example.org > "${SANDBOX}/bad.json"
check "a bad manager: refused" not claim manager set "${SANDBOX}/bad.json"
check "with only the reason" grep -qx "the manager's URL is not an https:// URL" "${SANDBOX}/out"
check "and the last manager kept" is pulzr.manager.url https://manager.example.org
echo 'not json' > "${SANDBOX}/bad.json"
check "not JSON: refused" not claim manager set "${SANDBOX}/bad.json"

check "clear: back to the image's" claim manager clear
check "no manager" unset_ pulzr.manager.url
check "no CA of its" unset_ pulzr.manager.ssh_ca
check "the image's recovery key again" cmp -s "${SANDBOX}/rom-recovery.pub" "${SANDBOX}/recovery.pub"

"${STUBS}/uci" set pulzr.adoption.state=adopted
check "adopted: set refused" not claim manager set "${SANDBOX}/m.json"
check "adopted: clear refused" not claim manager clear
check "and nothing changed" unset_ pulzr.manager.url
"${STUBS}/uci" set pulzr.adoption.state=adopting
check "adopting: refused" not claim manager set "${SANDBOX}/m.json"

# ── pulzr-fleet-keys ────────────────────────────────────────────────────────

ROOT="${SANDBOX}/root"
compose() { PULZR_ROOT="${ROOT}" sh "${FLEET_KEYS}"; }
authorized() { cat "${ROOT}/root/.ssh/authorized_keys" 2>/dev/null; }
rm -rf "${ROOT}"
mkdir -p "${ROOT}/usr/share/pulzr" "${ROOT}/etc/pulzr"
cp "${SHIPPED_FLEET}" "${ROOT}/usr/share/pulzr/fleet-keys"
printf '%s\n' 'pulzr.identity.gateway_eui=0016c001f1500abc' > "${UCI_DB}"

check "no manager: runs" compose
check "no manager: the image's fleet key" [ "$(authorized)" = "$(grep -hE '^(ssh-|ecdsa-)' "${SHIPPED_FLEET}")" ]
check "and dropbear's copy" cmp -s "${ROOT}/etc/dropbear/authorized_keys" "${ROOT}/root/.ssh/authorized_keys"

"${STUBS}/uci" set pulzr.manager.url=https://manager.example.org
"${STUBS}/uci" add_list pulzr.manager.fleet_key="$(blob "${FLEET_ED}")"
"${STUBS}/uci" add_list pulzr.manager.fleet_key="$(blob "${FLEET_RSA}")"
"${STUBS}/uci" add_list pulzr.manager.fleet_key="$(blob "${FLEET_P256}")"
check "a manager: runs" compose
check "a manager: its ed25519 key" grep -qx "ssh-ed25519 $(blob "${FLEET_ED}")" "${ROOT}/root/.ssh/authorized_keys"
check "its RSA key" grep -qx "ssh-rsa $(blob "${FLEET_RSA}")" "${ROOT}/root/.ssh/authorized_keys"
check "its P-256 key" grep -qx "ecdsa-sha2-nistp256 $(blob "${FLEET_P256}")" "${ROOT}/root/.ssh/authorized_keys"
check "and not the image's" not grep -qF "$(awk '{ print $2 }' "${SHIPPED_FLEET}")" "${ROOT}/root/.ssh/authorized_keys"
check "three keys" [ "$(authorized | wc -l | tr -d ' ')" = 3 ]

"${STUBS}/uci" delete pulzr.manager.fleet_key
check "a manager that named none: runs" compose
check "a manager that named none: no authorized_keys" [ ! -e "${ROOT}/root/.ssh/authorized_keys" ]
check "and not dropbear's either" [ ! -e "${ROOT}/etc/dropbear/authorized_keys" ]

# A development image's site keys still go in beside the manager's.
echo "PULZR_DEV=1" > "${SANDBOX}/dev.conf"
echo "${FLEET_ED}" > "${ROOT}/etc/pulzr/site-keys"
check "a development image: runs" env PULZR_BOARD_CONF="${SANDBOX}/dev.conf" PULZR_ROOT="${ROOT}" sh "${FLEET_KEYS}"
check "a development image: its site key" grep -qF "$(blob "${FLEET_ED}")" "${ROOT}/root/.ssh/authorized_keys"

echo "${pass} passed"
exit "${fail}"
