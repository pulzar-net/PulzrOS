# BU840XE: long-range Bluetooth for PulzrOS gateways

The Fanstel BU840XE is an nRF52840 with a Skyworks SKY66112-11 front end
(PA about +20 dBm out, LNA) and a u.FL antenna. It ships with no
Bluetooth controller firmware, so it is flashed once with this image before
it goes into a gateway. After that it is an ordinary USB
Bluetooth adapter: btusb binds it by class, there is no firmware file on the
gateway, and pulzr-edge-ble drives it like any other.

| | |
|---|---|
| Image | Zephyr `samples/bluetooth/hci_usb` + `bu840xe.conf` + `bu840xe.overlay`, board `nrf52840dongle/nrf52840/bare` |
| USB | `2fe3:000b`, product "BU840XE Long Range", serial = the chip's device ID |
| PHYs | 1M, 2M, Coded (S=8); extended scanning |
| Links | 4 at once, DLE 251 |
| Front end | CTX P0.17 / CRX P0.19 driven by the controller, CPS P0.06 low, CHL P0.08 high |
| TX power | radio 0 dBm (the module's FCC grant allows up to +2) |

A gateway with both prefers the dongle over the board's own chip
(`edge_ble_controller`), and a dongle plugged in later takes over from the
chip (`hotplug.d/bluetooth/40-pulzr-probe`).

## Build

```sh
./build.sh          # build/zephyr/zephyr.elf
```

Needs a west workspace at s7-counter's Zephyr revision with its SDK
(`ZEPHYR_WORKSPACE`, default `~/zephyrproject`).

## Flash

Fanstel's page says the dongles come with a Nordic secure USB bootloader.
The one flashed so far (2026-12-14) had none: Nordic's MBR, an S140
SoftDevice and the nRF5 SDK `usbd_ble_uart` example (USB `1915:521a`, serial
`000000000000`), which answers nothing on its port, and no bootloader address
in UICR. No button or reset reaches a DFU mode, so it is flashed over SWD
(the board's TC2050 pads) with a Black Magic Probe, from a mass erase, as the
image is linked at 0:

```sh
arm-none-eabi-gdb -nx --batch -ex "target extended-remote /dev/cu.usbmodem<gdb port>" \
  -ex "monitor swdp_scan" -ex "attach 1" \
  -ex "dump binary memory factory-flash.bin 0x0 0x100000" \
  -ex "dump binary memory factory-uicr.bin 0x10001000 0x10001400" \
  -ex "monitor erase_mass" -ex "load build/zephyr/zephyr.elf" \
  -ex "file build/zephyr/zephyr.elf" -ex "compare-sections" \
  -ex "monitor reset" -ex "detach"
```

Keep the factory dump: Fanstel's image is theirs, so not here. Afterwards
the dongle enumerates as `2fe3:000b`, "BU840XE Long Range", its serial the
chip's device ID. An ST-Link with ST's own firmware cannot do this: OpenOCD's
high-level adapter fails to attach to the nRF52.
