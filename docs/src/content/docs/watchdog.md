---
title: "Watchdog and reboots"
description: "How a PulzrOS gateway that has stopped working reboots itself, and how every reboot's cause reaches Pulzr Cloud."
---

A gateway that has stopped working reboots itself. Nobody should have to pull
its power.

## The health watchdog

`pulzr-watchdog` owns the SoC's hardware watchdog (`/dev/watchdog`). procd
used to feed it unconditionally, so it fired only if the kernel itself hung.
The failure seen in the field is different: a gateway runs out of memory and
thrashes, constantly re-reading program code from flash. The kernel, the
tunnel and procd stay up while nothing else answers. `vm.panic_on_oom` never
fires, because the kernel never declares out-of-memory.

The daemon samples every 10 seconds and feeds the hardware every 5 seconds
while all of these hold:

| Check | Fails when |
|---|---|
| Thrashing | More than 500 page refaults a second (`workingset_refault_*` in `/proc/vmstat`) for 2 minutes, with under 16 MB available |
| Memory | Under 3 MB available (`MemAvailable`) for 2 minutes |
| Answering | sshd on port 22 and the console on port 80 both fail to answer the loopback, 3 rounds a minute apart |

When a check fails, the daemon:

1. records the cause and the failed check (`pulzr-reboot note health`);
2. hands the watchdog back to procd, which feeds it through the shutdown as
   for any reboot;
3. asks for a clean reboot, and if that has not finished in two minutes,
   `reboot -f`.

A hardware reset is the last resort, for a system where procd itself has
stopped. It skips the kernel's shutdown, which on a RAK7289CV2 is what puts
the flash back in the mode its boot ROM reads; reset halfway through a slow
shutdown, Big RAK sat dead with its lights on until it was power-cycled.

Guards:

- **Boot grace**: nothing is judged until boot has finished (`/etc/init.d/pulzr-boot-done`, the last boot script) and 5 minutes have passed, and nothing sampled before then counts. The first boot after an install restores the settings and runs every uci-defaults script; on a RAK7289CV2 that ran past 5 minutes with sshd not yet up, and the probes from those minutes read as an unresponsive gateway.
- **Wedged boot**: a boot that has not finished 30 minutes after power-on is judged unhealthy (`boot did not finish`).
- **Add-on installs**: while `pulzr-addon` holds its lock, nothing is judged (`busy`), and nothing sampled during the job counts after it. apk on a 128 MB gateway leaves it answering nothing for minutes, and the restore ten minutes after an upgrade was read as unresponsive and rebooted mid-install every boot. A job still running after 30 minutes is judged as usual.
- **Loop cap**: after 3 health reboots in a row, each within an hour of boot,
  the daemon stops judging and only feeds. The history shows why.
- **Clean stop**: stopping the service writes the magic close and gives the
  watchdog back to procd.
- **Crash**: if the daemon dies, the watchdog is left armed. procd restarts the
  daemon. If that does not happen, the hardware resets the gateway.

`pulzr-watchdog status` prints the current state.

On the RAK7289CV2, `pulzr-rak-power` feeds the power board's watchdog only
while this daemon reports the gateway healthy. On DC power, that board cuts
and restores the power 10 minutes after its last feed. See
[the power board](/PulzrOS/rak-power/).

## A deaf concentrator

A concentrator can keep running with its radio hearing nothing, so the
process looks healthy while no frames arrive. `pulzr-radio-watch` checks each
slot every minute and restarts the LoRa stack, the forwarder included, when:

| Check | Fails when |
|---|---|
| Silence | No frame heard, CRC errors included, for twice the longest gap among the last 16 the slot has heard. Never less than 30 minutes, and 6 hours until it has learned a gap |
| Stats | concentratord has logged no stats line for 5 minutes |

If nothing is heard after a restart, the next wait is doubled, up to a day.
The next frame resets it. The longest gap is kept in `/etc/pulzr/radio-watch`
across reboots and upgrades, so a radio that comes up deaf after a boot is
judged by what the site was like before. Each restart is logged at warning
level, which sends it to Pulzr Cloud. `pulzr-radio-watch status` prints each
slot's silence, its limit and its restarts.

## Installs

`pulzr-firmware handoff` runs every install and rollback:

1. stops every service the flash does not need;
2. drops the page cache;
3. requires the image's size plus 16 MB of available memory before it copies
   anything into RAM;
4. keeps one copy of the image in RAM.

If any of this fails, the services are started again and the old system keeps
running.

## Why it rebooted

`pulzr-reboot` records the cause before the gateway goes down. At the next
boot it files that cause in `/etc/pulzr/reboot/history`. The history keeps the
last 10 reboots and survives installs. The gateway pushes it with every
report, and Pulzr Cloud shows it in the gateway's Log and Overview. The cloud
never polls for it.

| Cause | Meaning |
|---|---|
| `asked` | Somebody asked: the console, Pulzr Cloud, or `reboot` in a shell |
| `install` | A firmware install or rollback |
| `health` | The health watchdog, with the check that failed |
| `recovery` | The cellular or Wi-Fi uplink watchdog: no way out to Pulzr Cloud |
| `power` | The power-fail input fired and the stored charge ran out before the power came back ([power loss](/PulzrOS/power/)) |
| `watchdog` | The hardware watchdog reset it, with no reason recorded |
| `unknown` | Nothing was recorded and the watchdog did not fire: a power loss on a board without a power-fail input, or a kernel panic (below) |

Each entry also records how long the system had been up when it went down.
`pulzr-reboot list` prints the history.

A kernel panic, including one from `vm.panic_on_oom`, reboots after 3 seconds
(`kernel.panic`). It leaves no record and shows as `unknown`, or as `watchdog`
on a board whose driver reports the reset. Before 0.7.36 `unknown` was filed
as `power`; the first boot of 0.7.36 renames those entries. The kernel log before a panic is
kept only on boards with pstore.
