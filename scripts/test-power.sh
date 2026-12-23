#!/usr/bin/env bash
#
# pulzr-power, the power-fail input's handler, against a fake held publisher,
# a fake pulzr-reboot and a fake battery.
#
#   scripts/test-power.sh
#
# What it must do:
#   - push "lost" the moment the input fails, through the held publisher's
#     FIFO, before anything else, and say nothing more for a bounce;
#   - record power as the coming reboot's reason, and take it back, with how
#     long the power was out, when the power returns first;
#   - keep the losses it lived through, newest first;
#   - with no held publisher, send on a connection of its own, and never hang;
#   - with a battery, push "battery" with its charge;
#   - say nothing, and report null, on a board without the input or a unit
#     whose descriptor does not list it.

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
POWER="${ROOT_DIR}/feed/pulzr-base/files/usr/sbin/pulzr-power"
command -v python3 >/dev/null 2>&1 || { echo "python3 is required (for the jsonfilter stub)" >&2; exit 2; }

SANDBOX="$(mktemp -d)"
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "${SANDBOX}"' EXIT
STUBS="${SANDBOX}/bin"
mkdir -p "${STUBS}" "${SANDBOX}/mqtt"

pass=0
fail=0
expect() {
    if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok   $1"
    else fail=$((fail + 1)); echo "FAIL $1: expected '$2', got '$3'"; fi
}
j() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }

cat > "${STUBS}/jsonfilter" <<'EOF'
#!/usr/bin/env python3
# The paths pulzr-power asks: @ and @.<field>.
import json, sys
args = sys.argv[1:]
try:
    value = json.load(sys.stdin)
except Exception:
    sys.exit(1)
path = args[args.index('-e') + 1]
for part in path.lstrip('@').split('.')[1:]:
    if not isinstance(value, dict) or part not in value:
        sys.exit(1)
    value = value[part]
print(json.dumps(value) if isinstance(value, (dict, list)) else
      ('true' if value is True else 'false' if value is False else value))
EOF
printf '#!/bin/sh\nexit 0\n' > "${STUBS}/logger"
printf '#!/bin/sh\necho "$*" >> "%s/reboot.log"\n' "${SANDBOX}" > "${STUBS}/pulzr-reboot"
printf '#!/bin/sh\n[ "$1" = has ] && grep -qw "$2" "%s/caps"\n' "${SANDBOX}" > "${STUBS}/pulzr-hwdesc"
cat > "${STUBS}/uci" <<'EOF'
#!/bin/sh
case "$*" in
    *pulzr.mqtt.host) echo broker.example ;;
    *gateway_eui) echo ac1f09fffe2636ed ;;
esac
EOF
printf '#!/bin/sh\nwhile [ $# -gt 0 ]; do [ "$1" = -f ] && cat "$2" > "%s/oneshot"; shift; done\n' "${SANDBOX}" \
    > "${STUBS}/mosquitto_pub"
chmod +x "${STUBS}"/*
export PATH="${STUBS}:${PATH}"

export PULZR_BOARD_CONF="${SANDBOX}/board.conf" PULZR_POWER_STATE="${SANDBOX}/power.state" \
    PULZR_POWER_DIR="${SANDBOX}/power" PULZR_POWER_MQTT="${SANDBOX}/mqtt" \
    PULZR_REBOOT="${STUBS}/pulzr-reboot" PULZR_HWDESC="${STUBS}/pulzr-hwdesc" \
    PULZR_POWER_CONSOLE="${SANDBOX}/console"

board() { printf 'PULZR_POWER_FAIL="%s"\nPULZR_POWER_FAIL_CAP="%s"\nPULZR_POWER_BATTERY="%s"\n' "$1" "$2" "$3" > "${PULZR_BOARD_CONF}"; }
edge() { ACTION="$1" sh "${POWER}"; }

# ── which gateways ─────────────────────────────────────────────────────────

board "" "" ""
sh "${POWER}" enabled; expect "no input: not enabled" "1" "$?"
expect "no input: status is null" "null" "$(sh "${POWER}" status)"
board "button:BTN_7" "dying_gasp" ""
echo "hwwdg lbt" > "${SANDBOX}/caps"
sh "${POWER}" enabled; expect "a unit without the capability: not enabled" "1" "$?"
echo "dying_gasp solar_battery hwwdg lbt" > "${SANDBOX}/caps"
sh "${POWER}" enabled; expect "a unit with it: enabled" "0" "$?"

# ── the held publisher ─────────────────────────────────────────────────────

mkfifo "${SANDBOX}/mqtt/hold.fifo"
exec 5<>"${SANDBOX}/mqtt/hold.fifo"
echo "$$" > "${SANDBOX}/mqtt/hold.pid"
held() { local line; read -t "${1:-2}" -r line <&5 && echo "${line}"; }

edge pressed; expect "pressed exits 0, so procd schedules no timeout" "0" "$?"
line="$(held)"
expect "lost: a power push" "power" "$(echo "${line}" | j "d['push']")"
expect "lost: on the response topic's push shape" "push True" "$(echo "${line}" | j "d['id'], d['ok']")"
expect "lost: the input" "lost" "$(echo "${line}" | j "d['result']['input']")"
expect "lost: the reboot reason is power" "note power The input power failed." "$(head -n1 "${SANDBOX}/reboot.log")"
expect "lost: a line on the console" "1" "$(grep -c 'input power lost' "${SANDBOX}/console")"
expect "lost: status says so" "lost" "$(sh "${POWER}" status | j "d['input']")"

edge pressed
expect "a bounce while out says nothing more" "" "$(held 1)"

sleep 1
edge released
line="$(held)"
expect "restored: the input" "mains" "$(echo "${line}" | j "d['result']['input']")"
expect "restored: how long it was out" "True" "$(echo "${line}" | j "d['result']['outSeconds'] >= 1")"
expect "restored: the reason is taken back" "unnote power" "$(sed -n '$p' "${SANDBOX}/reboot.log")"
expect "restored: no longer out" "mains" "$(sh "${POWER}" status | j "d['input']")"
expect "restored: kept in the history" "restored" "$(sh "${POWER}" status | j "d['history'][0]['outcome']")"
edge released
expect "a release with nothing out says nothing" "" "$(held 1)"
expect "and writes nothing" "1" "$(sh "${POWER}" list | j "len(d)")"

for _ in 1 2 3 4 5 6 7 8 9 10 11; do edge pressed; edge released; held >/dev/null; held >/dev/null; done
expect "ten losses kept" "10" "$(sh "${POWER}" list | j "len(d)")"

# ── no held publisher ──────────────────────────────────────────────────────

rm -f "${SANDBOX}/mqtt/hold.pid"
start=$(date +%s)
edge pressed
expect "no publisher and no login: does not hang" "True" "$(python3 -c "print($(date +%s) - ${start} < 3)")"
edge released
mkdir -p "${SANDBOX}/mqtt/login"
: > "${SANDBOX}/mqtt/login/mosquitto_pub"
edge pressed
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "${SANDBOX}/oneshot" ] && break; sleep 0.2; done
expect "no publisher: a connection of its own" "lost" "$(j "d['result']['input']" < "${SANDBOX}/oneshot")"
edge released
echo "$$" > "${SANDBOX}/mqtt/hold.pid"
while held 1 >/dev/null; do :; done

# ── a battery ──────────────────────────────────────────────────────────────

printf '#!/bin/sh\necho '"'"'{"state":"ok","remainingPercent":82,"voltage":12.6,"readAgo":5}'"'"'\n' > "${STUBS}/battery"
chmod +x "${STUBS}/battery"
board "button:BTN_7" "" "${STUBS}/battery"
edge pressed
held >/dev/null
line="$(held 3)"
expect "on battery: pushed" "battery" "$(echo "${line}" | j "d['result']['input']")"
expect "with its charge" "82" "$(echo "${line}" | j "d['result']['battery']['remainingPercent']")"
expect "status: on battery" "battery" "$(sh "${POWER}" status | j "d['input']")"
expect "status: the battery" "12.6" "$(sh "${POWER}" status | j "d['battery']['voltage']")"
edge released
expect "back on mains" "mains" "$(held | j "d['result']['input']")"

echo
echo "${pass} passed, ${fail} failed"
[ "${fail}" -eq 0 ]
