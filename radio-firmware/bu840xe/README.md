# BU840XE: long-range Bluetooth for PulzrOS gateways

The Fanstel BU840XE is an nRF52840 with a Skyworks SKY66112-11 front end
(PA about +20 dBm out, LNA) and a u.FL antenna. It ships with a Nordic USB
bootloader and no Bluetooth controller firmware, so it is flashed once with
this image before it goes into a gateway. After that it is an ordinary USB
Bluetooth adapter: btusb binds it by class, there is no firmware file on the
gateway, and pulzr-edge-ble drives it like any other.

| | |
|---|---|
| Image | Zephyr `samples/bluetooth/hci_usb` + `bu840xe.conf` + `bu840xe.overlay` |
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
./build.sh          # build/zephyr/zephyr.hex
```

Needs a west workspace at s7-counter's Zephyr revision with its SDK
(`ZEPHYR_WORKSPACE`, default `~/zephyrproject`).

## Flash

Plug the dongle into a computer with nrfutil (and `nrfutil install
nrf5sdk-tools`), then:

```sh
./flash.sh                         # builds if needed, flashes, checks it is back as 2fe3:000b
BU840XE_KEY=fanstel.pem ./flash.sh # a secure bootloader: it says when one refuses
```

If no port turns up, the dongle isn't in its bootloader (USB 1915:521f): hold
its button while plugging it in. That is the usual Nordic USB DFU entry, not
yet confirmed on this model.

What it does: the image starts at 0x1000, after the MBR, as the Nordic USB
bootloader loads it. The dongle enumerates as the bootloader's serial port
(Nordic `1915:521f`), and the package goes over it:

```sh
nrfutil pkg generate --hw-version 52 --sd-req 0x00 --application-version 1 \
  --application build/zephyr/zephyr.hex [--key-file <bootloader key>] bu840xe-dfu.zip
nrfutil dfu usb-serial -pkg bu840xe-dfu.zip -p <port>
```

Fanstel's dongles may ship a secure bootloader that takes only packages
signed with their published bootloader key (`--key-file`); an open bootloader
takes an unsigned package. Afterwards it re-enumerates as `2fe3:000b`.
