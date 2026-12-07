---
title: "Port lock"
description: "Lock a gateway's USB and Ethernet ports and pin its SIM, so somebody on site cannot plug their way in."
---

Each USB port, each Ethernet port and the SIM can be locked from Pulzr Cloud
(the gateway's **Settings › Port Lock**) or on the gateway with `pulzr-lock`.
Every change is undone unless confirmed, like a port layout
([Ports and VLANs](/PulzrOS/ports.html#kept-only-once-confirmed)).

## What each lock does

| Port | Lock | What happens |
|---|---|---|
| USB | **Locked** | Only allowlisted devices (an accepted radio, by VID:PID and serial) bind. Anything else stays unauthorized: no driver, no tty, no keystrokes. A hub plugged in stays off with everything behind it. |
| USB | **Off** | The hub port is disabled and its power cut. Offered only on a hub that switches power per port and carries no network interface or modem. |
| Ethernet | **Allowlist** | Frames from any other MAC are dropped as they arrive, before the bridge and the firewall. On an uplink the list must include the router it routes through. |
| Ethernet | **Off** | Everything arriving on the port is dropped. Not offered on the port carrying the gateway's internet. |
| SIM | **Pinned** | A SIM with another ICCID takes cellular (`wwan`) down and keeps it down until the pinned SIM is back, or an operator pins the new one or unpins. An unreadable ICCID is not a different SIM. |

## What can never be locked

| | Why |
|---|---|
| A USB port, or a hub's port, carrying a network interface or a modem | the Raspberry Pi 3B's Ethernet and Wi-Fi uplinks hang off its USB hub |
| Power on a ganged hub, or one where another port carries a network interface | the Pi 3B's LAN9514 reports per-port switching but powers every port, Ethernet included, as one gang; also the 3B+ and the Pi 4's VL805 |
| Ethernet **Off** on the port with a default route | it is the way in |

## Events

A device kept off a USB port, a MAC dropped on an Ethernet port (each once)
and a different SIM are logged on the gateway (`logread -e pulzr-lock`) and
sent to Pulzr Cloud at once (`pulzr-claim lock`), which shows them in the
gateway's log, raises `lock.blocked` and `lock.sim_mismatch` events and
alerts whoever hears about the gateway going offline. The six-hourly report
carries the same, so one lost is put right. A gateway whose only uplink is
the different SIM cannot say so until it is back on another one; it shows
as offline meanwhile.

## On the gateway

```sh
pulzr-lock status                         # every port, what it carries, its lock
pulzr-lock set usb 1-1.3 locked           # only allowlisted devices bind
pulzr-lock set allow 10c4:ea60:ABC123     # vid:pid:serial, or vid:pid:@port without a serial
pulzr-lock set eth lan1 3c:22:fb:12:34:56,aa:bb:cc:00:00:01
pulzr-lock set eth lan2 off
pulzr-lock set sim pin                    # the SIM in the modem now
logread -e pulzr-lock
```

Locks live in `/etc/config/pulzr` (`config lock 'lock'`), across upgrades.
