import { useMemo, useState } from 'react';
import { ArrowRightLeft, Cloud, Globe, Pencil, Plus, Power, PowerOff } from 'lucide-react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { createColumnHelper, getCoreRowModel, getSortedRowModel, useReactTable } from '@tanstack/react-table';
import {
  copyItem, Dialog, IconHint, removeItem, SettingsCard, SettingsList, Switch, useContextMenu, type MenuItem,
} from '@pulzr/ui';
import { api } from '@/services/api';
import type { LanClient, LanExposed, LanForward } from '@/types';
import Button from '@/components/ui/Button';
import Notice from '@/components/ui/Notice';
import Segmented from '@/components/ui/Segmented';
import { SelectField, TextField } from '@/components/ui/Field';
import DataTable from '@/components/DataTable';
import Spinner from '@/components/ui/Spinner';
import ErrorState from '@/components/ErrorState';
import { duration } from '@/lib/format';
import { ipOrder, useLanStatus } from './Lan';
import own from './Forwarding.module.css';

/**
 * Network > Port Forwarding: ports on the wired and WiFi uplinks forwarded
 * to a reserved client for good (pulzr-lan expose), as a table, added and
 * edited in a dialog; and the tunnel forwards Pulzr opens for a while
 * (lan-forward), which the gateway only lists.
 */
export default function Forwarding() {
  const lan = useLanStatus();
  if (lan.isLoading) return <Spinner label="Reading the LAN" />;
  if (lan.isError) return <ErrorState error={lan.error} onRetry={lan.refetch} />;
  const state = lan.data!;
  if (!state.configured) return <Notice tone="warning">No LAN configured on this gateway.</Notice>;
  const clients = state.clients ?? [];
  const nameOf = (ip: string) => clients.find((c) => c.ip === ip || c.reserved === ip)?.hostname ?? null;
  const on = state.exposedOn ?? [];
  const behind = on.filter((o) => isPrivate(o.address)).map((o) => o.address);
  return (
    <div className="fade-in">
      <SettingsList>
        <Exposed exposed={state.exposed ?? []} clients={clients} nameOf={nameOf}
                 nowhere={on.length === 0} behind={behind} />
        {(state.forwards ?? []).length > 0 && <Forwards forwards={state.forwards!} nameOf={nameOf} />}
      </SettingsList>
    </div>
  );
}

const PROTOS = [
  { value: 'tcp', label: 'TCP' },
  { value: 'udp', label: 'UDP' },
] as const;

type ExposeBody = { proto: string; port: number; ip?: string; dport?: number; enabled?: boolean };
const postExpose = (body: ExposeBody) => api.post('/lan/expose', body);

const column = createColumnHelper<LanExposed>();

function Exposed({ exposed, clients, nameOf, nowhere, behind }: {
  exposed: LanExposed[];
  clients: LanClient[];
  nameOf: (ip: string) => string | null;
  nowhere: boolean;
  behind: string[];
}) {
  const queryClient = useQueryClient();
  const [editing, setEditing] = useState<LanExposed | 'new' | null>(null);
  const [removing, setRemoving] = useState<LanExposed | null>(null);
  const reserved = clients.filter((c) => c.reserved);

  const change = useMutation({
    mutationFn: postExpose,
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ['lan'] }),
  });
  const toggle = change.mutate;
  const pending = change.isPending;

  const menu = useContextMenu<LanExposed>((e) => {
    const enabled = e.enabled !== false;
    const items: MenuItem[] = [
      { label: 'Edit…', icon: Pencil, onSelect: () => setEditing(e) },
      { label: enabled ? 'Turn Off' : 'Turn On', icon: enabled ? PowerOff : Power, disabled: pending,
        onSelect: () => toggle({ proto: e.proto, port: e.port, enabled: !enabled }) },
      copyItem('Address', `${e.ip}:${e.dport}`),
      removeItem(() => setRemoving(e)),
    ];
    return items;
  });

  const columns = useMemo(() => [
    column.accessor('port', {
      header: 'External Port',
      size: 120,
      cell: (info) => <span className="mono">{info.getValue()}</span>,
    }),
    column.accessor('proto', {
      header: 'Protocol',
      size: 96,
      cell: (info) => info.getValue().toUpperCase(),
    }),
    column.accessor((e) => ipOrder(e.ip), {
      id: 'host',
      header: 'Internal Host',
      cell: (info) => {
        const e = info.row.original;
        const name = nameOf(e.ip);
        return (
          <span className={own.host}>
            {name && <span className={own.name}>{name}</span>}
            <span className="mono">{e.ip}</span>
          </span>
        );
      },
    }),
    column.accessor('dport', {
      header: 'Internal Port',
      size: 120,
      cell: (info) => <span className="mono">{info.getValue()}</span>,
    }),
    column.accessor((e) => (e.enabled === false ? 0 : 1), {
      id: 'enabled',
      header: 'Enabled',
      size: 96,
      cell: (info) => {
        const e = info.row.original;
        return (
          <span onClick={(event) => event.stopPropagation()}>
            <Switch checked={e.enabled !== false} disabled={pending}
                    aria-label={`${e.proto.toUpperCase()} ${e.port}`}
                    onChange={(next) => toggle({ proto: e.proto, port: e.port, enabled: next })} />
          </span>
        );
      },
    }),
  ], [nameOf, pending, toggle]);

  const table = useReactTable({
    data: exposed,
    columns,
    initialState: { sorting: [{ id: 'port', desc: false }] },
    getRowId: (e) => `${e.proto}-${e.port}`,
    getCoreRowModel: getCoreRowModel(),
    getSortedRowModel: getSortedRowModel(),
  });

  return (
    <SettingsCard
      title="Port Forwards"
      icon={Globe}
      flush
      actions={reserved.length > 0 && (
        <IconHint icon={Plus} label="Add Port Forward" size={15} onClick={() => setEditing('new')} />
      )}
    >
      {exposed.length > 0 && nowhere && (
        <div className={own.notice}><Notice tone="warning">No wired or WiFi uplink is up. These ports answer nowhere.</Notice></div>
      )}
      {exposed.length > 0 && behind.length > 0 && (
        <div className={own.notice}>
          <Notice tone="info">Behind another router at {behind.join(', ')}. Forward these ports to it there.</Notice>
        </div>
      )}
      {change.isError && <div className={own.notice}><Notice tone="error">{(change.error as Error).message}</Notice></div>}
      {exposed.length > 0 ? (
        <DataTable table={table} fill="host" cellClassName={() => own.cell}
                   onRowClick={(row) => setEditing(row.original)}
                   rowProps={(row) => menu.bind(row.original)} />
      ) : (
        <div className={own.empty}>{reserved.length > 0 ? 'None' : 'No reserved clients.'}</div>
      )}
      {menu.menu}
      {editing && (
        <ForwardDialog forward={editing === 'new' ? null : editing} exposed={exposed} reserved={reserved}
                       onClose={() => setEditing(null)} />
      )}
      {removing && <RemoveDialog forward={removing} onClose={() => setRemoving(null)} />}
    </SettingsCard>
  );
}

// Adding or changing one forward. A changed external port or protocol is a
// new forward and the old one removed, in that order, so a refused new one
// leaves the old in place.
function ForwardDialog({ forward, exposed, reserved, onClose }: {
  forward: LanExposed | null;
  exposed: LanExposed[];
  reserved: LanClient[];
  onClose: () => void;
}) {
  const queryClient = useQueryClient();
  const [proto, setProto] = useState<LanExposed['proto']>(forward?.proto ?? 'tcp');
  const [port, setPort] = useState(forward ? String(forward.port) : '');
  const [ip, setIp] = useState(forward?.ip ?? reserved[0]?.reserved ?? '');
  const [dport, setDport] = useState(forward ? String(forward.dport) : '');

  const moved = forward !== null && (forward.proto !== proto || String(forward.port) !== port.trim());
  const taken = (forward === null || moved) && exposed.some((e) => e.proto === proto && String(e.port) === port.trim());

  const save = useMutation({
    mutationFn: async () => {
      await postExpose({ proto, port: Number(port), ip, dport: Number(dport) || undefined });
      if (forward && moved) {
        if (forward.enabled === false) await postExpose({ proto, port: Number(port), enabled: false });
        await postExpose({ proto: forward.proto, port: forward.port });
      }
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ['lan'] });
      onClose();
    },
  });

  // The client it points at may have lost its reservation since: still
  // offered, so editing the port does not silently move the forward.
  const options = reserved.map((c) => ({ value: c.reserved!, label: [c.hostname, c.reserved].filter(Boolean).join(' ') }));
  if (forward && !options.some((o) => o.value === forward.ip)) options.unshift({ value: forward.ip, label: forward.ip });

  return (
    <Dialog
      width="sm"
      title={forward ? `${forward.proto.toUpperCase()} ${forward.port}` : 'Add Port Forward'}
      onClose={onClose}
      footer={
        <>
          <Button onClick={onClose}>Cancel</Button>
          <Button variant="primary" loading={save.isPending} disabled={!Number(port) || !ip || taken}
                  onClick={() => save.mutate()}>
            Save
          </Button>
        </>
      }
    >
      {save.isError && <Notice tone="error">{(save.error as Error).message}</Notice>}
      {taken && <Notice tone="warning">{proto.toUpperCase()} {port.trim()} is already forwarded.</Notice>}
      <div className={own.field}>
        <Segmented aria-label="Protocol" value={proto} options={[...PROTOS]} onChange={setProto} />
      </div>
      <TextField label="External Port" mono inputMode="numeric" value={port} placeholder="8080"
                 onChange={(event) => setPort(event.target.value)} />
      <SelectField label="Internal Host" value={ip} onChange={setIp} options={options} />
      <TextField label="Internal Port" mono inputMode="numeric" value={dport} placeholder={port || '80'}
                 onChange={(event) => setDport(event.target.value)} />
    </Dialog>
  );
}

function RemoveDialog({ forward, onClose }: { forward: LanExposed; onClose: () => void }) {
  const queryClient = useQueryClient();
  const remove = useMutation({
    mutationFn: () => postExpose({ proto: forward.proto, port: forward.port }),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ['lan'] });
      onClose();
    },
  });
  return (
    <Dialog
      width="sm"
      title={`Remove ${forward.proto.toUpperCase()} ${forward.port}?`}
      onClose={onClose}
      footer={
        <>
          <Button onClick={onClose}>Cancel</Button>
          <Button variant="danger" loading={remove.isPending} onClick={() => remove.mutate()}>Remove</Button>
        </>
      }
    >
      {remove.isError ? <Notice tone="error">{(remove.error as Error).message}</Notice>
        : <span className="mono">{forward.ip}:{forward.dport}</span>}
    </Dialog>
  );
}

const forwardColumn = createColumnHelper<LanForward>();

// Every one is a forward Pulzr opened over MQTT (lan-forward) for a while;
// the gateway has no way to open one, so they are listed and nothing more.
function Forwards({ forwards, nameOf }: { forwards: LanForward[]; nameOf: (ip: string) => string | null }) {
  const columns = useMemo(() => [
    forwardColumn.accessor('port', {
      header: 'Tunnel Port',
      size: 120,
      cell: (info) => <span className="mono">{info.getValue()}</span>,
    }),
    forwardColumn.accessor((f) => ipOrder(f.ip), {
      id: 'host',
      header: 'Internal Host',
      cell: (info) => {
        const f = info.row.original;
        const name = nameOf(f.ip);
        return (
          <span className={own.host}>
            {name && <span className={own.name}>{name}</span>}
            <span className="mono">{f.ip}</span>
          </span>
        );
      },
    }),
    forwardColumn.accessor('dport', {
      header: 'Internal Port',
      size: 120,
      cell: (info) => <span className="mono">{info.getValue()}</span>,
    }),
    forwardColumn.accessor('expiresIn', {
      header: 'Closes In',
      size: 110,
      cell: (info) => duration(info.getValue()),
    }),
  ], [nameOf]);
  const table = useReactTable({
    data: forwards,
    columns,
    getRowId: (f) => String(f.port),
    getCoreRowModel: getCoreRowModel(),
  });
  return (
    <SettingsCard title="Tunnel Forwards" icon={ArrowRightLeft} flush
                  actions={<IconHint icon={Cloud} label="Opened by Pulzr" />}>
      <DataTable table={table} fill="host" cellClassName={() => own.cell} />
    </SettingsCard>
  );
}

// RFC 1918 and the carrier-grade NAT range: an address a site router or a
// carrier hands out, which the internet cannot reach without a forward.
function isPrivate(address: string) {
  const [a, b] = address.split('.').map(Number);
  return a === 10 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 100 && b >= 64 && b <= 127);
}
