#!/usr/bin/env bash
#
# pulzr-ble's watch: a USB Bluetooth dongle that never comes up is
# re-probed, its port reset, its power cut (every port of the hub where the
# hub's power is one gang), and then said failed, by its port, for
# pulzr-probe; one that comes up is said up. Against a fake sysfs, with sleep
# counting the loop's turns.
#
#   scripts/test-ble-watch.sh

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BLE="${ROOT_DIR}/feed/pulzr-ble/files/usr/sbin/pulzr-ble"

FAIL=0
check() {
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2], got [$3]"; FAIL=1; fi
}

# One watch until sleep has been called $2 times, in a fresh sandbox. $1 is
# what is set up first: `up` (pulzr-edge-ble has the controller), `failed`
# (a previous run said so and re-probed it), or nothing.
watch_run() {
    rm -f "${S:-/nonexistent}/turns"
    # `again`: the next run in the same sandbox, as procd's respawn.
    [ "$1" = again ] || {
    S="$(mktemp -d)"
    mkdir -p "${S}/bin" "${S}/state/ble" "${S}/marks" \
        "${S}/usb/1-1.2/1-1.2:1.0/bluetooth/hci0" "${S}/class" "${S}/usb/1-1:1.0"
    echo 1 > "${S}/usb/1-1.2/authorized"
    echo 2357 > "${S}/usb/1-1.2/idVendor"
    echo 4 > "${S}/usb/1-1.2/devnum"
    for n in 1 2 3 4 5; do mkdir -p "${S}/usb/1-1:1.0/1-1-port${n}"; echo 0 > "${S}/usb/1-1:1.0/1-1-port${n}/disable"; done
    ln -s "${S}/usb/1-1:1.0/1-1-port2" "${S}/usb/1-1.2/port"
    ln -s ../.. "${S}/usb/1-1.2/1-1.2:1.0/bluetooth/hci0/device"
    ln -s "${S}/usb/1-1.2/1-1.2:1.0/bluetooth/hci0" "${S}/class/hci0"
    case "$1" in
        up) touch "${S}/state/ble/up" ;;
        failed) echo failed > "${S}/marks/usb-1-1.2"; echo 3 > "${S}/marks/usb-1-1.2.step" ;;
        step1) echo 1 > "${S}/marks/usb-1-1.2.step" ;;
        replug)
            # Failed for a while (100 s), then plugged in again at the 20th
            # turn (the hotplug clears the marks, the device has a new
            # number).
            echo failed > "${S}/marks/usb-1-1.2"; echo 3 > "${S}/marks/usb-1-1.2.step"
            printf 'rm -f "%s"/marks/usb-1-1.2 "%s"/marks/usb-1-1.2.step; echo 6 > "%s"/usb/1-1.2/devnum\n' \
                "${S}" "${S}" "${S}" > "${S}/at-20"
            ;;
        gone)
            # Up, then pulled out at the 5th turn.
            touch "${S}/state/ble/up"
            echo "rm -f '${S}/usb/1-1.2/devnum'" > "${S}/at-5" ;;
    esac
    # pulzr-lock says what the hub's power is ($3: shared, port or none);
    # each port write is logged, so the off-then-on order can be checked.
    printf '#!/bin/sh\necho "{}"\n' > "${S}/bin/pulzr-lock"
    # Other devices on the hub ($4, N=reason: what pulzr-lock says port 1-1.N
    # carries, empty for a plain device such as another radio).
    for o in ${4:-}; do
        mkdir -p "${S}/usb/1-1.${o%%=*}"
        ln -s "${S}/usb/1-1.${o%%=*}" "${S}/usb/1-1:1.0/1-1-port${o%%=*}/device"
        echo "${o#*=}" > "${S}/reason-1-1.${o%%=*}"
    done
    cat > "${S}/bin/jsonfilter" <<'EOF'
#!/bin/sh
case "$*" in
    *.power*) echo "${POWER}" ;;
    *) p="$*"; p="${p#*port=\'}"; cat "${S}/reason-${p%%\'*}" 2>/dev/null ;;
esac
EOF
    echo "${3:-shared}" > "${S}/power"
    }
    /bin/sleep 300 &
    PID=$!
    disown "${PID}"
    cat > "${S}/bin/sleep" <<EOF
#!/bin/sh
n=\$(( \$(cat "${S}/turns" 2>/dev/null || echo 0) + 1 ))
echo "\${n}" > "${S}/turns"
[ -f "${S}/at-\${n}" ] && . "${S}/at-\${n}"
[ "\${n}" -ge $2 ] && kill ${PID} 2>/dev/null
exit 0
EOF
    printf '#!/bin/sh\necho "$*" >> "%s/radios"\n' "${S}" > "${S}/bin/pulzr-radios"
    chmod +x "${S}/bin/"*
    # The function alone: the script sources the board's config at the top.
    PATH="${S}/bin:${PATH}" S="${S}" POWER="$(cat "${S}/power")" sh -c '
        log() { echo "$*" >> "${S}/log"; }
        kill() { [ "$1" = -0 ] || echo "$*" >> "${S}/killed"; command kill "$@"; }
        edge_state_dir() { echo "${S}/state"; }
        EDGE_BT_CLASS="${S}/class" PULZR_BLE_MARKS="${S}/marks"
        eval "$(awk "/^MARKS=/ || /^watch\\(\\) \\{/ || /^recover\\(\\) \\{/ || /^port_off\\(\\) \\{/ { on = 1 } on { print } /^}/ { on = 0 }" "$1")"
        watch hci0 "$2"
    ' sh "${BLE}" "${PID}"
    kill "${PID}" 2>/dev/null
}

said() { cat "${S}/marks/usb-1-1.2" 2>/dev/null; }
step() { cat "${S}/marks/usb-1-1.2.step" 2>/dev/null || echo none; }
scans() { cat "${S}/radios" 2>/dev/null | wc -l | tr -d ' '; }
logged() { cat "${S}/log" 2>/dev/null | grep -c "$1"; }
ports_on() { cat "${S}"/usb/1-1:1.0/1-1-port*/disable | tr -d '\n'; }

# Never up, on a hub whose power is one gang: re-probed, its port reset,
# every port of the hub off and on, then failed. 18 turns of 5 s between
# steps, and pulzr-edge-ble restarted after each, as the next run goes on.
watch_run "" 40 shared "1=eth0"; for n in 1 2 3; do watch_run again 40; done
check "never up: failed" failed "$(said)"
check "never up: all three steps" 3 "$(step)"
check "never up: re-probed" 1 "$(logged 're-probing its USB device 1-1.2')"
check "never up: port reset" 1 "$(logged 'resetting USB port 1-1.2')"
check "never up: the hub power-cycled" 1 "$(logged 'power-cycling every port of its hub')"
check "never up: replug asked once" 1 "$(logged 'replug it')"
check "never up: every port back on" 00000 "$(ports_on)"
check "never up: authorized again after" 1 "$(cat "${S}/usb/1-1.2/authorized")"
check "never up: nothing left marked resetting" no "$([ -e "${S}/marks/usb-1-1.2.resetting" ] && echo yes || echo no)"
check "never up: one scan, at failed" 1 "$(scans)"
check "never up: restarted after each step" 3 "$(grep -c . "${S}/killed")"
rm -rf "${S}"

# Another radio on the gang (Bench Pi 3's Zigbee dongle on 1-1.4) goes off
# with it, as the Ethernet does: all three steps.
watch_run "" 40 shared "1=eth0 4="; for n in 1 2 3; do watch_run again 40; done
check "beside a radio: all three steps" 3 "$(step)"
check "beside a radio: port reset" 1 "$(logged 'resetting USB port 1-1.2')"
rm -rf "${S}"

# A modem on the gang (cellular may be the only uplink): re-probed only,
# then failed, and no port's power touched.
watch_run "" 40 shared "1=eth0 3=modem"; for n in 1 2 3; do watch_run again 40; done
check "beside a modem: failed" failed "$(said)"
check "beside a modem: re-probed" 1 "$(logged 're-probing')"
check "beside a modem: says why" 1 "$(logged 'shared with the modem on USB 1-1.3')"
check "beside a modem: no reset or power cycle" 0 "$(logged 'resetting\|power-cycling')"
check "beside a modem: replug asked once" 1 "$(logged 'replug it')"
rm -rf "${S}"

# A hub that switches power per port: only the dongle's port is cycled.
watch_run "" 40 port; for n in 1 2 3; do watch_run again 40; done
check "per-port hub: failed" failed "$(said)"
check "per-port hub: its own port cycled" 1 "$(logged 'power-cycling USB port 1-1.2')"
check "per-port hub: not the whole hub" 0 "$(logged 'every port of its hub')"
rm -rf "${S}"

# A hub that cannot switch power: no power cycle, failed after the reset.
watch_run "" 40 none; for n in 1 2 3; do watch_run again 40; done
check "no power switching: failed" failed "$(said)"
check "no power switching: no power cycle" 0 "$(logged 'power-cycling')"
rm -rf "${S}"

# Up from the start: said up, no step taken; stopped, no longer in use.
watch_run up 30
check "up: no step" none "$(step)"
check "up: a scan at up and one at the stop" 2 "$(scans)"
check "up: stopped, not marked in use" "" "$(said)"
rm -rf "${S}"

# Failed before this run (a respawn): stays failed, no step again.
watch_run failed 60
check "respawn: still failed" failed "$(said)"
check "respawn: no step" 0 "$(logged 're-probing\|resetting\|power-cycling')"
check "respawn: nothing new to tell" 0 "$(scans)"
rm -rf "${S}"

# A respawn after the re-probe goes on with the port reset, not again from 1.
watch_run step1 30
check "resumed: port reset next" 1 "$(logged 'resetting USB port')"
check "resumed: not re-probed again" 0 "$(logged 're-probing')"
rm -rf "${S}"

# Replugged (turn 20: new device number): pulzr-edge-ble restarted at once,
# no step; the next run's watch gives it its own 90 s.
watch_run replug 36
check "replug: no step" 0 "$(logged 're-probing\|resetting\|power-cycling')"
check "replug: pulzr-edge-ble restarted" 1 "$(logged 'restarting pulzr-edge-ble')"
check "replug: at once" 20 "$(cat "${S}/turns")"
rm -rf "${S}"

# Pulled out while up: restarted at once, and no longer marked in use.
watch_run gone 30
check "pulled out: pulzr-edge-ble restarted" 1 "$(logged 'restarting pulzr-edge-ble')"
check "pulled out: at once" 5 "$(cat "${S}/turns")"
check "pulled out: not marked in use" "" "$(said)"
check "pulled out: a scan at up and one at the stop" 2 "$(scans)"
rm -rf "${S}"

# Bluetooth on and no dongle: procd runs it every 10 s, said once; said again
# after a controller has come and gone.
S="$(mktemp -d)"
for ctl in "" "" hci0 "" ""; do
    S="${S}" CTL="${ctl}" sh -c '
        log() { echo "$*" >> "${S}/log"; }
        edge_ble_controller() { echo "${CTL}"; }
        MARKS="${S}/marks"
        eval "$(awk "/^attach\\(\\) \\{/ { on = 1 } on { print } /^}/ { on = 0 }" "$1")"
        attach
    ' sh "${BLE}"
done
check "no controller: said once each time it goes" 2 "$(logged 'no Bluetooth controller')"
rm -rf "${S}"

# An accessory's update holds Bluetooth: pulzr-edge-ble stopped (only if it
# runs), started again on resume with the radios scanned, and nothing scanned
# by pulzr-radios meanwhile. A hold nobody resumes ends on its own; a resumed
# one's timer does nothing. `sleep` waits for ${S}/wake: the 5 minutes.
hold_run() {
    S="${S}" RUNS="$2" sh -c '
        log() { echo "$*" >> "${S}/log"; }
        PULZR_BLE_MARKS="${S}/marks" PULZR_BLE_INIT="${S}/bin/init"
        eval "$(awk "/^MARKS=/ { print } /^BLE_INIT=/ || /^HOLD=/ { print } /^hold\\(\\) \\{/ || /^resume\\(\\) \\{/ { on = 1 } on { print } /^}/ { on = 0 }" "$1")"
        $2
    ' sh "$1" "$3"
}
S="$(mktemp -d)"; mkdir -p "${S}/bin"
printf '#!/bin/sh\necho "$*" >> "%s/init"\n[ "$1" != running ] || [ "${RUNS}" = 1 ]\n' "${S}" > "${S}/bin/init"
printf '#!/bin/sh\nexit 1\n' > "${S}/bin/pidof"
printf '#!/bin/sh\nwhile [ ! -e "%s/wake" ]; do /bin/sleep 0.1; done\n' "${S}" > "${S}/bin/sleep"
printf '#!/bin/sh\necho "$*" >> "%s/radios"\n' "${S}" > "${S}/bin/pulzr-radios"
chmod +x "${S}/bin/"*
export PATH="${S}/bin:${PATH}"
hold_run "${BLE}" 1 hold
check "hold: stopped" "running stop" "$(tr '\n' ' ' < "${S}/init" | sed 's/ $//')"
check "hold: marked" yes "$([ -e "${S}/marks/hold" ] && echo yes || echo no)"
PULZR_BLE_MARKS="${S}/marks" PULZR_PROBE_RUN="${S}/probe" sh -c '
    eval "$(awk "/^BLE_HOLD=/ { print } /^scan\\(\\) \\{/ { on = 1 } on { print } /^}/ { on = 0 }" "$1")"
    mdns() { echo mdns >> "${PULZR_BLE_MARKS}/../scanned"; }
    scan' sh "${ROOT_DIR}/feed/pulzr-probe/files/usr/sbin/pulzr-radios"
check "hold: pulzr-radios scans nothing" no "$([ -e "${S}/scanned" ] && echo yes || echo no)"
hold_run "${BLE}" 0 resume
check "resume: started" "running stop start" "$(tr '\n' ' ' < "${S}/init" | sed 's/ $//')"
check "resume: radios scanned" scan "$(cat "${S}/radios")"
check "resume: unmarked" no "$([ -e "${S}/marks/hold" ] && echo yes || echo no)"
touch "${S}/wake"; /bin/sleep 0.5
check "resumed: its timer does nothing" 3 "$(grep -c . "${S}/init")"
rm -f "${S}/init" "${S}/wake"
hold_run "${BLE}" 0 hold
check "hold, not running: not stopped" running "$(cat "${S}/init")"
touch "${S}/wake"; /bin/sleep 0.5
check "hold never resumed: ends on its own" "running start" "$(tr '\n' ' ' < "${S}/init" | sed 's/ $//')"
check "hold never resumed: unmarked" no "$([ -e "${S}/marks/hold" ] && echo yes || echo no)"
rm -rf "${S}"
exit "${FAIL}"
