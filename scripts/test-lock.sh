#!/usr/bin/env bash
#
# pulzr-lock against a sysfs and stubs shaped like a Raspberry Pi 3B: the
# LAN9514 hub at 1-1 with the Ethernet on its port 1 and a dongle on port 3.
#
#   scripts/test-lock.sh
#
# What has to hold: no port carrying the Ethernet or a modem can be locked,
# a ganged hub's port power is never cut, a locked port keeps a device off
# unless it is allowed, an allowlist on an uplink has to name its router, and
# a SIM other than the pinned one takes cellular down until it is put back.

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCK="${ROOT_DIR}/feed/pulzr-base/files/usr/sbin/pulzr-lock"

command -v python3 >/dev/null 2>&1 || { echo "python3 is required (for the uci and jsonfilter stubs)" >&2; exit 2; }

SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT
STUBS="${SANDBOX}/bin"
SYS="${SANDBOX}/sys"
mkdir -p "${STUBS}"

# ── sysfs ──
dev() { # dev <path under devices> <vid> <pid> [serial] [product]
    local d="${SYS}/devices/$1"
    mkdir -p "${d}"
    echo "$2" > "${d}/idVendor"; echo "$3" > "${d}/idProduct"; echo 1 > "${d}/authorized"
    echo 1 > "${d}/busnum"; echo 1 > "${d}/devnum"
    [ -n "${4:-}" ] && echo "$4" > "${d}/serial"
    [ -n "${5:-}" ] && echo "$5" > "${d}/product"
    mkdir -p "${SYS}/bus/usb/devices"
    ln -s "${d}" "${SYS}/bus/usb/devices/${1##*/}"
}
port() { # port <hub path under devices> <hub name> <n>
    local d="${SYS}/devices/$1/$2:1.0"
    case "$2" in usb*) d="${SYS}/devices/$1/${2#usb}-0:1.0" ;; esac
    mkdir -p "${d}/$2-port$3"
    echo 0 > "${d}/$2-port$3/disable"
}
dev usb1 1d6b 0002
echo 1 > "${SYS}/devices/usb1/authorized_default"
port usb1 usb1 1
dev usb1/1-1 0424 ec00
for n in 1 2 3 4 5; do port usb1/1-1 1-1 "${n}"; done
# The Pi 3B's device tree names only the Ethernet under this hub, so the kernel
# calls its four USB-A ports "not used".
for n in 2 3 4 5; do echo "not used" > "${SYS}/devices/usb1/1-1/1-1:1.0/1-1-port${n}/connect_type"; done
dev usb1/1-1/1-1.1 0424 ec00
mkdir -p "${SYS}/devices/usb1/1-1/1-1.1/1-1.1:1.0/net/eth0" "${SYS}/class/net"
ln -s "${SYS}/devices/usb1/1-1/1-1.1/1-1.1:1.0" "${SYS}/devices/usb1/1-1/1-1.1/1-1.1:1.0/net/eth0/device"
ln -s "${SYS}/devices/usb1/1-1/1-1.1/1-1.1:1.0/net/eth0" "${SYS}/class/net/eth0"
dev usb1/1-1/1-1.3 10c4 ea60 ABC123 "SkyConnect"
echo " " > "${SYS}/devices/usb1/1-1/1-1.3/manufacturer"

# ── stubs ──
cat > "${STUBS}/uci" <<'EOF'
#!/usr/bin/env python3
import json, os, sys
path = os.path.join(os.environ['SANDBOX'], 'uci.json')
db = json.load(open(path)) if os.path.exists(path) else {}
args = [a for a in sys.argv[1:] if a != '-q']
op, rest = args[0], args[1:]
def key(s): return s.split('=', 1)[0].removeprefix('pulzr.lock.').removeprefix('pulzr.')
if op == 'get':
    k = key(rest[0])
    if k == 'lock':
        sys.exit(0 if db.get('_section') else 1)
    v = db.get(k)
    if v is None: sys.exit(1)
    print(' '.join(v) if isinstance(v, list) else v)
elif op == 'set':
    k, v = rest[0].split('=', 1)
    if key(k) == 'lock': db['_section'] = True
    else: db[key(k)] = v
elif op == 'add_list':
    k, v = rest[0].split('=', 1); db.setdefault(key(k), []).append(v)
elif op == 'del_list':
    k, v = rest[0].split('=', 1)
    if v in db.get(key(k), []): db[key(k)].remove(v)
    if db.get(key(k)) == []: del db[key(k)]
elif op == 'delete':
    db.pop(key(rest[0]), None)
json.dump(db, open(path, 'w'))
EOF
cat > "${STUBS}/jsonfilter" <<'EOF'
#!/usr/bin/env python3
# The paths pulzr-lock asks: @, @.<field>, @[*].<field>, VAR=@.<list>[*].<field>.
import json, sys
args = sys.argv[1:]
try:
    value = json.load(sys.stdin)
except Exception:
    sys.exit(1)
for i, a in enumerate(args):
    if a != '-e': continue
    name, _, expr = args[i + 1].rpartition('=')
    if '[*].' in expr:
        head, field = expr.split('[*].')
        items = value if head == '@' else value.get(head[2:], [])
        v = [x.get(field) for x in items]
        if name: print(f"export {name}='{' '.join(map(str, v))}';")
        else: print('\n'.join(map(str, v)))
        continue
    v = value
    for part in (expr[2:].split('.') if expr != '@' else []):
        v = v.get(part) if isinstance(v, dict) else None
    if v is None: sys.exit(1)
    print(v if isinstance(v, str) else json.dumps(v))
EOF
cat > "${STUBS}/pulzr-ports" <<'EOF'
#!/bin/sh
echo '{"ports":[{"name":"eth0","role":"uplink"}]}'
EOF
cat > "${STUBS}/ip" <<'EOF'
#!/bin/sh
case "$*" in
    "-4 route show default") echo "default via 10.0.0.1 dev eth0 proto static" ;;
    "neigh show 10.0.0.1 dev eth0") echo "10.0.0.1 lladdr AA:BB:CC:00:00:01 REACHABLE" ;;
esac
EOF
cat > "${STUBS}/lsusb" <<'EOF'
#!/bin/sh
echo "Hub Descriptor:"; echo "  wHubCharacteristic 0x0009"; echo "    Per-port power switching"
EOF
cat > "${STUBS}/nft" <<'EOF'
#!/bin/sh
case "$1" in
    -f) cat > "${SANDBOX}/nft.rules" ;;
    list) cat "${SANDBOX}/nft.seen" 2>/dev/null ;;
    delete) rm -f "${SANDBOX}/nft.rules" ;;
esac
EOF
cat > "${STUBS}/pulzr-modem-detect" <<'EOF'
#!/bin/sh
[ -f "${SANDBOX}/iccid" ] || { echo '{"present":false}'; exit 0; }
printf '{"present":true,"iccid":"%s"}\n' "$(cat "${SANDBOX}/iccid")"
EOF
cat > "${STUBS}/ubus" <<'EOF'
#!/bin/sh
[ -f "${SANDBOX}/wwan-up" ] && echo '{"up": true}' || echo '{"up": false}'
EOF
printf '#!/bin/sh\nrm -f "${SANDBOX}/wwan-up"; echo down >> "${SANDBOX}/wwan.log"\n' > "${STUBS}/ifdown"
printf '#!/bin/sh\ntouch "${SANDBOX}/wwan-up"; echo up >> "${SANDBOX}/wwan.log"\n' > "${STUBS}/ifup"
printf '#!/bin/sh\necho "$*" >> "${SANDBOX}/claim.log"\n' > "${STUBS}/pulzr-claim"
printf '#!/bin/sh\necho "$*" >> "${SANDBOX}/syslog"\n' > "${STUBS}/logger"
printf '#!/bin/sh\ncat "${SANDBOX}/modems.out" 2>/dev/null || echo "[]"\n' > "${STUBS}/usb-modems"
chmod +x "${STUBS}"/*

export PATH="${STUBS}:${PATH}" SANDBOX PULZR_SYSFS="${SYS}" PULZR_LOCK_RUN="${SANDBOX}/run"
export PULZR_USB_MODEMS="${STUBS}/usb-modems"

fail=0
pass=0
check() {
    local what="$1"; shift
    if "$@"; then pass=$((pass + 1)); else echo "FAIL: ${what}"; fail=1; fi
}
lock() { bash "${LOCK}" "$@" 2>"${SANDBOX}/err"; }
not() { ! "$@"; }
has() { grep -q -- "$2" "$1" 2>/dev/null; }
attr() { cat "${SYS}/devices/$1"; }
# modes_of <status> <port>: the port's modes, comma-separated.
modes_of() { python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(",".join(next(p for p in d["usb"]["ports"] if p["port"]==sys.argv[2])["modes"]))' "$1" "$2"; }

# ── USB ──
st="$(lock status)"
check "status is JSON" python3 -c 'import json,sys; json.loads(sys.argv[1])' "${st}"
check "a blank manufacturer leaves no leading space" python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert next(p for p in d["usb"]["ports"] if p["port"]=="1-1.3")["device"]["label"]=="SkyConnect"' "${st}"
check "ports the device tree leaves out are listed" test "$(modes_of "${st}" 1-1.5)" = open,locked
check "the Ethernet's port cannot be locked" test -z "$(modes_of "${st}" 1-1.1)"
check "nor the hub carrying it" test -z "$(modes_of "${st}" 1-1)"
check "a ganged hub's port is offered locked, not off" test "$(modes_of "${st}" 1-1.3)" = open,locked
check "power off refused on the LAN9514" not lock set usb 1-1.3 off
check "locking the Ethernet's port refused" not lock set usb 1-1.1 locked
check "and said why" has "${SANDBOX}/err" "carries eth0"
check "a refusal wrote nothing" not test -f "${SANDBOX}/uci.json"

check "lock 1-1.3" lock set usb 1-1.3 locked >/dev/null
check "new devices start unauthorized" test "$(attr usb1/authorized_default)" = 0
check "the dongle on it is deauthorized" test "$(attr usb1/1-1/1-1.3/authorized)" = 0
check "the Ethernet stays authorized" test "$(attr usb1/1-1/1-1.1/authorized)" = 1
check "the dongle already there is recorded" has "${SANDBOX}/run/blocked" "10c4:ea60:ABC123"
check "once, not on every apply" sh -c "bash '${LOCK}' apply usb; test \$(grep -c 10c4:ea60:ABC123 '${SANDBOX}/run/blocked') = 1"

# A new device on the locked port is kept off and reported; one elsewhere is let in.
dev usb1/1-1/1-1.3/1-1.3.2 1a86 7523 "" "USB Serial"
echo 0 > "${SYS}/devices/usb1/1-1/1-1.3/1-1.3.2/authorized"
ACTION=add DEVTYPE=usb_device DEVPATH=/devices/usb1/1-1/1-1.3/1-1.3.2 lock usb-event
check "a device behind the locked port stays off" test "$(attr usb1/1-1/1-1.3/1-1.3.2/authorized)" = 0
check "and is recorded as blocked" has "${SANDBOX}/run/blocked" "1a86:7523:@1-1.3.2"
check "and logged" has "${SANDBOX}/syslog" "kept off a locked port"
dev usb1/1-1/1-1.4 0bda 8771 "00E04C239987"
echo 0 > "${SYS}/devices/usb1/1-1/1-1.4/authorized"
ACTION=add DEVTYPE=usb_device DEVPATH=/devices/usb1/1-1/1-1.4 lock usb-event
check "a device on an open port is authorized" test "$(attr usb1/1-1/1-1.4/authorized)" = 1

check "allow the dongle" lock set allow 10c4:ea60:ABC123 >/dev/null
check "an allowed device on a locked port is authorized" test "$(attr usb1/1-1/1-1.3/authorized)" = 1
check "facts count it" sh -c "bash '${LOCK}' facts | grep -q '\"usb\":{\"locked\":1,\"off\":0,\"allow\":1}'"
check "facts carry what was blocked" sh -c "bash '${LOCK}' facts | grep -q '\"kind\":\"usb\",\"port\":\"1-1.3\"'"

check "unlock" lock set usb 1-1.3 open deny 10c4:ea60:ABC123 >/dev/null
check "authorized_default back to 1" test "$(attr usb1/authorized_default)" = 1
check "the device behind it is let in" test "$(attr usb1/1-1/1-1.3/1-1.3.2/authorized)" = 1

# A modem's port cannot be locked.
echo '[{"port":"1-1.4"}]' > "${SANDBOX}/modems.out"
check "a modem's port refused" not lock set usb 1-1.4 locked
rm -f "${SANDBOX}/modems.out"

# A second root hub that switches power per port (an Opal's): off is offered,
# and cuts the port.
dev usb2 1d6b 0002
port usb2 usb2 1
st="$(lock status)"
check "a per-port hub offers off" test "$(modes_of "${st}" 2-1)" = open,locked,off
check "off" lock set usb 2-1 off >/dev/null
check "disables the port" test "$(cat "${SYS}/devices/usb2/2-0:1.0/usb2-port1/disable")" = 1
check "on again" lock set usb 2-1 open >/dev/null
check "enables it" test "$(cat "${SYS}/devices/usb2/2-0:1.0/usb2-port1/disable")" = 0
# A port something else cut (pulzr-modem-park, a switched-off modem) stays cut:
# the lock turns back on only the ports it turned off.
echo 1 > "${SYS}/devices/usb2/2-0:1.0/usb2-port1/disable"
check "apply at boot" lock apply usb >/dev/null
check "leaves another's cut port off" test "$(cat "${SYS}/devices/usb2/2-0:1.0/usb2-port1/disable")" = 1
echo 0 > "${SYS}/devices/usb2/2-0:1.0/usb2-port1/disable"

# ── Ethernet ──
check "turning off the uplink refused" not lock set eth eth0 off
check "an allowlist without the router refused" not lock set eth eth0 aa:bb:cc:00:00:99
check "and said which router" has "${SANDBOX}/err" "aa:bb:cc:00:00:01"
check "an allowlist with it" lock set eth eth0 AA:BB:CC:00:00:01,aa:bb:cc:00:00:02 >/dev/null
check "renders an ingress chain on eth0" has "${SANDBOX}/nft.rules" 'hook ingress device "eth0"'
check "accepting the allowlist" has "${SANDBOX}/nft.rules" "ether saddr { aa:bb:cc:00:00:01,aa:bb:cc:00:00:02 } accept"
check "and dropping the rest" has "${SANDBOX}/nft.rules" "counter drop"
echo 'elements = { 3c:22:fb:12:34:56 expires 59m }' > "${SANDBOX}/nft.seen"
lock check
check "a dropped laptop is recorded" has "${SANDBOX}/run/blocked" "3c:22:fb:12:34:56"
sleep 0.3
check "and Pulzr Cloud told" has "${SANDBOX}/claim.log" "lock"
: > "${SANDBOX}/run/blocked"
lock check
check "only once" not has "${SANDBOX}/run/blocked" "3c:22:fb"
check "open it" lock set eth eth0 open >/dev/null
check "the table goes" not test -f "${SANDBOX}/nft.rules"

# ── SIM ──
check "nothing to pin without a SIM" not lock set sim pin
echo 8988228066614207615 > "${SANDBOX}/iccid"; touch "${SANDBOX}/wwan-up"
check "pin" lock set sim pin >/dev/null
check "pinned the SIM in the modem" sh -c "bash '${LOCK}' status | grep -q '\"pinned\":\"8988228066614207615\",\"state\":\"ok\"'"
echo 8988228066614200000 > "${SANDBOX}/iccid"
lock check sim
check "a different SIM takes cellular down" not test -f "${SANDBOX}/wwan-up"
check "and is recorded" has "${SANDBOX}/run/blocked" "8988228066614200000"
touch "${SANDBOX}/wwan-up"
lock check sim
check "and keeps it down" not test -f "${SANDBOX}/wwan-up"
: > "${SANDBOX}/modem-gone"; rm -f "${SANDBOX}/iccid"
lock check sim
check "an unreadable SIM is not a different one" sh -c "grep -qx absent '${SANDBOX}/run/sim'"
echo 8988228066614207615 > "${SANDBOX}/iccid"
lock check sim
check "the pinned SIM back brings cellular up" test -f "${SANDBOX}/wwan-up"
echo 8988228066614200000 > "${SANDBOX}/iccid"; lock check sim
check "unpin lets the new SIM work" lock set sim unpin >/dev/null
check "cellular up again" test -f "${SANDBOX}/wwan-up"

echo "${pass} passed"
exit "${fail}"
