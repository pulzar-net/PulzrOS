#!/usr/bin/env bash
#
# pulzr-ble's watch: a USB Bluetooth dongle that never comes up is re-probed
# once and then said failed, by its port, for pulzr-probe; one that comes up
# is said up. Against a fake sysfs, with sleep counting the loop's turns.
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
    S="$(mktemp -d)"
    mkdir -p "${S}/bin" "${S}/state/ble" "${S}/marks" \
        "${S}/usb/1-1.2/1-1.2:1.0/bluetooth/hci0" "${S}/class"
    echo 1 > "${S}/usb/1-1.2/authorized"
    ln -s ../.. "${S}/usb/1-1.2/1-1.2:1.0/bluetooth/hci0/device"
    ln -s "${S}/usb/1-1.2/1-1.2:1.0/bluetooth/hci0" "${S}/class/hci0"
    case "$1" in
        up) touch "${S}/state/ble/up" ;;
        failed) echo failed > "${S}/marks/usb-1-1.2"; touch "${S}/marks/usb-1-1.2.reprobed" ;;
    esac
    /bin/sleep 300 &
    PID=$!
    disown "${PID}"
    cat > "${S}/bin/sleep" <<EOF
#!/bin/sh
n=\$(( \$(cat "${S}/turns" 2>/dev/null || echo 0) + 1 ))
echo "\${n}" > "${S}/turns"
[ "\${n}" -ge $2 ] && kill ${PID} 2>/dev/null
exit 0
EOF
    printf '#!/bin/sh\necho "$*" >> "%s/radios"\n' "${S}" > "${S}/bin/pulzr-radios"
    chmod +x "${S}/bin/"*
    # The function alone: the script sources the board's config at the top.
    PATH="${S}/bin:${PATH}" S="${S}" sh -c '
        log() { echo "$*" >> "${S}/log"; }
        edge_state_dir() { echo "${S}/state"; }
        EDGE_BT_CLASS="${S}/class" PULZR_BLE_MARKS="${S}/marks"
        eval "$(awk "/^MARKS=/ || /^watch\\(\\) \\{/ { on = 1 } on { print } /^}/ { on = 0 }" "$1")"
        watch hci0 "$2"
    ' sh "${BLE}" "${PID}"
    kill "${PID}" 2>/dev/null
}

said() { cat "${S}/marks/usb-1-1.2" 2>/dev/null; }
reprobed() { [ -e "${S}/marks/usb-1-1.2.reprobed" ] && echo yes || echo no; }
scans() { cat "${S}/radios" 2>/dev/null | wc -l | tr -d ' '; }
logged() { cat "${S}/log" 2>/dev/null | grep -c "$1"; }

# Never up: 18 turns of 5 s to the re-probe, 18 more to failed.
watch_run "" 60
check "never up: failed" failed "$(said)"
check "never up: re-probed once" yes "$(reprobed)"
check "never up: one re-probe in the log" 1 "$(logged 're-probing its USB device 1-1.2')"
check "never up: authorized again after" 1 "$(cat "${S}/usb/1-1.2/authorized")"
check "never up: one scan, at failed" 1 "$(scans)"
rm -rf "${S}"

# Up from the start: said up, nothing re-probed.
watch_run up 30
check "up: up" up "$(said)"
check "up: not re-probed" no "$(reprobed)"
check "up: one scan" 1 "$(scans)"
rm -rf "${S}"

# Failed before this run (a respawn): stays failed, no second re-probe.
watch_run failed 60
check "respawn: still failed" failed "$(said)"
check "respawn: no re-probe" 0 "$(logged 're-probing')"
check "respawn: nothing new to tell" 0 "$(scans)"
rm -rf "${S}"

exit "${FAIL}"
