#!/usr/bin/env bash
#
# ip-accessory (pulzr-ip) and the [ip] accessory entries pulzr-edge-ip's init
# writes from it, against stubs.
#
#   scripts/test-ip-accessory.sh
#
# What it must do: take only a private address and one of the wired uplinks;
# replace the whole list on `set`, four at most; hold a probe's address only
# for its window; and give pulzr-edge-ip each as one address bound to its
# uplink's device, never a subnet.
set -uo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOL="${ROOT_DIR}/feed/pulzr-ip/files/usr/libexec/pulzr/ip-accessory"
INIT="${ROOT_DIR}/feed/pulzr-ip/files/etc/init.d/pulzr-edge-ip"
command -v python3 >/dev/null 2>&1 || { echo "python3 is required (for the jsonfilter stub)" >&2; exit 2; }
SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT
STUBS="${SANDBOX}/bin"
mkdir -p "${STUBS}"
export SANDBOX

cat > "${STUBS}/pulzr-ports" <<'EOF'
#!/bin/sh
echo '{"ports":[{"name":"wan","uplink":{"iface":"wan"},"vlans":[{"vid":100,"uplink":{"iface":"wan_100"}}]},{"name":"lan1","uplink":null,"vlans":[]}]}'
EOF
cat > "${STUBS}/init" <<'EOF'
#!/bin/sh
echo "$*" >> "${SANDBOX}/init.log"
EOF
cat > "${STUBS}/ifstatus" <<'EOF'
#!/bin/sh
case "$1" in wan) echo '{"l3_device":"eth0"}' ;; wan_100) echo '{"l3_device":"eth0.100"}' ;; *) exit 1 ;; esac
EOF
printf '#!/bin/sh\nexit 1\n' > "${STUBS}/ip"
# The paths these scripts use: @.<a>.<b>, with [*] for each of a list.
cat > "${STUBS}/jsonfilter" <<'EOF'
#!/usr/bin/env python3
import json, sys
args = sys.argv[1:]
src = open(args[args.index('-i') + 1]) if '-i' in args else sys.stdin
try:
    doc = json.load(src)
except Exception:
    sys.exit(1)
found = False
for n, a in enumerate(args):
    if a != '-e':
        continue
    values = [doc]
    for part in args[n + 1][2:].split('.'):
        each = part.endswith('[*]')
        key = part[:-3] if each else part
        nxt = []
        for v in values:
            v = v.get(key) if isinstance(v, dict) else None
            nxt.extend(v if each and isinstance(v, list) else [] if each else [v])
        values = nxt
    for v in values:
        if v is not None:
            found = True
            print(v if isinstance(v, str) else json.dumps(v))
sys.exit(0 if found else 1)
EOF
chmod +x "${STUBS}"/*

export PATH="${STUBS}:${PATH}" PULZR_IP_ACCESSORIES="${SANDBOX}/etc/ip-accessories" \
       PULZR_IP_PROBE="${SANDBOX}/run/ip-probe" PULZR_PORTS="${STUBS}/pulzr-ports" PULZR_EDGE_IP_INIT="${STUBS}/init"

pass=0 fail=0
check() {
    local name="$1"; shift
    if "$@"; then pass=$((pass + 1)); echo "ok   ${name}"
    else fail=$((fail + 1)); echo "FAIL ${name}"; fi
}
refused() { ! out="$(sh "${TOOL}" "$@")" && case "${out}" in '{"error"'*) true ;; *) false ;; esac; }

check "a public address is refused" refused set 8.8.8.8 wan
check "a loopback address is refused" refused set 127.0.0.1 wan
check "a malformed address is refused" refused set 192.168.100.256 wan
check "the LAN is not an uplink" refused set 192.168.100.1 lan1
check "an interface name is checked" refused set 192.168.100.1 'wan;reboot'
check "a probe window is bounded" refused probe 192.168.100.1 wan 3600
check "pairs only" refused set 192.168.100.1
check "four at most" refused set 10.0.0.1 wan 10.0.0.2 wan 10.0.0.3 wan 10.0.0.4 wan 10.0.0.5 wan
check "nothing refused was kept" [ ! -s "${PULZR_IP_ACCESSORIES}" ]

out="$(sh "${TOOL}" set 192.168.100.1 wan 172.16.0.9 wan_100)"
check "set answers the list" [ "${out}" = '{"accessories":[{"address":"192.168.100.1","iface":"wan"},{"address":"172.16.0.9","iface":"wan_100"}],"probe":null}' ]
check "set starts the service again and reloads it" [ "$(cat "${SANDBOX}/init.log")" = "$(printf 'start\nreload')" ]
sh "${TOOL}" set 192.168.100.1 wan >/dev/null
check "set replaces the whole list" [ "$(cat "${PULZR_IP_ACCESSORIES}")" = "192.168.100.1 wan" ]

: > "${SANDBOX}/init.log"
out="$(sh "${TOOL}" probe 10.1.2.3 wan_100 10)"
check "a probe is listed with its end" python3 -c "import json,sys; p=json.loads(sys.argv[1])['probe']; assert p['address']=='10.1.2.3' and p['iface']=='wan_100'" "${out}"
check "a probe reloads" grep -qx reload "${SANDBOX}/init.log"

# The init's config, sourced with its gateway paths pointed here.
cat > "${SANDBOX}/edge-config" <<'EOF'
edge_common() { printf '[mqtt]\nhost = "x"\n'; }
edge_firmware() { :; }
EOF
sed -e "s#^\. /usr/libexec/pulzr/edge-config#. ${SANDBOX}/edge-config#" \
    -e "s#^CONFIG=.*#CONFIG=${SANDBOX}/ip.toml#" \
    -e "s#^WAN_LIST=.*#WAN_LIST=${PULZR_IP_ACCESSORIES}#" \
    -e "s#^WAN_PROBE=.*#WAN_PROBE=${PULZR_IP_PROBE}#" "${INIT}" > "${SANDBOX}/init.sh"
config() { ( . "${SANDBOX}/init.sh"; write_config ) && grep '^accessory' "${SANDBOX}/ip.toml"; }
check "each one bound to its uplink's device, the probe's too" [ "$(config)" = 'accessory = [{ address = "192.168.100.1", device = "eth0" }, { address = "10.1.2.3", device = "eth0.100" }]' ]
echo "10.1.2.3 wan_100 $(($(date +%s) - 1))" > "${PULZR_IP_PROBE}"
check "a probe's window over, its address is gone" [ "$(config)" = 'accessory = [{ address = "192.168.100.1", device = "eth0" }]' ]
sh "${TOOL}" set >/dev/null
check "nothing attached, nothing to serve" bash -c "! ( . '${SANDBOX}/init.sh'; write_config )"

echo "${pass} passed, ${fail} failed"
[ "${fail}" -eq 0 ]
