#!/bin/sh
# Builds the BU840XE's images with sysbuild: MCUboot and the controller
# (this directory: hci_usb plus an mcumgr update port), linked for a chip
# with no MBR or Nordic bootloader.
#
#   ./build.sh [out dir]
#     <out>/mcuboot/zephyr/zephyr.hex          MCUboot, for SWD
#     <out>/bu840xe/zephyr/zephyr.signed.hex   the controller, for SWD
#     <out>/bu840xe/zephyr/zephyr.signed.bin   the same, as an update over USB
#
# ZEPHYR_WORKSPACE is a west workspace (default ~/zephyrproject) at the
# Zephyr revision s7-counter pins, with its SDK.
set -e
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$here/build}
cd "${ZEPHYR_WORKSPACE:-$HOME/zephyrproject}"
west build -p always --sysbuild -b nrf52840dongle/nrf52840/bare -d "$out" "$here"
echo "$out/mcuboot/zephyr/zephyr.hex"
echo "$out/bu840xe/zephyr/zephyr.signed.bin"
