#!/usr/bin/env bash
#
# pulzr-radio-watch against a fake log, procd and clock.
#
#   scripts/test-radio-watch.sh
#
# What has to hold: a radio silent for twice the longest gap it has learned is
# restarted, and not a minute before; a site with nothing learned waits six
# hours; each restart that hears nothing doubles the wait, and a frame resets
# it; the gap across a restart is not learned; a concentratord whose stats
# stop is restarted; the learned gap survives a reboot; a clock stepped back
# does not hide frames.

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WATCH="${ROOT_DIR}/feed/pulzr-lorawan/files/usr/sbin/pulzr-radio-watch"

command -v python3 >/dev/null 2>&1 || { echo "python3 is required (for the jsonfilter stub)" >&2; exit 2; }

SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT
STUBS="${SANDBOX}/bin"
mkdir -p "${STUBS}"

export PULZR_RADIO_WATCH_RUN="${SANDBOX}/run"
export PULZR_RADIO_WATCH_KEEP="${SANDBOX}/etc/radio-watch"
export PULZR_RADIO_WATCH_UPTIME="${SANDBOX}/uptime"
export PULZR_RADIO_WATCH_RESTART="${STUBS}/restart-lora"
LOG="${SANDBOX}/log"
SAID="${SANDBOX}/said"
PID_FILE="${SANDBOX}/pid"
: > "${LOG}"; : > "${SAID}"

cat > "${STUBS}/logread" <<EOF
#!/bin/sh
cat "${LOG}"
EOF
cat > "${STUBS}/logger" <<EOF
#!/bin/sh
while [ "\$#" -gt 1 ]; do shift; done
echo "\$1" >> "${SAID}"
EOF
cat > "${STUBS}/restart-lora" <<EOF
#!/bin/sh
echo restarted >> "${SANDBOX}/restarted"
EOF
# BusyBox has setsid; a build host may not.
command -v setsid >/dev/null 2>&1 || printf '#!/bin/sh\nexec "$@"\n' > "${STUBS}/setsid"
cat > "${STUBS}/uci" <<'EOF'
#!/bin/sh
echo 1
EOF
cat > "${STUBS}/ubus" <<EOF
#!/bin/sh
p="\$(cat "${PID_FILE}" 2>/dev/null)"
[ -n "\${p}" ] || { echo '{}'; exit 0; }
printf '{"pulzr-packet-forwarder":{"instances":{"concentratord0":{"pid":%s}}}}\n' "\${p}"
EOF
cat > "${STUBS}/jsonfilter" <<'EOF'
#!/usr/bin/env python3
import json, re, sys
doc = json.load(sys.stdin)
expr = sys.argv[sys.argv.index('-e') + 1]
cur = doc
for key in re.findall(r"\['([^']*)'\]|\.([A-Za-z_]+)", expr):
    k = key[0] or key[1]
    if not isinstance(cur, dict) or k not in cur:
        sys.exit(1)
    cur = cur[k]
print(cur)
EOF
chmod +x "${STUBS}"/*
export PATH="${STUBS}:${PATH}"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $*" >&2; }
expect_eq() { # expect_eq <name> <want> <got>
    if [ "$2" = "$3" ]; then ok; else bad "$1: want '$2', got '$3'"; fi
}

stamp=1798150000
# stats <pid> <rx>: one stats line, a second after the last
stats() {
    stamp=$((stamp + 1))
    printf 'Thu Dec 24 22:20:21 2026 [%s.119] user.info chirpstack-concentratord-sx1302[%s]: Publishing stats event, rx_received: %s, rx_received_ok: %s, tx_received: 0, tx_emitted: 0\n' \
        "${stamp}" "$1" "$2" "$2" >> "${LOG}"
}
at() { echo "$1.42 100.00" > "${PULZR_RADIO_WATCH_UPTIME}"; "${WATCH}" once; }
restarts() { grep -c 'restarting LoRa' "${SAID}"; }

# ── the wait ──
expect_eq "nothing learned" 21600 "$("${WATCH}" limit 0 0)"
expect_eq "hourly sensor" 7200 "$("${WATCH}" limit 3600 0)"
expect_eq "busy site floor" 1800 "$("${WATCH}" limit 60 0)"
expect_eq "capped at six hours" 21600 "$("${WATCH}" limit 20000 0)"
expect_eq "one restart doubles" 14400 "$("${WATCH}" limit 3600 1)"
expect_eq "doubling stops at a day" 86400 "$("${WATCH}" limit 3600 6)"

# ── an hourly sensor ──
echo 100 > "${PID_FILE}"
stats 100 1; at 1000
stats 100 0; at 1060
stats 100 1; at 4600
expect_eq "gap learned" 3600 "$(sed -n 's/^gaps="\(.*\)"$/\1/p' "${PULZR_RADIO_WATCH_RUN}/slot0")"
expect_eq "gap kept on flash" "slot0 3600" "$(cat "${PULZR_RADIO_WATCH_KEEP}")"
stats 100 0; at 11799
expect_eq "no restart a second early" 0 "$(restarts)"
stats 100 0; at 11800
expect_eq "restart at twice the gap" 1 "$(restarts)"
grep -q 'heard nothing for 120 min (the longest quiet here was 60 min)' "${SAID}" && ok || bad "reason: $(tail -n1 "${SAID}")"
sleep 1
expect_eq "the stack restarted" 1 "$(grep -c restarted "${SANDBOX}/restarted" 2>/dev/null)"

# The restart heard nothing: the next wait is doubled, counted from the
# new process.
echo 200 > "${PID_FILE}"
stats 200 0; at 11860
stats 200 0; at 26259
expect_eq "doubled wait not over" 1 "$(restarts)"
stats 200 0; at 26260
expect_eq "restart after the doubled wait" 2 "$(restarts)"

# A frame resets the doubling, and the gap since the restart is not learned.
echo 300 > "${PID_FILE}"
stats 300 0; at 26300
stats 300 1; at 30000
expect_eq "restarts reset" "restarts=0" "$(grep '^restarts=' "${PULZR_RADIO_WATCH_RUN}/slot0")"
expect_eq "gap across a restart not learned" 3600 "$(sed -n 's/^gaps="\(.*\)"$/\1/p' "${PULZR_RADIO_WATCH_RUN}/slot0")"
expect_eq "status" '[{"slot":0,"pid":300,"quietSeconds":0,"allowedSeconds":7200,"longestGapSeconds":3600,"restarts":0}]' \
    "$(echo "30000.0 1" > "${PULZR_RADIO_WATCH_UPTIME}"; "${WATCH}" status)"

# ── stats stop: the process runs on and logs nothing ──
before="$(restarts)"
at 30299
expect_eq "no stall restart before five minutes" "${before}" "$(restarts)"
at 30300
expect_eq "stall restarted" $((before + 1)) "$(restarts)"
grep -q 'no stats from concentratord for 300 s' "${SAID}" && ok || bad "stall reason: $(tail -n1 "${SAID}")"
# The same process, still silent: the next stall restart waits twice as long.
at 30599
expect_eq "second stall waits longer" $((before + 1)) "$(restarts)"
at 30600
expect_eq "second stall restarted" $((before + 2)) "$(restarts)"

# ── a reboot: the run state is gone, the learned gap is not ──
rm -rf "${PULZR_RADIO_WATCH_RUN}"
: > "${LOG}"; : > "${SAID}"
echo 400 > "${PID_FILE}"
stats 400 0; at 120
stats 400 0; at 7319
expect_eq "deaf from boot: not yet" 0 "$(restarts)"
stats 400 0; at 7320
expect_eq "deaf from boot: judged by the kept gap" 1 "$(restarts)"

# ── the clock steps back: lines with lower stamps still count ──
rm -rf "${PULZR_RADIO_WATCH_RUN}"
: > "${LOG}"; : > "${SAID}"
echo 500 > "${PID_FILE}"
stats 500 1; at 100
stamp=1000
: > "${LOG}"
stats 500 1; at 3700
expect_eq "frame after a clock step counted" "heard=3700" "$(grep '^heard=' "${PULZR_RADIO_WATCH_RUN}/slot0")"

# ── no concentratord: nothing to judge ──
rm -f "${PID_FILE}"
: > "${SAID}"
at 99999
expect_eq "no process, no restart" 0 "$(restarts)"

# ── nothing ever heard: six hours, then a restart that says so ──
rm -rf "${PULZR_RADIO_WATCH_RUN}" "${PULZR_RADIO_WATCH_KEEP}"
: > "${LOG}"; : > "${SAID}"
echo 600 > "${PID_FILE}"
stats 600 0; at 100
stats 600 0; at 21699
expect_eq "empty site: not yet" 0 "$(restarts)"
stats 600 0; at 21700
expect_eq "empty site: six hours" 1 "$(restarts)"
grep -q 'heard nothing for 360 min (nothing heard here yet to learn from)' "${SAID}" && ok || bad "empty reason: $(tail -n1 "${SAID}")"

echo "${pass} passed, ${fail} failed"
[ "${fail}" -eq 0 ]
