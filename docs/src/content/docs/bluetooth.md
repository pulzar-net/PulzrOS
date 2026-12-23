---
title: "Bluetooth"
description: "Bluetooth is the pulzr-ble add-on (addons.md): installed on request from Pulzr Net, on the board's own radio or a USB dongle, and off until it is turned on, from the gateway's page in Pulzr Net..."
---

Bluetooth is the pulzr-ble add-on ([addons.md](/PulzrOS/addons.html)): installed on
request from Pulzr Net, on the board's own radio or a USB dongle, and off
until it is turned on, from the gateway's page in Pulzr Net or the console's
Bluetooth page, which is there while the add-on is installed. Both write
`pulzr.ble.enabled`.

## What it sends

The add-on runs `pulzr-edge-ble`, pulzr-edge built with its `ble` feature
alone. It scans passively and sends each beacon whose MAC starts with one of
`pulzr.ble.oui` (KKM's `BC5729` by default; empty sends every device) as its
own device, `ble:<EUI-64>`, in Pulzr protocol v1: at most one `up` per
beacon per `pulzr.ble.interval` seconds, none weaker than `pulzr.ble.min_rssi`,
on the gateway's own broker login. Pulzr Net decodes the advertising data
with the device type's codec, so a new beacon model is a codec there and never
a firmware change here. GATT reads and writes and advertising come as intents.

| Setting | What it does |
|---|---|
| `pulzr.ble.oui` | MAC prefixes to send (KKM's `BC5729` by default; empty sends every device) |
| `pulzr.ble.mac` | Whole MACs to send as well: the devices registered in Pulzr Net, which writes the list. A sensor on a random static address (an nRF's) matches no maker's prefix. Ignored when `oui` is empty, which already sends everything. |
| `pulzr.ble.active` | `1`: active scanning. Scan requests cost airtime, and the scan responses (an S7 counter's recent events) reach the codec, appended to the advertising data. |
| `pulzr.ble.long_range` | On by default: scan the LE Coded PHY (Bluetooth Long Range) as well as 1M, half of every 100 ms on each, on a controller that has it (the BU840XE). An `up` heard on Coded carries `link.ble.phy` `coded`. `0`: 1M only, all the time. |

Pulzr Net decides what a gateway it manages sends, with `ble.filter` on the
controller's key (pulzr-edge 0.5.32): from then on `pulzr.ble.oui` admits
nothing, the devices registered in the gateway's organization are always sent
(`ble.admit`, which also covers `pulzr.ble.mac`'s job), and every other device
only while the gateway's owner has sniffing on, within the rules they set
(signal floor, company ids, name and MAC prefixes). A gateway that has not
heard from Pulzr Net yet sends what `pulzr.ble.oui` admits.

The console's `POST /api/bluetooth` takes `enabled`, `active`,
`long_range` and `macs` (the whole list), any of them; changing `active`,
`long_range` or `macs` restarts the scanner.

`pulzr-edge-ble` owns the whole controller over the HCI user channel. The
`pulzr-ble` service attaches the chip, takes the lowest-numbered controller
down (a dongle is not always `hci0`: btusb gives it a new index when it resets
one whose firmware download failed) and execs it with a config generated at
every start (`/usr/libexec/pulzr/edge-config`, in
pulzr-probe, which also writes the Modbus daemon's).
`scripts/test-ble-config.sh` checks that config against what pulzr-edge's
`[ble]` accepts.

A dongle's firmware update (the BU840XE's, from its row in Pulzr Net)
holds Bluetooth: `pulzr-edge-ip` runs `pulzr-ble hold` before the upload,
which stops the scanner, and `pulzr-ble resume` once the dongle is back on
the new image and has confirmed it. Bluetooth stays on throughout, so nobody
turns it off and on around an update; the dongle's controller does not
survive its flash being written while it scans. While the hold is there
`pulzr-radios` scans nothing, so the dongle's reset is not reported as a
dongle pulled out and plugged back in. A hold nobody resumes ends after 5
minutes.

A USB dongle whose controller does not come up is recovered without a
replug, one step each time it has been down for 90 s: its device
re-authorized, then its hub port reset, then its power cut for 5 s. Where the
hub's power is one gang (the Raspberry Pi 3B's LAN9514, which also powers the
Ethernet), the power cut takes every port of the hub in one local step, so
the Ethernet drops for a few seconds. After the last step the dongle's radio
is `failed` and Pulzr Net says to replug it. Bench Pi 3's RTL8761BU needs
this after a warm reboot: powered through it, it keeps the last boot's
firmware and times out the next download (`download fw command failed
(-110)`). Two seconds without power is enough: a 2 s replug loaded it,
while re-authorizing it with the power on failed the same way. A device new
on the port, replugged or reset, gets its own 90 s before any step.
`scripts/test-ble-watch.sh` checks the steps.

Bluetooth is little-endian only (bt-hci), so there is no pulzr-ble for a
big-endian mips board.

## Setting a device up over Bluetooth

While it runs, the gateway is a `ble.gatt` executor: it reports
`capabilities=ble.gatt` in its facts, and Pulzr Net can send a device type's
Bluetooth setup (its codec's `ble.scan`, `ble.write`, `ble.read`,
`ble.notify` and `ble.close`) to a gateway that heard the device, instead of
to somebody's phone. Nobody has to stand at the sensor. Each intent is a
command to the device's `ble:` key; the gateway connects to it, holds the
connection between the intents of one setup (until `ble.close` or 30 seconds
with none), and answers each one. `ble.scan` answers from what the gateway
already heard, for the services the codec names.

It is also a `ble.smp` executor: `ble.smp.upload` updates an MCUboot
device's firmware over mcumgr SMP on that held connection (the image fetched
once from a `pulzr.edge.firmware_hosts` host, uploaded resuming from the
device's offset, checked in slot 1, marked for a test boot, the device reset;
never confirmed by the gateway), and `ble.smp.images` reads the device's
image list. One upload at a time per gateway. A device that wants its own
authentication first gets it from its codec, on the same connection.

| Board | Radio | RAM |
|---|---|---|
| Raspberry Pi 3 | BCM43430, Bluetooth 4.1, on the mini UART | 1 GB |
| Raspberry Pi 4 | BCM43455, Bluetooth 5.0, on the mini UART | 1 to 8 GB |
| RAKwireless RAK7391 | the CM4's BCM43455 | the CM4's, 1 GB or more |
| Raspberry Pi 5 | none this build drives; a USB dongle | 2 to 16 GB |
| Opal, RAK7268/7289, SenseCAP M2 | none built in; a USB dongle where there is a USB port | 64 to 128 MB |

A big-endian board (the LPS8N) has no pulzr-ble at all.

## On a Pi

OpenWrt's `distroconfig.txt` switches the chip off on every Pi 3 and 4
(`disable-bt`) to give the PL011 to the header pins, which PulzrOS uses for
the console or GNSS. Turning Bluetooth on moves the chip to the mini UART
instead (`miniuart-bt`), so the header is unchanged:

| config.txt              | why                                                          |
|-------------------------|--------------------------------------------------------------|
| `dtoverlay=miniuart-bt` | the chip on the mini UART, the PL011 left on the header      |
| `dtparam=krnbt=off`     | the mini UART stays a tty; the kernel has no Broadcom driver |
| `core_freq=250` (Pi 3)  | a fixed clock, so the mini UART's baud rate does not drift   |
| `core_freq_min=500` (Pi 4) | the same, for the Pi 4's clock                            |

`pulzr-boot-config` adds these while Bluetooth is on and removes them when
it is off; the Pi firmware reads them only at boot, so turning it on the first
time needs one reboot, which both switches offer.

At start, `pulzr-ble` raises `BT_ON` (line 0 of the firmware's GPIO
expander) and attaches the chip with `hciattach … bcm43xx 460800`. Without
`BT_ON` the chip stays in reset and `hciattach` times out. `hciattach` is
bluez-utils, in every Pi image: an add-on brings only its own package.

Proven on a Pi 3 on 12 October 2026: attached on the mini UART,
heard 27 devices in 15 seconds, and Pulzr Cloud stored what it sent. The Pi 4
uses the same path and has not been tried. The Pi 5's chip is on a UART of its
own that the kernel claims for a driver this OpenWrt does not build, so it
reports no Bluetooth; a USB dongle works on any board.
