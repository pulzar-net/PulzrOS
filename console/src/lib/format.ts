/** Formatting helpers. Pure functions, no React. */

import type { ModemKind, PowerEvent, PowerState, Reboot, RebootCause } from '@/types';

/** Seconds as a coarse human duration: "3d 4h", "12m". */
export function duration(seconds: number | null | undefined): string {
  if (seconds == null) return '—';
  const days = Math.floor(seconds / 86400);
  const hours = Math.floor((seconds % 86400) / 3600);
  const minutes = Math.floor((seconds % 3600) / 60);
  if (days) return `${days}d ${hours}h`;
  if (hours) return `${hours}h ${minutes}m`;
  if (minutes) return `${minutes}m`;
  return `${seconds}s`;
}

/** mm:ss, for a countdown somebody is watching. Hours once there are any: a
    LAN window runs up to a day, and "1440m 00s" is not a time anyone reads. */
export function countdown(seconds: number): string {
  const safe = Math.max(0, seconds);
  if (safe >= 3600) {
    return `${Math.floor(safe / 3600)}h ${String(Math.floor((safe % 3600) / 60)).padStart(2, '0')}m`;
  }
  return `${Math.floor(safe / 60)}m ${String(safe % 60).padStart(2, '0')}s`;
}

export function bytes(value: number | null | undefined): string {
  if (value == null) return '—';
  const units = ['B', 'KB', 'MB', 'GB'];
  let n = value;
  let i = 0;
  while (n >= 1024 && i < units.length - 1) {
    n /= 1024;
    i += 1;
  }
  return `${n.toFixed(i ? 1 : 0)} ${units[i]}`;
}

/** A count with its unit, or an em dash. Avoids "0" reading as "unknown". */
export function count(value: number | null | undefined): string {
  return value == null ? '—' : value.toLocaleString();
}

/**
 * Bytes charted in one unit, chosen from the largest value, so the axis lands
 * on round numbers of that unit — 0, 50, 100 MB — rather than on round
 * numbers of bytes, which read as 47.7 MB.
 */
export function inUnit(peak: number, suffix = '') {
  const units = ['B', 'KB', 'MB', 'GB'];
  let i = 0;
  while (peak >= 1024 * 10 && i < units.length - 1) {
    peak /= 1024;
    i += 1;
  }
  const divisor = 1024 ** i;
  return {
    scale: (v: number | null) => (v == null ? null : v / divisor),
    format: (v: number) => `${Number.isInteger(v) ? v : v.toFixed(1)} ${units[i]}${suffix}`,
  };
}

const MODEM_KINDS: Record<ModemKind, string> = {
  qmi: 'QMI modem',
  mbim: 'MBIM modem',
  at: 'AT modem',
  hilink: 'HiLink dongle',
  tether: 'Tethered phone',
};

/** The cellular adapter's kind as a technician would name it. */
export function modemKind(kind: ModemKind | null | undefined): string | null {
  return kind ? MODEM_KINDS[kind] : null;
}

/** Bytes a second as the bit rate a link is sold in: "4.2 Mb/s". */
export function bitrate(bytesPerSecond: number | null | undefined): { value: string; unit: string } | null {
  if (bytesPerSecond == null) return null;
  const units = ['b/s', 'kb/s', 'Mb/s', 'Gb/s'];
  let n = bytesPerSecond * 8;
  let i = 0;
  while (n >= 1000 && i < units.length - 1) {
    n /= 1000;
    i += 1;
  }
  return { value: n >= 100 || i === 0 ? n.toFixed(0) : n.toFixed(1), unit: units[i] };
}

/** Every address an interface holds, or its one `address` from firmware
    that reported one. Null with none. */
export function addressList(o: { address?: string | null; addresses?: string[] } | null | undefined): string | null {
  const all = o?.addresses?.length ? o.addresses : o?.address ? [o.address] : [];
  return all.length ? all.join(', ') : null;
}

const REBOOT_CAUSES: Record<RebootCause, string> = {
  asked: 'Restarted',
  install: 'Firmware install',
  health: 'Health watchdog',
  recovery: 'Uplink recovery',
  power: 'Power lost',
  watchdog: 'Hardware watchdog',
  unknown: 'Not recorded',
};

/** "Health watchdog: memory thrashing: …", "Restarted by joe". The words
    app.pulzr.net uses for the same record. */
export function rebootCause(r: Reboot): string {
  const label = REBOOT_CAUSES[r.cause] ?? r.cause;
  const by = r.by ? ` by ${r.by}` : '';
  return r.detail ? `${label}${by}: ${r.detail}` : `${label}${by}`;
}

/** When it went down: today's as a time, older ones with the date. */
export function rebootAt(r: { at: number | null }): string {
  if (r.at == null) return 'Unknown time';
  const at = new Date(r.at * 1000);
  const today = new Date().toDateString() === at.toDateString();
  return today
    ? at.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })
    : at.toLocaleString([], { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' });
}

/** What the gateway runs on now: "Mains", "Battery, 82%", "Lost 4 s ago".
    The words app.pulzr.net uses for the same report. */
export function powerInput(p: PowerState): string {
  if (p.input === 'battery') {
    const pct = p.battery?.remainingPercent;
    return pct != null ? `Battery, ${Math.round(pct)}%` : 'Battery';
  }
  if (p.input === 'lost') return p.lostAgo != null ? `Lost ${duration(p.lostAgo)} ago` : 'Lost';
  return 'Mains';
}

/** "Back after 3 s", "Rebooted". */
export function powerOutcome(e: PowerEvent): string {
  if (e.outcome === 'restored') return e.outSeconds != null ? `Back after ${duration(e.outSeconds)}` : 'Back';
  return 'Ran out of charge and rebooted';
}
