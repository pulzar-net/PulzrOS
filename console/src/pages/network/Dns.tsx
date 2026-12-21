import { useMemo, useState } from 'react';
import { Globe, Pencil, Plus, RefreshCw, ShieldAlert, Tags } from 'lucide-react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { createColumnHelper, getCoreRowModel, getSortedRowModel, useReactTable } from '@tanstack/react-table';
import {
  copyItem, Dialog, IconHint, removeItem, SettingsCard, SettingsList, SettingsRow, StatusDot, Switch, useContextMenu,
} from '@pulzr/ui';
import { api } from '@/services/api';
import type { DdnsStatus, DnsStatus } from '@/types';
import Button from '@/components/ui/Button';
import Notice from '@/components/ui/Notice';
import Segmented from '@/components/ui/Segmented';
import { SelectField, TextField } from '@/components/ui/Field';
import DataTable from '@/components/DataTable';
import Spinner from '@/components/ui/Spinner';
import ErrorState from '@/components/ErrorState';
import ApplyChangeNotice from '@/components/ApplyChangeNotice';
import { useApplyChange, type Pending } from '@/hooks/useApplyChange';
import { duration } from '@/lib/format';
import { useUplinkNames } from '@/lib/names';
import { ipOrder } from './Lan';
import own from './Dns.module.css';

/**
 * The resolver the gateway and its LAN use (pulzr-dns), a settings card per
 * part: upstream servers, local names, rebind protection, dynamic DNS. Each
 * card says what it is set to; changing it opens a dialog, and each applies
 * on its own.
 *
 * pulzr-dns refuses a name under a Pulzr domain and a server list that
 * cannot resolve Pulzr; its message is shown as it comes. Everything here is
 * in UCI dhcp, which is what Pulzr's `dns` op reads.
 *
 * Dynamic DNS is the customer's own name in their own Cloudflare zone, for
 * ports forwarded on the uplinks. The token is write-only here: the gateway
 * says whether one is set and never what it is.
 */

type Host = DnsStatus['hosts'][number];

const UPSTREAM = [
  { value: 'auto', label: 'Automatic' },
  { value: 'custom', label: 'Custom' },
] as const;

const list = (text: string) => text.split(/[\s,]+/).map((s) => s.trim()).filter(Boolean);

type Open = 'upstream' | 'rebind' | 'ddns' | { name: Host | 'new' } | { remove: Host } | null;

export default function Dns() {
  const queryClient = useQueryClient();
  const change = useApplyChange();
  const [open, setOpen] = useState<Open>(null);
  const dns = useQuery({
    queryKey: ['dns'],
    queryFn: () => api.get<DnsStatus>('/dns/status'),
  });
  const refresh = () => queryClient.invalidateQueries({ queryKey: ['dns'] });
  const close = () => setOpen(null);

  if (dns.isLoading) return <Spinner label="Reading DNS" />;
  if (dns.isError) return <ErrorState error={dns.error} onRetry={dns.refetch} />;

  const state = dns.data!;
  return (
    <div className="fade-in">
      <ApplyChangeNotice change={change} />
      <SettingsList>
        <SettingsCard title="Upstream" icon={Globe}
                      actions={<IconHint icon={Pencil} label="Edit" size={14} onClick={() => setOpen('upstream')} />}>
          <SettingsRow label="Servers" onClick={() => setOpen('upstream')}>
            {state.upstream.mode === 'auto' ? 'Automatic' : 'Custom'}
          </SettingsRow>
          <SettingsRow label={state.upstream.mode === 'auto' ? 'From the Uplinks' : 'Addresses'} mono>
            {state.upstream.servers.join(', ')}
          </SettingsRow>
        </SettingsCard>

        <Names hosts={state.hosts} onOpen={setOpen} />

        <Rebind state={state} onChanged={refresh} onEdit={() => setOpen('rebind')} />

        {state.ddns && <Ddns ddns={state.ddns} onEdit={() => setOpen('ddns')} />}
      </SettingsList>

      {open === 'upstream' && (
        <UpstreamDialog state={state} onClose={close}
                        onApplied={(pending) => { change.watch(pending); refresh(); close(); }} />
      )}
      {open === 'rebind' && <RebindDialog state={state} onClose={close} onApplied={() => { refresh(); close(); }} />}
      {open === 'ddns' && state.ddns && (
        <DdnsDialog ddns={state.ddns} onClose={close} onApplied={() => { refresh(); close(); }} />
      )}
      {open && typeof open === 'object' && 'name' in open && (
        <NameDialog host={open.name === 'new' ? null : open.name} hosts={state.hosts} onClose={close}
                    onChanged={() => { refresh(); close(); }} />
      )}
      {open && typeof open === 'object' && 'remove' in open && (
        <RemoveName host={open.remove} onClose={close} onChanged={() => { refresh(); close(); }} />
      )}
    </div>
  );
}

function UpstreamDialog({ state, onClose, onApplied }: {
  state: DnsStatus;
  onClose: () => void;
  onApplied: (pending?: Pending) => void;
}) {
  const [mode, setMode] = useState<'auto' | 'custom'>(state.upstream.mode);
  const [servers, setServers] = useState(state.upstream.mode === 'custom' ? state.upstream.servers.join(', ') : '');
  const apply = useMutation({
    mutationFn: () =>
      api.post<{ pending?: Pending }>('/dns/upstream', { servers: mode === 'auto' ? [] : list(servers) }),
    onSuccess: (answer) => onApplied(answer.pending),
  });
  return (
    <Dialog width="sm" title="Upstream" onClose={onClose}
            footer={<DialogButtons onClose={onClose} pending={apply.isPending} onSave={() => apply.mutate()}
                                   disabled={mode === 'custom' && list(servers).length === 0} />}>
      {apply.isError && <Notice tone="error">{(apply.error as Error).message}</Notice>}
      <div className={own.control}>
        <Segmented aria-label="Upstream servers" value={mode} options={[...UPSTREAM]} onChange={setMode} />
      </div>
      {mode === 'custom' && (
        <TextField label="Servers" mono value={servers} placeholder="1.1.1.1, 9.9.9.9"
                   onChange={(event) => setServers(event.target.value)} />
      )}
    </Dialog>
  );
}

const column = createColumnHelper<Host>();

function Names({ hosts, onOpen }: { hosts: Host[]; onOpen: (open: Open) => void }) {
  const menu = useContextMenu<Host>((h) => [
    { label: 'Edit…', icon: Pencil, onSelect: () => onOpen({ name: h }) },
    copyItem('Name', h.name),
    removeItem(() => onOpen({ remove: h })),
  ]);
  const columns = useMemo(() => [
    column.accessor('name', { header: 'Name', cell: (info) => <span className="mono">{info.getValue()}</span> }),
    column.accessor((h) => ipOrder(h.ip), {
      id: 'ip',
      header: 'Address',
      size: 160,
      cell: (info) => <span className="mono">{info.row.original.ip}</span>,
    }),
  ], []);
  const table = useReactTable({
    data: hosts,
    columns,
    initialState: { sorting: [{ id: 'name', desc: false }] },
    getRowId: (row) => row.name,
    getCoreRowModel: getCoreRowModel(),
    getSortedRowModel: getSortedRowModel(),
  });

  return (
    <SettingsCard title="Local Names" icon={Tags} flush
                  actions={<IconHint icon={Plus} label="Add Local Name" size={15} onClick={() => onOpen({ name: 'new' })} />}>
      {hosts.length > 0 ? (
        <DataTable table={table} fill="name" onRowClick={(row) => onOpen({ name: row.original })}
                   rowProps={(row) => menu.bind(row.original)} />
      ) : (
        <div className={own.empty}>None</div>
      )}
      {menu.menu}
    </SettingsCard>
  );
}

function NameDialog({ host, hosts, onClose, onChanged }: {
  host: Host | null;
  hosts: Host[];
  onClose: () => void;
  onChanged: () => void;
}) {
  const [name, setName] = useState(host?.name ?? '');
  const [ip, setIp] = useState(host?.ip ?? '');
  const taken = name.trim() !== host?.name && hosts.some((h) => h.name === name.trim());

  const save = useMutation({
    mutationFn: async () => {
      // A renamed entry is a new name and the old one removed, in that
      // order, so a refused new name leaves the old one in place.
      await api.post('/dns/host', { name: name.trim(), ip: ip.trim() });
      if (host && name.trim() !== host.name) await api.post('/dns/host', { name: host.name, ip: null });
    },
    onSuccess: onChanged,
  });

  return (
    <Dialog width="sm" title={host ? host.name : 'Add Local Name'} onClose={onClose}
            footer={<DialogButtons onClose={onClose} pending={save.isPending} onSave={() => save.mutate()}
                                   disabled={!name.trim() || !ip.trim() || taken} />}>
      {save.isError && <Notice tone="error">{(save.error as Error).message}</Notice>}
      {taken && <Notice tone="warning">{name.trim()} exists.</Notice>}
      <TextField label="Name" mono value={name} placeholder="nas" onChange={(e) => setName(e.target.value)} />
      <TextField label="Address" mono value={ip} placeholder="192.168.70.20" onChange={(e) => setIp(e.target.value)} />
    </Dialog>
  );
}

function RemoveName({ host, onClose, onChanged }: { host: Host; onClose: () => void; onChanged: () => void }) {
  const remove = useMutation({
    mutationFn: () => api.post('/dns/host', { name: host.name, ip: null }),
    onSuccess: onChanged,
  });
  return (
    <Dialog width="sm" title={`Remove ${host.name}?`} onClose={onClose}
            footer={
              <>
                <Button onClick={onClose}>Cancel</Button>
                <Button variant="danger" loading={remove.isPending} onClick={() => remove.mutate()}>Remove</Button>
              </>
            }>
      {remove.isError ? <Notice tone="error">{(remove.error as Error).message}</Notice>
        : <span className="mono">{host.ip}</span>}
    </Dialog>
  );
}

function Rebind({ state, onChanged, onEdit }: { state: DnsStatus; onChanged: () => void; onEdit: () => void }) {
  const toggle = useMutation({
    mutationFn: (on: boolean) => api.post('/dns/rebind', { protection: on, allowed: on ? state.rebind.allowed : [] }),
    onSuccess: onChanged,
  });
  const on = state.rebind.protection;
  return (
    <SettingsCard title="Rebind Protection" icon={ShieldAlert}
                  actions={<Switch checked={on} disabled={toggle.isPending} aria-label="Rebind protection"
                                   onChange={(next) => toggle.mutate(next)} />}>
      {toggle.isError && <div className={own.notice}><Notice tone="error">{(toggle.error as Error).message}</Notice></div>}
      {on && (
        <SettingsRow label="Allowed Domains" mono onClick={onEdit}>{state.rebind.allowed.join(', ')}</SettingsRow>
      )}
    </SettingsCard>
  );
}

function RebindDialog({ state, onClose, onApplied }: { state: DnsStatus; onClose: () => void; onApplied: () => void }) {
  const [allowed, setAllowed] = useState(state.rebind.allowed.join(', '));
  const apply = useMutation({
    mutationFn: () => api.post('/dns/rebind', { protection: true, allowed: list(allowed) }),
    onSuccess: onApplied,
  });
  return (
    <Dialog width="sm" title="Rebind Protection" onClose={onClose}
            footer={<DialogButtons onClose={onClose} pending={apply.isPending} onSave={() => apply.mutate()} />}>
      {apply.isError && <Notice tone="error">{(apply.error as Error).message}</Notice>}
      <TextField label="Allowed Domains" mono value={allowed} placeholder="corp.local"
                 onChange={(event) => setAllowed(event.target.value)} />
    </Dialog>
  );
}

function Ddns({ ddns, onEdit }: { ddns: DdnsStatus; onEdit: () => void }) {
  const uplinkName = useUplinkNames();
  const now = Math.floor(Date.now() / 1000);
  return (
    <SettingsCard title="Dynamic DNS" icon={RefreshCw}
                  actions={
                    <>
                      {ddns.enabled && (ddns.error
                        ? <StatusDot tone="bad">Failing</StatusDot>
                        : ddns.address ? <StatusDot tone="ok">Registered</StatusDot>
                          : <StatusDot tone="warn">Not Registered</StatusDot>)}
                      <IconHint icon={Pencil} label="Edit" size={14} onClick={onEdit} />
                    </>
                  }>
      {ddns.enabled && ddns.error && <div className={own.notice}><Notice tone="error">{ddns.error}</Notice></div>}
      <SettingsRow label="Dynamic DNS" onClick={onEdit}>{ddns.enabled ? 'On' : 'Off'}</SettingsRow>
      {ddns.enabled && (
        <>
          <SettingsRow label="Name" mono onClick={onEdit}>{ddns.name}</SettingsRow>
          <SettingsRow label="Zone" mono onClick={onEdit}>{ddns.zone}</SettingsRow>
          <SettingsRow label="Uplink" onClick={onEdit}>{ddns.uplink && uplinkName(ddns.uplink)}</SettingsRow>
          <SettingsRow label="Address" mono>{ddns.address}</SettingsRow>
          <SettingsRow label="Updated">{ddns.updated ? `${duration(now - ddns.updated)} ago` : null}</SettingsRow>
        </>
      )}
    </SettingsCard>
  );
}

const SWITCH = [
  { value: 'on', label: 'On' },
  { value: 'off', label: 'Off' },
] as const;

function DdnsDialog({ ddns, onClose, onApplied }: { ddns: DdnsStatus; onClose: () => void; onApplied: () => void }) {
  const uplinkName = useUplinkNames();
  const [on, setOn] = useState<'on' | 'off'>(ddns.enabled ? 'on' : 'off');
  const [name, setName] = useState(ddns.name ?? '');
  const [zone, setZone] = useState(ddns.zone ?? '');
  const [uplink, setUplink] = useState(ddns.uplink ?? ddns.uplinks[0] ?? '');
  const [token, setToken] = useState('');

  const apply = useMutation({
    mutationFn: () =>
      api.post('/dns/ddns', on === 'off'
        ? { enabled: false }
        : { name: name.trim(), zone: zone.trim(), uplink, token: token.trim() || undefined }),
    onSuccess: onApplied,
  });

  return (
    <Dialog width="sm" title="Dynamic DNS" onClose={onClose}
            footer={<DialogButtons onClose={onClose} pending={apply.isPending} onSave={() => apply.mutate()}
                                   disabled={on === 'on' && (!name.trim() || !zone.trim() || !uplink
                                     || (!ddns.tokenSet && !token.trim()))} />}>
      {apply.isError && <Notice tone="error">{(apply.error as Error).message}</Notice>}
      <div className={own.control}>
        <Segmented aria-label="Dynamic DNS" value={on} options={[...SWITCH]} onChange={setOn} />
      </div>
      {on === 'on' && (
        <>
          <TextField label="Name" mono value={name} placeholder="cameras.example.com"
                     onChange={(event) => setName(event.target.value)} />
          <TextField label="Zone" mono value={zone} placeholder="example.com"
                     onChange={(event) => setZone(event.target.value)} />
          <SelectField label="Uplink" value={uplink} onChange={setUplink}
                       options={ddns.uplinks.map((u) => ({ value: u, label: uplinkName(u) }))} />
          <TextField label="Cloudflare API Token" mono type="password" autoComplete="off" value={token}
                     placeholder={ddns.tokenSet ? 'Set' : ''} onChange={(event) => setToken(event.target.value)} />
        </>
      )}
    </Dialog>
  );
}

function DialogButtons({ onClose, onSave, pending, disabled }: {
  onClose: () => void;
  onSave: () => void;
  pending: boolean;
  disabled?: boolean;
}) {
  return (
    <>
      <Button onClick={onClose}>Cancel</Button>
      <Button variant="primary" loading={pending} disabled={disabled} onClick={onSave}>Save</Button>
    </>
  );
}
