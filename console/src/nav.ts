import {
  Bluetooth,
  Gauge,
  Lightbulb,
  Network,
  Radio,
  Router,
  Satellite,
  ScrollText,
  Settings2,
} from 'lucide-react';
import type { LucideIcon } from 'lucide-react';
import type { Feature } from '@/types';

/**
 * The console's pages, in sidebar order, under the sidebar's headings.
 *
 * One list rather than routes in one file and nav items in another: they got
 * out of step twice while this was being built, producing a nav entry that
 * routed to nothing. The sidebar reads this; App.tsx routes every path in it.
 *
 * A section with children is a group, not a page: its own path goes to the
 * first child, and the children show in the sidebar while you are inside it.
 * One with `overview` is both: its own path is a page summing its children
 * up, and the sidebar opens that.
 *
 * An entry with a feature exists only on a board built with it; the sidebar
 * leaves it out, and a group whose children are all left out, and App.tsx
 * sends its route home.
 */
export interface NavChild {
  path: string;
  label: string;
  wide?: boolean;
  feature?: Feature;
}

/** An area's hue (tokens.css --hue-*): its icon, cards and table headers. */
export type Tone = 'green' | 'blue' | 'violet' | 'teal' | 'amber' | 'rose' | 'sky' | 'indigo' | 'slate';

export interface NavEntry {
  path: string;
  label: string;
  icon: LucideIcon;
  tone: Tone;
  feature?: Feature;
  children?: NavChild[];
  /** Its own path is a page too, over its children: Network's ports,
      clients and radios. */
  overview?: boolean;
  /** Uses the whole window rather than the reading column — a table that
      needs every column it can get. On a group, its own page only. */
  wide?: boolean;
}

/** A run of the sidebar under one heading, as app.pulzr.net's sidebar has
    them. The first has none: Overview and Logs are about all of it, as Map
    and Logs are there. */
export interface NavGroup {
  label?: string;
  entries: NavEntry[];
}

export const NAV_GROUPS: NavGroup[] = [
  {
    entries: [
      { path: '/', label: 'Overview', icon: Gauge, tone: 'green' },
      { path: '/logs', label: 'Logs', icon: ScrollText, tone: 'slate', wide: true },
    ],
  },
  {
    label: 'Connectivity',
    entries: [
      // One page: the uplinks in failover order, Tracking and the
      // management tunnel; each uplink's row opens its settings under
      // Network (owner, 29 Nov 2026).
      { path: '/backhaul', label: 'Backhaul', icon: Network, tone: 'blue' },
      {
        path: '/network',
        label: 'Network',
        icon: Router, tone: 'violet',
        // Ports, LAN and WiFi are this page: the diagram, the clients, the
        // radios. Under it, each uplink's settings: the wired WAN, the
        // network WiFi joins (with the setup access point), the modem.
        overview: true,
        wide: true,
        children: [
          { path: '/network/wan', label: 'WAN' },
          { path: '/network/wifi', label: 'WiFi', feature: 'wifi' },
          { path: '/network/cellular', label: 'Cellular', feature: 'cellular' },
          { path: '/network/tunnels', label: 'Tunnels', feature: 'lan' },
          { path: '/network/forwarding', label: 'Port Forwarding', feature: 'lan' },
          { path: '/network/captures', label: 'Captures', feature: 'lan' },
          { path: '/network/dns', label: 'DNS', feature: 'dns' },
          { path: '/network/speed', label: 'Speed Test', feature: 'speedtest' },
        ],
      },
    ],
  },
  {
    label: 'Radios',
    entries: [
      {
        path: '/lorawan',
        label: 'LoRaWAN',
        icon: Radio, tone: 'teal',
        feature: 'lorawan',
        children: [
          { path: '/lorawan/forwarders', label: 'Forwarders' },
          { path: '/lorawan/settings', label: 'Settings' },
        ],
      },
      { path: '/bluetooth', label: 'Bluetooth', icon: Bluetooth, tone: 'indigo', feature: 'bluetooth' },
      { path: '/gnss', label: 'GNSS', icon: Satellite, tone: 'sky', feature: 'gnss' },
    ],
  },
  {
    label: 'Gateway',
    entries: [
      { path: '/io', label: 'Panel', icon: Lightbulb, tone: 'rose' },
      {
        path: '/system',
        label: 'System',
        icon: Settings2, tone: 'sky',
        children: [
          { path: '/system/resources', label: 'Resources', wide: true },
          { path: '/system/maintenance', label: 'Maintenance' },
          { path: '/system/agents', label: 'Agent Access' },
        ],
      },
    ],
  },
];

/** Every entry, in sidebar order, for what does not care about the groups. */
export const NAV: NavEntry[] = NAV_GROUPS.flatMap((group) => group.entries);
