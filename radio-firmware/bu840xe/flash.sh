#!/bin/sh
# Flashes a BU840XE plugged into this computer with the controller image, in
# one step: build (unless given a hex), package, send over the dongle's USB
# bootloader, and check it comes back as the Bluetooth adapter.
#
#   ./flash.sh [zephyr.hex]
#
# Needs nrfutil with its nrf5sdk-tools command (`nrfutil install
# nrf5sdk-tools`). BU840XE_KEY names the PEM key Fanstel's secure bootloader
# takes, when the dongle has one: the script says so if the bootloader
# refuses an unsigned package.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
hex=${1:-$here/build/zephyr/zephyr.hex}
pkg=$here/build/bu840xe-dfu.zip

die() { echo "flash.sh: $*" >&2; exit 1; }

command -v nrfutil >/dev/null || die "nrfutil is not installed (https://www.nordicsemi.com/Products/Development-tools/nRF-Util), then: nrfutil install nrf5sdk-tools"
nrfutil pkg --help >/dev/null 2>&1 || die "nrfutil has no pkg command: nrfutil install nrf5sdk-tools"

[ -f "$hex" ] || "$here/build.sh" "$here/build" >/dev/null
[ -f "$hex" ] || die "no image at $hex"
mkdir -p "$here/build"

# The bootloader's serial port (Nordic 1915:521f). On a Mac a CDC port is
# /dev/cu.usbmodem*, on Linux /dev/ttyACM*; with several, say which.
port=${BU840XE_PORT:-}
if [ -z "$port" ]; then
	set -- /dev/cu.usbmodem* /dev/ttyACM*
	found=
	for p in "$@"; do [ -e "$p" ] && found="$found $p"; done
	# shellcheck disable=SC2086 # split on purpose: one word per port
	set -- $found
	[ $# -ge 1 ] || die "no bootloader port: plug the dongle in (its LED pulses in the bootloader), or press its button while plugging it in"
	[ $# -eq 1 ] || die "several serial ports ($*): set BU840XE_PORT to the dongle's"
	port=$1
fi

key=
[ -n "${BU840XE_KEY:-}" ] && key="--key-file $BU840XE_KEY"
# shellcheck disable=SC2086
nrfutil pkg generate --hw-version 52 --sd-req 0x00 --application-version 1 \
	--application "$hex" $key "$pkg"

echo "flashing $pkg on $port"
if ! nrfutil dfu usb-serial -pkg "$pkg" -p "$port"; then
	[ -z "$key" ] && die "the bootloader refused the package: it is a secure bootloader, so set BU840XE_KEY to Fanstel's bootloader key and run again"
	die "the bootloader refused the package"
fi

# Back as the adapter: 2fe3:000b, "BU840XE Long Range".
sleep 3
if command -v system_profiler >/dev/null; then
	system_profiler SPUSBDataType 2>/dev/null | grep -q "BU840XE Long Range" \
		&& { echo "flashed: BU840XE Long Range (2fe3:000b). Move it to the gateway."; exit 0; }
elif command -v lsusb >/dev/null; then
	lsusb -d 2fe3:000b >/dev/null && { echo "flashed: 2fe3:000b. Move it to the gateway."; exit 0; }
fi
die "sent, but the dongle did not come back as 2fe3:000b: unplug it, plug it in again and look for 'BU840XE Long Range'"
