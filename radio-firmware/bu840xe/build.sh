#!/bin/sh
# Builds the BU840XE's controller image: Zephyr's hci_usb sample with
# bu840xe.conf and bu840xe.overlay, for the nRF52840 Dongle's layout (after
# the MBR, below the USB bootloader).
#
#   ./build.sh [out dir]       -> <out>/zephyr/zephyr.hex
#
# ZEPHYR_WORKSPACE is a west workspace (default ~/zephyrproject) at the
# Zephyr revision s7-counter pins, with its SDK.
set -e
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$here/build}
cd "${ZEPHYR_WORKSPACE:-$HOME/zephyrproject}"
west build -p always -b nrf52840dongle/nrf52840 -d "$out" zephyr/samples/bluetooth/hci_usb -- \
	-DEXTRA_CONF_FILE="$here/bu840xe.conf" \
	-DEXTRA_DTC_OVERLAY_FILE="$here/bu840xe.overlay"
echo "$out/zephyr/zephyr.hex"
