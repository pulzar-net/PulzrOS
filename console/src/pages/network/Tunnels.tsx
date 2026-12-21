import { useState, type ReactNode } from 'react';
import { Pencil, Plus, Waypoints } from 'lucide-react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { createColumnHelper, getCoreRowModel, useReactTable } from '@tanstack/react-table';
import {
  CopyHint, copyItem, Dialog, IconHint, removeItem, SettingsCard, SettingsList, SettingsRow, StatusDot, useContextMenu,
} from '@pulzr/ui';
import { api } from '@/services/api';
import type { LanClient, LanStatus, LanTunnel } from '@/types';
import Button from '@/components/ui/Button';
import Notice from '@/components/ui/Notice';
import Segmented from '@/components/ui/Segmented';
import { TextField } from '@/components/ui/Field';
import DataTable from '@/components/DataTable';
import Spinner from '@/components/ui/Spinner';
import ErrorState from '@/components/ErrorState';
import { bytes, duration, portLabel } from '@/lib/format';
import { ipOrder, useLanStatus } from './Lan';
import own from './Tunnels.module.css';

/**
 * Network > Tunnels: WireGuard tunnels the gateway dials out to a customer's
 * own servers (pulzr-lan tunnel), a card each: whether it is up, its server,
 * what the server reaches on the LAN, and whether the LAN's internet goes
 * through it. Its settings open in a dialog from the card; a new one is a
 * wizard, since the gateway's key for the server exists only once the tunnel
 * does.
 */
export default function Tunnels() {
  const lan = useLanStatus();
  if (lan.isLoading) return <Spinner label="Reading the LAN" />;
  if (lan.isError) return <ErrorState error={lan.error} onRetry={lan.refetch} />;
  const state = lan.data!;
  if (!state.configured) return <Notice tone="warning">No LAN configured on this gateway.</Notice>;
  return (
    <div className="fade-in">
      <TunnelList state={state} clients={state.clients ?? []} />
    </div>
  );
}

const SWITCH = [
  { value: 'off', label: 'Off' },
  { value: 'on', label: 'On' },
] as const;

const REACH = [
  { value: 'none', label: 'None' },
  { value: 'lan', label: 'Whole LAN' },
  { value: 'devices', label: 'Devices' },
] as const;

// WireGuard handshakes every two minutes while the keepalive runs; three
// without one is a tunnel that is down.
// Seconds: a session's 180 and WireGuard's 90 of trying to renew it (pulzr-lan).
const HANDSHAKE_FRESH = 270;

type TunnelChange = { name: string } & Partial<{
  remove: boolean; internet: boolean; reach: LanTunnel['reach']; devices: string[];
  endpoint: string; publicKey: string; address: string;
}>;

const postTunnel = (body: TunnelChange) => api.post('/lan/tunnel', body);

// A device the server may be given keeps its address: reserved, or on
// another subnet of the bridge, where nothing is leased (pulzr-lan pinned).
function pinnedClients(state: LanStatus, clients: LanClient[]) {
  const subnets = (state.addresses ?? []).map(subnetOf);
  return clients.filter((c) => c.reserved || (c.ip && subnets.some((n) => inSubnet(c.ip!, n))));
}

type Open = { kind: 'add' } | { kind: 'edit'; name: string } | { kind: 'remove'; name: string } | null;

function TunnelList({ state, clients }: { state: LanStatus; clients: LanClient[] }) {
  const tunnels = state.tunnels ?? [];
  const [open, setOpen] = useState<Open>(null);
  const pinned = pinnedClients(state, clients);
  const close = () => setOpen(null);

  const menu = useContextMenu<LanTunnel>((t) => [
    { label: 'Edit…', icon: Pencil, onSelect: () => setOpen({ kind: 'edit', name: t.name }) },
    ...(t.publicKey ? [copyItem('Public Key', t.publicKey)] : []),
    removeItem(() => setOpen({ kind: 'remove', name: t.name })),
  ]);

  const find = (name: string) => tunnels.find((t) => t.name === name) ?? null;

  return (
    <>
      <div className={own.bar}>
        <Button onClick={() => setOpen({ kind: 'add' })}><Plus size={13} strokeWidth={2} />Add Tunnel</Button>
      </div>
      <SettingsList>
        {tunnels.length === 0 && (
          <SettingsCard title="Tunnels" icon={Waypoints}>
            <SettingsRow label="Servers">None</SettingsRow>
          </SettingsCard>
        )}
        {tunnels.map((t) => (
          <div key={t.name} {...menu.bind(t)}>
            <TunnelCard tunnel={t} onEdit={() => setOpen({ kind: 'edit', name: t.name })} />
          </div>
        ))}
      </SettingsList>
      {menu.menu}
      {open?.kind === 'add' && <AddTunnel tunnels={tunnels} pinned={pinned} onClose={close} />}
      {open?.kind === 'edit' && find(open.name) && (
        <EditTunnel tunnel={find(open.name)!} pinned={pinned} onClose={close}
                    onRemove={() => setOpen({ kind: 'remove', name: open.name })} />
      )}
      {open?.kind === 'remove' && find(open.name) && <RemoveTunnel tunnel={find(open.name)!} onClose={close} />}
    </>
  );
}

function reachText(t: LanTunnel) {
  if (t.reach === 'lan') return 'Whole LAN';
  if (t.reach === 'devices') return t.devices.length === 1 ? t.devices[0] : `${t.devices.length} Devices`;
  return 'Nothing';
}

// One tunnel: its state in the corner, what it is set to in rows. Every row
// it can change opens the same dialog.
function TunnelCard({ tunnel: t, onEdit }: { tunnel: LanTunnel; onEdit: () => void }) {
  const now = Math.floor(Date.now() / 1000);
  const fresh = t.latestHandshake != null && now - t.latestHandshake < HANDSHAKE_FRESH;
  return (
    <SettingsCard
      title={t.name}
      icon={Waypoints}
      actions={
        <>
          <StatusDot tone={fresh ? 'ok' : 'warn'}>{fresh ? 'Connected' : 'Not Connected'}</StatusDot>
          <IconHint icon={Pencil} label="Edit" size={14} onClick={onEdit} />
        </>
      }
    >
      <SettingsRow label="Server" mono onClick={onEdit}>{t.endpoint}</SettingsRow>
      <SettingsRow label="Address" mono onClick={onEdit}>{t.address}</SettingsRow>
      <SettingsRow label="Reaches" onClick={onEdit}>{reachText(t)}</SettingsRow>
      <SettingsRow label="Internet" onClick={onEdit}>{t.internet ? 'Through This Tunnel' : 'Not Through It'}</SettingsRow>
      <SettingsRow label="Public Key" mono>{t.publicKey && <PublicKey value={t.publicKey} />}</SettingsRow>
      <SettingsRow label="Traffic">{`${bytes(t.rxBytes)} in, ${bytes(t.txBytes)} out`}</SettingsRow>
      {!fresh && t.latestHandshake != null && (
        <SettingsRow label="Last Handshake">{`${duration(now - t.latestHandshake)} ago`}</SettingsRow>
      )}
    </SettingsCard>
  );
}

// The gateway's key for the server's peer, and a copy beside it: it is
// pasted into the server's config, never typed.
function PublicKey({ value }: { value: string }) {
  return (
    <span className={own.key}>
      <span className={own.keyText}>{value}</span>
      <CopyHint value={value} label="Copy Public Key" />
    </span>
  );
}

function ServerFields({ name, setName, endpoint, setEndpoint, serverKey, setServerKey, address, setAddress, naming }: {
  name: string; setName: (v: string) => void;
  endpoint: string; setEndpoint: (v: string) => void;
  serverKey: string; setServerKey: (v: string) => void;
  address: string; setAddress: (v: string) => void;
  naming: boolean;
}) {
  return (
    <>
      {naming && (
        <TextField label="Name" mono value={name} placeholder="campo" onChange={(e) => setName(e.target.value)} />
      )}
      <TextField label="Server Endpoint" mono value={endpoint} placeholder="203.0.113.10:51820"
                 onChange={(e) => setEndpoint(e.target.value)} />
      <TextField label="Server Public Key" mono value={serverKey} onChange={(e) => setServerKey(e.target.value)} />
      <TextField label="Address" mono value={address} placeholder="10.77.0.2/30"
                 onChange={(e) => setAddress(e.target.value)} />
    </>
  );
}

function AccessFields({ reach, setReach, internet, setInternet, devices, setDevices, pinned, label }: {
  reach: LanTunnel['reach']; setReach: (v: LanTunnel['reach']) => void;
  internet: boolean; setInternet: (v: boolean) => void;
  devices: string[]; setDevices: (v: string[]) => void;
  pinned: LanClient[];
  label: string;
}) {
  return (
    <>
      <div className={own.control}>
        <span className={own.label}>Reaches</span>
        <Segmented aria-label={`What ${label} reaches`} value={reach} options={[...REACH]} onChange={setReach} />
      </div>
      <div className={own.control}>
        <span className={own.label}>Internet Through It</span>
        <Segmented aria-label={`Internet through ${label}`} value={internet ? 'on' : 'off'}
                   options={[...SWITCH]} onChange={(next) => setInternet(next === 'on')} />
      </div>
      {reach === 'devices' && <DevicePicker pinned={pinned} selected={devices} onChange={setDevices} />}
    </>
  );
}

// One change a request (lib/lan.uc): what it reaches, then the internet.
async function applyAccess(t: LanTunnel, reach: LanTunnel['reach'], devices: string[], internet: boolean) {
  const to = reach === 'devices' && devices.length === 0 ? 'none' : reach;
  if (to !== t.reach || (to === 'devices' && devices.join(',') !== t.devices.join(','))) {
    await postTunnel(to === 'devices' ? { name: t.name, reach: to, devices } : { name: t.name, reach: to });
  }
  if (internet !== t.internet) await postTunnel({ name: t.name, internet });
}

// A tunnel's settings, all in one dialog: the server, then what it reaches.
function EditTunnel({ tunnel: t, pinned, onClose, onRemove }: {
  tunnel: LanTunnel;
  pinned: LanClient[];
  onClose: () => void;
  onRemove: () => void;
}) {
  const queryClient = useQueryClient();
  const [endpoint, setEndpoint] = useState(t.endpoint ?? '');
  const [serverKey, setServerKey] = useState(t.serverKey ?? '');
  const [address, setAddress] = useState(t.address ?? '');
  const [reach, setReach] = useState<LanTunnel['reach']>(t.reach);
  const [devices, setDevices] = useState<string[]>(t.devices);
  const [internet, setInternet] = useState(t.internet);

  const save = useMutation({
    mutationFn: async () => {
      const unchanged = endpoint.trim() === t.endpoint && serverKey.trim() === t.serverKey
        && (address.trim() || t.address) === t.address;
      if (!unchanged) {
        await postTunnel({ name: t.name, endpoint: endpoint.trim(), publicKey: serverKey.trim(),
                           address: address.trim() || undefined });
      }
      await applyAccess(t, reach, devices, internet);
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ['lan'] });
      onClose();
    },
  });

  return (
    <Dialog
      width="md"
      title={t.name}
      onClose={onClose}
      footer={
        <>
          <Button variant="danger" onClick={onRemove}>Remove</Button>
          <span className={own.spacer} />
          <Button onClick={onClose}>Cancel</Button>
          <Button variant="primary" loading={save.isPending} disabled={!endpoint.trim() || !serverKey.trim()}
                  onClick={() => save.mutate()}>
            Save
          </Button>
        </>
      }
    >
      {save.isError && <Notice tone="error">{(save.error as Error).message}</Notice>}
      <ServerFields name={t.name} setName={() => undefined} endpoint={endpoint} setEndpoint={setEndpoint}
                    serverKey={serverKey} setServerKey={setServerKey} address={address} setAddress={setAddress}
                    naming={false} />
      <AccessFields reach={reach} setReach={setReach} internet={internet} setInternet={setInternet}
                    devices={devices} setDevices={setDevices} pinned={pinned} label={t.name} />
    </Dialog>
  );
}

type WizardStep = 'server' | 'access' | 'key';
const WIZARD_STEPS: WizardStep[] = ['server', 'access', 'key'];

// A new tunnel one question at a time: the server, what it reaches, and the
// gateway's key to give the server. The key exists only once the tunnel
// does, so the first step creates it.
function AddTunnel({ tunnels, pinned, onClose }: {
  tunnels: LanTunnel[];
  pinned: LanClient[];
  onClose: () => void;
}) {
  const queryClient = useQueryClient();
  const [step, setStep] = useState<WizardStep>('server');
  const [name, setName] = useState('');
  const [endpoint, setEndpoint] = useState('');
  const [serverKey, setServerKey] = useState('');
  const [address, setAddress] = useState('');
  const [reach, setReach] = useState<LanTunnel['reach']>('none');
  const [devices, setDevices] = useState<string[]>([]);
  const [internet, setInternet] = useState(false);
  const [created, setCreated] = useState(false);

  const live = tunnels.find((t) => t.name === name.trim());
  const taken = !created && live !== undefined;

  const server = useMutation({
    mutationFn: () => postTunnel({ name: name.trim(), endpoint: endpoint.trim(), publicKey: serverKey.trim(),
                                   address: address.trim() || undefined }),
    onSuccess: () => {
      setCreated(true);
      queryClient.invalidateQueries({ queryKey: ['lan'] });
      setStep('access');
    },
  });

  const access = useMutation({
    mutationFn: () => applyAccess(live!, reach, devices, internet),
    onSuccess: () => { queryClient.invalidateQueries({ queryKey: ['lan'] }); setStep('key'); },
  });

  let body: ReactNode;
  let footer: ReactNode;
  if (step === 'server') {
    body = (
      <>
        {server.isError && <Notice tone="error">{(server.error as Error).message}</Notice>}
        {taken && <Notice tone="warning">A tunnel named {name.trim()} exists.</Notice>}
        <ServerFields name={name} setName={setName} endpoint={endpoint} setEndpoint={setEndpoint}
                      serverKey={serverKey} setServerKey={setServerKey} address={address} setAddress={setAddress}
                      naming />
      </>
    );
    footer = (
      <>
        <Button onClick={onClose}>Cancel</Button>
        <Button variant="primary" loading={server.isPending}
                disabled={!name.trim() || !endpoint.trim() || !serverKey.trim() || taken}
                onClick={() => server.mutate()}>
          Next
        </Button>
      </>
    );
  } else if (step === 'access') {
    body = (
      <>
        {access.isError && <Notice tone="error">{(access.error as Error).message}</Notice>}
        <AccessFields reach={reach} setReach={setReach} internet={internet} setInternet={setInternet}
                      devices={devices} setDevices={setDevices} pinned={pinned} label={name.trim()} />
      </>
    );
    footer = (
      <Button variant="primary" loading={access.isPending} disabled={!live} onClick={() => access.mutate()}>
        Next
      </Button>
    );
  } else {
    body = live?.publicKey && (
      <SettingsRow label="Public Key" mono><PublicKey value={live.publicKey} /></SettingsRow>
    );
    footer = <Button variant="primary" onClick={onClose}>Done</Button>;
  }

  const reached = WIZARD_STEPS.indexOf(step);
  return (
    <Dialog width="md" title="Add Tunnel" onClose={onClose} footer={footer}>
      <div className={own.steps} aria-hidden>
        {WIZARD_STEPS.map((s, i) => <span key={s} className={`${own.step} ${i <= reached ? own.done : ''}`} />)}
      </div>
      {body}
    </Dialog>
  );
}

function RemoveTunnel({ tunnel: { name, endpoint }, onClose }: { tunnel: LanTunnel; onClose: () => void }) {
  const queryClient = useQueryClient();
  const remove = useMutation({
    mutationFn: () => postTunnel({ name, remove: true }),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ['lan'] });
      onClose();
    },
  });
  return (
    <Dialog
      width="sm"
      title={`Remove ${name}?`}
      onClose={onClose}
      footer={
        <>
          <Button onClick={onClose}>Cancel</Button>
          <Button variant="danger" loading={remove.isPending} onClick={() => remove.mutate()}>Remove</Button>
        </>
      }
    >
      {remove.isError ? <Notice tone="error">{(remove.error as Error).message}</Notice>
        : <span className="mono">{endpoint}</span>}
    </Dialog>
  );
}

type PickRow = { ip: string; name: string | null; mac: string | null; port: string | null };
const pick = createColumnHelper<PickRow>();

// The devices a server may be given, as a table: name, address, MAC, port.
function DevicePicker({ pinned, selected, onChange }: {
  pinned: LanClient[];
  selected: string[];
  onChange: (devices: string[]) => void;
}) {
  const rows: PickRow[] = [
    ...pinned.map((c) => ({ ip: (c.reserved ?? c.ip)!, name: c.hostname ?? null, mac: c.mac, port: c.port ?? null })),
    ...selected.filter((ip) => !pinned.some((c) => (c.reserved ?? c.ip) === ip))
      .map((ip) => ({ ip, name: null, mac: null, port: null })),
  ].sort((a, b) => ipOrder(a.ip) - ipOrder(b.ip));
  const toggle = (ip: string) =>
    onChange(selected.includes(ip) ? selected.filter((d) => d !== ip) : [...selected, ip]);

  const columns = [
    pick.display({
      id: 'pick',
      header: '',
      size: 36,
      cell: (info) => (
        <input type="checkbox" aria-label={`Give ${info.row.original.ip}`}
               checked={selected.includes(info.row.original.ip)}
               onChange={() => toggle(info.row.original.ip)} onClick={(e) => e.stopPropagation()} />
      ),
    }),
    pick.accessor('name', { header: 'Name', cell: (info) => <span className={own.name}>{info.getValue() || '—'}</span> }),
    pick.accessor('ip', { header: 'Address', size: 130, cell: (info) => <span className="mono">{info.getValue()}</span> }),
    pick.accessor('mac', { header: 'MAC', size: 140, cell: (info) => <span className="mono">{info.getValue() ?? '—'}</span> }),
    pick.accessor('port', { header: 'Port', size: 72, cell: (info) => (info.getValue() ? portLabel(info.getValue()!) : '—') }),
  ];
  const table = useReactTable({ data: rows, columns, getRowId: (r) => r.ip, getCoreRowModel: getCoreRowModel() });

  if (rows.length === 0) return <Notice tone="info">No reserved clients.</Notice>;
  return (
    <div className={own.picker}>
      <DataTable table={table} fill="name" cellClassName={() => own.cell} onRowClick={(row) => toggle(row.original.ip)} />
    </div>
  );
}

// "10.0.0.2/24" as a network and mask.
function subnetOf(cidr: string) {
  const [ip, bits] = cidr.split('/');
  const mask = Number(bits) === 0 ? 0 : (~0 << (32 - Number(bits))) >>> 0;
  return { net: (ipOrder(ip) & mask) >>> 0, mask };
}

function inSubnet(ip: string, n: { net: number; mask: number }) {
  return ((ipOrder(ip) & n.mask) >>> 0) === n.net;
}
