#!/usr/bin/env bash
#
# Drive pulzr-cellular-watchdog through a dead link, a stranded one, a live
# one and the cases that must leave it alone, against stubs.
#
#   scripts/test-cellular-watchdog.sh
#
# Its mistakes are a gateway that never recovers or one that reboots for no
# reason, and neither shows on a bench in less than a day. The stub `sleep`
# is the clock: each `sleep 60` is one look, it moves the receive counter the
# way the case needs, and it ends the run by killing the watchdog after N.
# netifd's and ModemManager's state live in files, so ifup and a modem reset
# can change them the way the real ones would.

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WATCHDOG="${ROOT_DIR}/feed/pulzr-cellular/files/usr/sbin/pulzr-cellular-watchdog"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT
STUBS="${SANDBOX}/bin"
mkdir -p "${STUBS}" "${SANDBOX}/net/wwan0/statistics"
RX="${SANDBOX}/net/wwan0/statistics/rx_bytes"
ACTIONS="${SANDBOX}/actions"

stub() { printf '#!/bin/sh\n%s\n' "$2" > "${STUBS}/$1"; chmod +x "${STUBS}/$1"; }

# Only the loop's own sleep is a look; the modem-detect follow-up and the
# buffer flush sleep for nothing.
# mmcli's wait is real time, a little of it: an instant one would call a
# slow stub hung.
stub sleep '[ "$1" = 1 ] && exec /bin/sleep 0.05
[ "$1" = 60 ] || exit 0
n=$(( $(cat "$SANDBOX/ticks") + 1 )); echo $n > "$SANDBOX/ticks"
[ "$RX_MODE" = grow ] && echo $(( n * 100 )) > "$RX"
[ $n -ge "$TICKS" ] && kill $PPID; exit 0'
stub uci 'case "$3" in pulzr.cellular.modem_present) echo 1 ;; network.wwan.disabled) echo "$DISABLED" ;; esac'
stub pulzr-backhaul-check 'case "$1" in
  --tunnel) echo "$TUNNEL" ;;
  --cellular) exit "$CELL_PROBE" ;;
  *) exit 1 ;;
esac'
stub ifstatus 'printf "{\"up\":%s,\"pending\":%s,\"l3_device\":\"wwan0\",\"errors\":[{\"code\":\"X\"}]}" \
  "$(cat "$SANDBOX/up")" "$(cat "$SANDBOX/pending")"'
stub jsonfilter 'key="${2#@.}"; case "$key" in errors*) key=code ;; esac
sed -n "s/.*\"$key\":\"\{0,1\}\([^\",}]*\).*/\1/p"'
stub logger 'exit 0'
# With IFUP_FIXES the bearer comes up; without it netifd fails again.
stub ifup 'echo "ifup $*" >> "$ACTIONS"
[ -n "$IFUP_FIXES" ] && { echo connected > "$SANDBOX/mm"; echo true > "$SANDBOX/up"; }; exit 0'
# A reset recreates the device, so its counter starts over, and the modem
# comes back as RESET_TO when the case says how it does. With MMCLI_RESET_FAILS
# the modem no longer answers AT, and only its reset line does that.
stub mmcli 'case "$*" in
  *--output-keyvalue*) [ -n "$MM_HANG" ] && exec /bin/sleep 30; echo "modem.generic.state : $(cat "$SANDBOX/mm")" ;;
  *--reset*) echo "mmcli $*" >> "$ACTIONS"; [ -n "$MMCLI_RESET_FAILS" ] && exit 1
             echo 10 > "$RX"
             [ -n "$RESET_TO" ] && { echo "$RESET_TO" > "$SANDBOX/mm"; echo false > "$SANDBOX/up"; } ;;
esac; exit 0'
stub pulzr-hwline 'echo "hwline $*" >> "$ACTIONS"; echo 10 > "$RX"
[ -n "$RESET_TO" ] && { echo "$RESET_TO" > "$SANDBOX/mm"; echo false > "$SANDBOX/up"; }; exit 0'
stub reboot 'echo reboot >> "$ACTIONS"'
# The modem's parking, in a file. `usb` is its USB device number: with
# USB_FLAP it is a new one every time it is asked, a modem dropping off and
# coming back.
stub pulzr-modem-park 'P="$SANDBOX/parked"
case "$1" in
  off|rest) [ "$(cat "$P" 2>/dev/null)" = "$1" ] || { echo "$1" > "$P"; echo "park $1" >> "$ACTIONS"; } ;;
  unpark) rm -f "$P"; echo unpark >> "$ACTIONS" ;;
  sync) if [ "$DISABLED" = 1 ]; then [ "$(cat "$P" 2>/dev/null)" = off ] || { echo off > "$P"; echo "park off" >> "$ACTIONS"; }
        elif [ "$(cat "$P" 2>/dev/null)" = off ]; then rm -f "$P"; echo unpark >> "$ACTIONS"; fi ;;
  status) cat "$P" 2>/dev/null ;;
  usb) n=$(cat "$SANDBOX/devnum"); [ -n "$USB_FLAP" ] && { n=$((n + 1)); echo $n > "$SANDBOX/devnum"; }; echo $n ;;
esac; exit 0'

fail=0
# run NAME TICKS RX TUNNEL PROBE UPTIME UP MODEM RESET_TO IFUP_FIXES DISABLED WANT
run() {
  local name="$1" ticks="$2" rx_mode="$3" tunnel="$4" cell_probe="$5" uptime="$6"
  echo 0 > "${SANDBOX}/ticks"; echo 5000 > "${RX}"; : > "${ACTIONS}"
  echo 7 > "${SANDBOX}/devnum"; rm -f "${SANDBOX}/parked"
  echo "${uptime}.00 0.00" > "${SANDBOX}/uptime"
  echo "$7" > "${SANDBOX}/up"; echo false > "${SANDBOX}/pending"; echo "$8" > "${SANDBOX}/mm"
  # Backgrounded and waited on, so bash does not announce the stub's kill.
  SANDBOX="${SANDBOX}" RX="${RX}" ACTIONS="${ACTIONS}" TICKS="${ticks}" RX_MODE="${rx_mode}" \
    TUNNEL="${tunnel}" CELL_PROBE="${cell_probe}" RESET_TO="$9" IFUP_FIXES="${10}" \
    DISABLED="${11}" \
    PULZR_SYS_NET="${SANDBOX}/net" PULZR_UPTIME_FILE="${SANDBOX}/uptime" PULZR_RUN_DIR="${SANDBOX}/run" \
    PATH="${STUBS}:${PATH}" sh "${WATCHDOG}" 2>/dev/null &
  wait $! 2>/dev/null
  local got; got="$(paste -sd, "${ACTIONS}")"
  if [ "${got}" = "${12}" ]; then
    echo "ok    ${name}"
  else
    echo "FAIL  ${name}: want [${12}] got [${got}]"; fail=1
  fi
}

R="mmcli -m any --reset"
I="ifup wwan"

# A link netifd and the modem call fine, judged by its traffic.
#   name                                 ticks rx   tunnel  probe uptime up    modem      reset_to fixes off want
run "dead link climbs to a reboot"       16    flat waiting 1     25200  true  connected  ""       ""    0   "$I,$R,reboot"
run "young gateway restarts the ladder"  21    flat waiting 1     3600   true  connected  ""       ""    0   "$I,$R,$I"
run "traffic flowing is left alone"      30    grow waiting 1     25200  true  connected  ""       ""    0   ""
run "idle but reachable is left alone"   30    flat waiting 0     25200  true  connected  ""       ""    0   ""
run "wired tunnel up is not judged"      30    flat up      1     25200  true  connected  ""       ""    0   ""

# A link netifd or the modem has given up on.
run "blocked wwan, modem registered"     10    grow waiting 1     25200  false registered ""       1     0   "$I"
run "up with no bearer"                  10    grow waiting 1     25200  true  registered ""       1     0   "$I"
run "SIM written off: reset, then up"    12    grow waiting 1     25200  false searching  disabled 1     0   "$R,$I"
MMCLI_RESET_FAILS=1 \
run "no AT: reset by its line, then up"  12    grow waiting 1     25200  false searching  disabled 1     0   "$R,hwline modem-reset pulse 1,$I"
run "refused for good backs off, reboots" 32   flat waiting 1     25200  false searching  disabled ""    0   "$R,$I,$I,$I,$I,$I,reboot"
run "refused, young: no reboot"          32    flat waiting 1     3600   false searching  disabled ""    0   "$R,$I,$I,$I,$I,$I"
run "refused behind a wired tunnel"      32    flat up      1     25200  false searching  disabled ""    0   "$R,$I,$I,$I,$I,$I"
run "cellular off in the console"        30    flat waiting 1     25200  false searching  disabled ""    1   "park off"

# A modem that keeps failing is parked, not probed harder.
MM_HANG=1 \
run "ModemManager hung twice: parked"    6     grow waiting 1     25200  true  connected  ""       ""    0   "park rest"
MM_HANG=1 \
run "hung again after a park: longer"    25    grow waiting 1     25200  true  connected  ""       ""    0   "park rest,unpark,park rest"
USB_FLAP=1 \
run "dropping off USB: parked for good"  30    grow waiting 1     25200  true  connected  ""       ""    0   "park rest"

# pulzr-modem-park against a sysfs of files: which hub port it disables.
PARK="${ROOT_DIR}/feed/pulzr-cellular/files/usr/sbin/pulzr-modem-park"
U="${SANDBOX}/usb"
park_case() {   # name device class port-file want-after-off
  rm -rf "${U}" "${SANDBOX}/park-state"; mkdir -p "${U}/$2" "$(dirname "${U}/$4")"
  echo "$3" > "${U}/$2/bDeviceClass"; echo 0 > "${U}/$4"
  local path="/sys/devices/platform/usb/$2"
  PS="${SANDBOX}/park-state" PATH_STUB="${path}"
  PULZR_MODEM_PARK_STATE="${SANDBOX}/park-state" PULZR_USB_DEVICES="${U}" PULZR_MM_INIT=/nonexistent \
    WWAN_DEVICE="${path}" PATH="${SANDBOX}/parkbin:${PATH}" sh "${PARK}" off
  local got; got="$(cat "${U}/$4")/$(cat "${SANDBOX}/park-state")"
  PULZR_MODEM_PARK_STATE="${SANDBOX}/park-state" PULZR_USB_DEVICES="${U}" PULZR_MM_INIT=/nonexistent \
    WWAN_DEVICE="${path}" PATH="${SANDBOX}/parkbin:${PATH}" sh "${PARK}" unpark
  got="${got},$(cat "${U}/$4")"
  if [ "${got}" = "$5" ]; then echo "ok    park: $1"; else echo "FAIL  park: $1: want [$5] got [${got}]"; fail=1; fi
}
mkdir -p "${SANDBOX}/parkbin"
printf '#!/bin/sh\n[ "$3" = network.wwan.device ] && echo "$WWAN_DEVICE"\nexit 0\n' > "${SANDBOX}/parkbin/uci"
printf '#!/bin/sh\nexit 0\n' > "${SANDBOX}/parkbin/logger"
printf '#!/bin/sh\nexit 0\n' > "${SANDBOX}/parkbin/ifup"
chmod +x "${SANDBOX}/parkbin/"*
park_case "modem behind the RAK's hub"   1-1.1 ef '1-1:1.0/1-1-port1/disable' '1/off,0'
park_case "modem on a root port"         1-2   00 '1-0:1.0/usb1-port2/disable' '1/off,0'
park_case "never a hub"                  1-1   09 '1-0:1.0/usb1-port1/disable' '0/off,0'

# Parked already, and a hub reset put the port back: sync cuts it again.
rm -rf "${U}" "${SANDBOX}/park-state"; mkdir -p "${U}/1-1.1" "${U}/1-1:1.0/1-1-port1"
echo ef > "${U}/1-1.1/bDeviceClass"; echo 0 > "${U}/1-1:1.0/1-1-port1/disable"
echo off > "${SANDBOX}/park-state"
printf '#!/bin/sh\ncase "$3" in network.wwan.device) echo "$WWAN_DEVICE" ;; network.wwan.disabled) echo 1 ;; esac\nexit 0\n' > "${SANDBOX}/parkbin/uci"
PULZR_MODEM_PARK_STATE="${SANDBOX}/park-state" PULZR_USB_DEVICES="${U}" PULZR_MM_INIT=/nonexistent \
  WWAN_DEVICE=/sys/devices/platform/usb/1-1.1 PATH="${SANDBOX}/parkbin:${PATH}" sh "${PARK}" sync
if [ "$(cat "${U}/1-1:1.0/1-1-port1/disable")" = 1 ]; then echo "ok    park: sync cuts a port a hub reset put back"
else echo "FAIL  park: sync left the port on after a hub reset"; fail=1; fi
printf '#!/bin/sh\n[ "$3" = network.wwan.device ] && echo "$WWAN_DEVICE"\nexit 0\n' > "${SANDBOX}/parkbin/uci"

# The port is cut before ModemManager is stopped, and a stop that never
# returns (ModemManager stuck in D state on a hung modem) does not hold the
# park: Big RAK on 0.7.27 thrashed with its port never cut.
rm -rf "${U}" "${SANDBOX}/park-state"; mkdir -p "${U}/1-1.1" "${U}/1-1:1.0/1-1-port1"
echo ef > "${U}/1-1.1/bDeviceClass"; echo 0 > "${U}/1-1:1.0/1-1-port1/disable"
printf '#!/bin/sh\n[ "$1" = stop ] && cat "%s" > "%s"\nexec sleep 60\n' \
  "${U}/1-1:1.0/1-1-port1/disable" "${SANDBOX}/port-at-stop" > "${SANDBOX}/mm-init"
chmod +x "${SANDBOX}/mm-init"
sed 's/pulzr-timeout 20/pulzr-timeout 2/' "${PARK}" > "${SANDBOX}/park-fast"
start=$(date +%s)
PULZR_MODEM_PARK_STATE="${SANDBOX}/park-state" PULZR_USB_DEVICES="${U}" PULZR_MM_INIT="${SANDBOX}/mm-init" \
  WWAN_DEVICE=/sys/devices/platform/usb/1-1.1 \
  PATH="${SANDBOX}/parkbin:${ROOT_DIR}/feed/pulzr-base/files/usr/sbin:${PATH}" sh "${SANDBOX}/park-fast" off
took=$(( $(date +%s) - start ))
if [ "$(cat "${SANDBOX}/port-at-stop" 2>/dev/null)" = 1 ] && [ "${took}" -lt 10 ]; then
  echo "ok    park: port cut before a ModemManager stop that hangs"
else
  echo "FAIL  park: port at stop [$(cat "${SANDBOX}/port-at-stop" 2>/dev/null)], took ${took}s"; fail=1
fi

exit "${fail}"
