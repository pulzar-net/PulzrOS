---
title: "Power loss"
description: "How a PulzrOS gateway with a power-fail input tells Pulzr Cloud it lost its power in the seconds its stored charge keeps it running."
---

A gateway that loses its power goes silent. Without help, Pulzr Cloud opens
an outage a few minutes later and blames the network, and the next boot can
only say the cause is unknown. A board with a **power-fail input** knows
better. The input fires the moment the supply drops, and the board's stored
charge (a supercap, or a battery) keeps it running a little longer.
`pulzr-power` uses that time to say so.

## Boards

A board declares its input in `board.conf`:

| Setting | Meaning |
|---|---|
| `PULZR_POWER_FAIL` | `button:<name>`: a key that procd hands to `/etc/rc.button/<name>`, pressed while the power is out. Empty when the board has no such input. |
| `PULZR_POWER_FAIL_CAP` | A capability the unit's factory descriptor (`pulzr-hwdesc`) must list, for models whose units differ. Empty to trust the board. |
| `PULZR_POWER_BATTERY` | A command that prints the battery holding the gateway up as JSON. Empty when there is none. |

The **RAK7289CV2** sets all three:

- `button:BTN_7`: GPIO 18, the dying gasp, which the device tree makes a key.
- `dying_gasp`: the descriptor capability that gates it.
- `pulzr-rak-power battery`: the RAK battery pack, when one is fitted.

Any other board with a dying-gasp pin, or a UPS with an on-battery line,
plugs in the same way. It adds a `gpio-keys` key to its device tree and
names it in `board.conf`.

## When the power fails

`60-pulzr-power` links `/etc/rc.button/<name>` to `pulzr-power` at first
boot, and only on a unit that has the input. procd runs it with
`ACTION=pressed` when the input fires. It works through these steps, the
cheapest and most useful first:

1. **The push.** One line written into the MQTT agent's held publisher
   (`pulzr-mqtt-agent --hold`), which is already connected to the broker.
   This costs shell builtins only and starts no process.
2. **The serial console.** A line on `/dev/console`.
3. **The reboot cause.** `pulzr-reboot note power` writes it to flash, so the
   next boot files the reboot as `power` and not `unknown`. A reason already
   pending, such as an install in progress, is set aside, not lost.
4. **Syslog.** `daemon.crit`, tag `power`.
5. **The battery**, where there is one: its charge, pushed again as
   `battery`, then again after each fresh reading. While the gateway is on
   battery, `pulzr-rak-power` reads the pack every minute.

If the power comes back before the charge runs out (a brownout), procd runs
the handler again with `ACTION=released`. The handler then:

- pushes `mains` with how long the power was out;
- restores the reason it set aside;
- keeps the event in `/etc/pulzr/power/history`.

A loss the gateway does not live through is filed in the same history by
`pulzr-reboot` at the next boot. The history keeps the last 10 events and
survives installs.

### Why a held connection

Opening an MQTT connection means a DNS lookup, a TCP connect and a TLS
handshake on a 580 MHz MIPS core. That takes longer than the hold-up time
below. So on a board that has the input, the agent keeps one publisher
connected to the gateway's response topic. It reads lines from
`/var/run/pulzr/mqtt/hold.fifo`, which it holds open both ways: a writer
never blocks, and a line written while the publisher reconnects waits in
the pipe until it is back.

This costs one more TLS session to the broker. At the agent's keepalive
that is about 290 KB a day on a wired uplink and 72 KB a day on a SIM. Boards
without the input do not run the held publisher.

If the held publisher is not running (the gateway is not adopted, or its
broker connection is down), the handler starts a `mosquitto_pub` of its own
in the background. That one may not finish before the charge runs out.

## What Pulzr Cloud does

The push arrives on `parkeze/gateway/<eui>/mgmt/response` as
`{"id":"push","push":"power","at":null,"result":{"input":"lost","uptime":…}}`.
`at` is null because the handler spends none of its charge reading the clock:
the cloud's receipt time is when it happened.

- **Power Lost.** An alert of its own, not Gateways Not Responding, through
  the bell, push notifications and email. It is held 10 seconds, so a
  brownout that recovers within that time pairs with its `mains` push and
  nobody is told.
- **The gateway's log** gets "Power lost", and later "Power back after 2 min"
  or "Power back after 2 min, rebooted".
- **The Overview** shows the power state while it is out, and the last power
  loss after.
- **The outage.** The silence that follows reads "Went silent: power lost",
  and its return does not raise a second alert.
- **When the gateway is back**, the alert closes with how long the power was
  out. For a brownout that is the gateway's own count. For a reboot it is
  the time from the loss to the boot the next report gives.

If the push never arrived (the uplink went down with the power, as it does
on PoE from a switch that lost power too), the first report after the boot
carries the `power` reboot. The cloud raises the same Power Lost alert then,
closed in the same email.

The report carries `power` (`pulzr-power status`): the input now (`mains`,
`lost`, `battery`), the battery and the history. PulzrOS's console shows the
same on its Overview and on System › Resources.

## Measured on a RAK7289CV2

Not measured yet.
