import { useEffect, useRef, type CSSProperties } from 'react';
import {
  Background,
  Handle,
  Position,
  ReactFlow,
  ReactFlowProvider,
  useReactFlow,
  type Edge,
  type Node,
  type NodeProps,
} from '@xyflow/react';
import '@xyflow/react/dist/style.css';
import { Cable, Globe, RadioTower, Router, Signal, Wifi, type LucideIcon } from 'lucide-react';
import { bandName, linkRate, TopologyNode, topologyNodeSize, type Tone } from '@pulzr/ui';
import type { LanClient, Port, PortRole, UplinksStatus } from '@/types';
import { uplinkNamer } from '@/lib/names';
import { ROLE_NAMES, channelText, joiningIface, type RadiosStatus } from '@/pages/radios/model';
import styles from './Topology.module.css';

/**
 * The gateway as Pulzr Cloud's Topology draws one (MeshView in app.pulzr.net:
 * the same React Flow and the same @pulzr/ui TopologyNode discs), top down:
 * the internet, every uplink that could reach it (a WAN port, a Wi-Fi
 * station, the modem), the gateway, and what it serves (LAN ports, access
 * points, the radios doing nothing). The uplink carrying the traffic is the
 * heavy line.
 *
 * Four fixed rows rather than Cloud's ELK: a gateway has a dozen nodes at
 * most and always this shape, and a layout engine is a quarter of a megabyte
 * to put them in the same place every time.
 */

type Health = 'up' | 'down' | 'off';

const TONE: Record<Health, Tone> = { up: 'ok', down: 'bad', off: 'off' };

interface Card {
  [key: string]: unknown;
  size: 'lg' | 'md' | 'sm';
  title: string;
  sub: string | null;
  icon: LucideIcon;
  /** The radio's band or the wire, as a CSS variable: the glyph's tint. */
  tint?: string;
  /** A jack rather than a radio. */
  square?: boolean;
  health: Health | null;
  /** What a click opens: a port's editor, a radio's settings. */
  open?: () => void;
}

interface Item {
  id: string;
  card: Card;
  /** The line's color, as a CSS variable. */
  color: string;
  up: boolean;
  /** An uplink: In Use is the heavy line, a standby one dashed. */
  uplink?: 'active' | 'standby';
}

const ICON = { lg: 24, md: 18, sm: 14 };

function CardNode({ data }: NodeProps<Node<Card>>) {
  const Icon = data.icon;
  return (
    <div className={[styles.node, data.open ? styles.clickable : ''].join(' ')}>
      <TopologyNode
        title={data.title}
        sub={data.sub}
        size={data.size}
        icon={<Icon size={ICON[data.size]} strokeWidth={2} />}
        tone={data.health ? TONE[data.health] : null}
        tint={data.tint ? `var(${data.tint})` : undefined}
        square={data.square}
        dim={data.health === 'off'}
      >
        <Handle type="target" position={Position.Top} className={styles.handle} />
        <Handle type="source" position={Position.Bottom} className={styles.handle} />
      </TopologyNode>
    </div>
  );
}

const NODE_TYPES = { card: CardNode };
const GAP_X = 12;
const GAP_Y = 28;

const join = (...parts: (string | null | undefined | false)[]) => parts.filter(Boolean).join(' · ') || null;
const plural = (n: number, one: string) => `${n} ${one}${n === 1 ? '' : 's'}`;

export interface TopologyProps {
  ports: Port[];
  /** The role to draw: the page's draft, so an edit shows before Apply. */
  roleOf: (port: Port) => PortRole;
  radios: RadiosStatus | undefined;
  uplinks: UplinksStatus | undefined;
  clients: LanClient[];
  /** The gateway's own name and its LAN address. */
  hostname: string | null;
  lanAddress: string | null;
  onPort: (name: string) => void;
  onRadio: (radio: string) => void;
}

function build(p: TopologyProps) {
  const active = p.uplinks?.active ?? null;
  const uplinkName = uplinkNamer(p.uplinks, p.radios);
  const left: Item[] = [];
  const right: Item[] = [];
  const behind = (device: string) => p.clients.filter((c) => c.online && (c.port === device || c.port?.startsWith(`${device}.`))).length;

  for (const port of p.ports) {
    const up = !!port.link.up;
    const role = p.roleOf(port);
    const link = up ? linkRate(port.link.speed) ?? 'Up' : 'No cable';
    const vlans = port.vlans.length ? `VLAN ${port.vlans.map((v) => v.vid).join(', ')}` : null;
    const open = () => p.onPort(port.name);
    if (role === 'uplink' || port.vlans.some((v) => v.role === 'uplink')) {
      const inUse = !!active && (port.uplink?.iface === active || port.vlans.some((v) => v.uplink?.iface === active));
      left.push({
        id: `port:${port.name}`, color: '--proto-wire', up, uplink: inUse ? 'active' : 'standby',
        card: { size: 'sm', icon: Cable, square: true, title: port.label, health: up ? 'up' : 'down', open,
                sub: join(inUse && 'In Use', link, up && port.uplink?.state.address, vlans) },
      });
    } else {
      right.push({
        id: `port:${port.name}`, color: '--proto-lan', up: up && role === 'devices',
        card: { size: 'sm', icon: Cable, square: true, tint: '--proto-lan', title: port.label, open,
                health: role === 'none' ? 'off' : up ? 'up' : 'down',
                sub: join(link, role === 'none' ? 'Unused' : up && plural(behind(port.name), 'client'), vlans) },
      });
    }
  }

  for (const radio of p.radios?.radios ?? []) {
    const band = bandName(radio.band);
    const stripe = `--band-${radio.band}`;
    const open = radio.present ? () => p.onRadio(radio.id) : undefined;
    const live = radio.enabled ? radio.interfaces.filter((i) => i.enabled) : [];
    if (!radio.present || !live.length) {
      right.push({
        id: `radio:${radio.id}`, color: stripe, up: false,
        card: { size: 'sm', icon: RadioTower, title: `${band} Radio`, tint: stripe, health: 'off', open,
                sub: !radio.present ? 'Not detected' : !radio.enabled ? 'Off' : 'Idle' },
      });
      continue;
    }
    for (const iface of live) {
      const channel = `ch ${channelText(radio)}`;
      if (iface.role === 'uplink' || iface.role === 'client') {
        const inUse = !!active && iface.networks.some((n) => n.id === active);
        left.push({
          id: `wifi:${radio.id}:${iface.id}`, color: stripe, up: iface.up, uplink: inUse ? 'active' : 'standby',
          card: { size: 'sm', icon: Wifi, title: iface.ssid ?? 'Wi-Fi', tint: stripe, health: iface.up ? 'up' : 'down', open,
                  sub: join(inUse && 'In Use', band, channel, joiningIface(p.radios!, iface) ? 'Joining'
                    : iface.up ? (iface.signal != null ? `${iface.signal} dBm` : 'Connected') : 'Not connected') },
        });
      } else {
        right.push({
          id: `wifi:${radio.id}:${iface.id}`, color: stripe, up: iface.up,
          card: { size: 'sm', icon: RadioTower, tint: stripe, health: iface.up ? 'up' : 'down', open,
                  title: (iface.role === 'mesh' ? iface.meshId : iface.ssid) ?? ROLE_NAMES[iface.role],
                  sub: join(band, channel, iface.owner === 'setup' ? 'Setup network'
                    : iface.role === 'ap' ? plural(iface.clients?.length ?? 0, 'client') : ROLE_NAMES[iface.role]) },
        });
      }
    }
  }

  // The modem: an uplink with no port or radio of its own on this page.
  for (const u of p.uplinks?.uplinks ?? []) {
    if (u.kind !== 'cellular' && u.kind !== 'usb-cellular') continue;
    const inUse = u.iface === active;
    left.push({
      id: `uplink:${u.iface}`, color: '--proto-cellular', up: u.up, uplink: inUse ? 'active' : 'standby',
      card: { size: 'sm', icon: Signal, title: uplinkName(u.iface), tint: '--proto-cellular', health: u.up ? 'up' : 'down',
              sub: join(inUse && 'In Use', u.up ? (u.state === 'online' ? 'Online' : u.state === 'offline' ? 'No internet' : 'Up') : 'Down') },
    });
  }

  // Rows top down, each centered on the widest.
  type Row = { items: { id: string; card: Card }[]; size: Card['size'] };
  const all: Row[] = [
    { size: 'sm', items: [{ id: 'internet', card: { size: 'sm', icon: Globe, title: 'Internet', sub: null, health: null } }] },
    { size: 'sm', items: left },
    { size: 'md', items: [{ id: 'gateway', card: { size: 'md', icon: Router, title: p.hostname ?? 'Gateway', sub: p.lanAddress, health: null } }] },
    { size: 'sm', items: right },
  ];
  const rows = all.filter((row) => row.items.length);
  const across = (row: Row) => row.items.length * (topologyNodeSize[row.size].width + GAP_X) - GAP_X;
  const width = Math.max(...rows.map(across));
  const nodes: Node<Card>[] = [];
  let y = 0;
  for (const row of rows) {
    const { width: w, height: h } = topologyNodeSize[row.size];
    const x0 = (width - across(row)) / 2;
    row.items.forEach((item, i) => nodes.push({
      id: item.id, type: 'card', data: item.card, width: w, height: h, position: { x: x0 + i * (w + GAP_X), y },
    }));
    y += h + GAP_Y;
  }
  const height = y - GAP_Y;

  // Color is the medium; the uplink in use is the heavy line, a standby one
  // dashed, and nothing on the other end dotted.
  const line = (item: Item): CSSProperties => ({
    stroke: `var(${item.up ? item.color : '--text-tertiary'})`,
    strokeWidth: item.uplink === 'active' ? 3.6 : 2,
    strokeDasharray: !item.up ? '1 5' : item.uplink === 'standby' ? '7 5' : undefined,
    strokeLinecap: 'round',
  });
  const edges: Edge[] = [
    ...left.flatMap((item) => [
      { id: `internet-${item.id}`, source: 'internet', target: item.id, style: line(item) },
      { id: `${item.id}-gateway`, source: item.id, target: 'gateway', style: line(item) },
    ]),
    ...right.map((item) => ({ id: `gateway-${item.id}`, source: 'gateway', target: item.id, style: line(item) })),
  ];
  return { nodes, edges, height };
}

const FIT = { padding: 0.04, maxZoom: 1 };

function Flow(props: TopologyProps) {
  const { nodes, edges, height } = build(props);
  const box = useRef<HTMLDivElement>(null);
  const flow = useReactFlow();
  // Refit when the card's width changes (the sidebar, a phone turned), not
  // only at mount; and when the diagram gains or loses a row.
  useEffect(() => {
    const el = box.current;
    if (!el) return;
    const fit = () => flow.fitView(FIT);
    const observer = new ResizeObserver(fit);
    observer.observe(el);
    fit();
    return () => observer.disconnect();
  }, [flow, nodes.length]);

  return (
    // Below the inner box's minimum width the box scrolls sideways rather
    // than the cards shrinking past reading on a phone.
    <div className={styles.canvas}>
      <div ref={box} className={styles.flow} style={{ height: height + 48 }}>
        <ReactFlow
          nodes={nodes}
          edges={edges}
          nodeTypes={NODE_TYPES}
          colorMode="system"
          fitView
          fitViewOptions={FIT}
          // A picture in a page, not a canvas to explore: the wheel scrolls the
          // page, and nothing moves under a click.
          nodesDraggable={false}
          nodesConnectable={false}
          elementsSelectable={false}
          panOnDrag={false}
          zoomOnScroll={false}
          zoomOnPinch={false}
          zoomOnDoubleClick={false}
          preventScrolling={false}
          proOptions={{ hideAttribution: true }}
          onNodeClick={(_, node) => (node.data as Card).open?.()}
        >
          <Background gap={18} size={1.2} />
        </ReactFlow>
      </div>
    </div>
  );
}

export default function Topology(props: TopologyProps) {
  return (
    <ReactFlowProvider>
      <Flow {...props} />
    </ReactFlowProvider>
  );
}
