import { useMemo, useState } from 'react';
import { Download, FileSearch, Radar } from 'lucide-react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { createColumnHelper, getCoreRowModel, useReactTable } from '@tanstack/react-table';
import { api } from '@/services/api';
import Section from '@/components/ui/Section';
import Button from '@/components/ui/Button';
import Dialog from '@/components/ui/Dialog';
import Notice from '@/components/ui/Notice';
import Segmented from '@/components/ui/Segmented';
import { SelectField, TextField } from '@/components/ui/Field';
import Fact, { FactList } from '@/components/Fact';
import DataTable from '@/components/DataTable';
import Spinner from '@/components/ui/Spinner';
import ErrorState from '@/components/ErrorState';
import { bytes, duration } from '@/lib/format';
import { useLanStatus } from './Lan';
import styles from '../Pages.module.css';

/**
 * Network > Captures: tcpdump on the LAN while a device does something, its
 * app or its button, to see what drives it (lib/devtools.uc). The same
 * captures an agent makes through the MCP server's capture tools, and
 * app.pulzr.net shows them through the tunnel.
 */
interface Capture {
  id: string;
  interface: string;
  filter: string | null;
  seconds: number;
  packets: number;
  started: number;
  by: string;
  bytes: number;
  running: boolean;
  tcpdump?: string;
}

const PROTOCOLS = [
  { value: '', label: 'Any' },
  { value: 'tcp', label: 'TCP' },
  { value: 'udp', label: 'UDP' },
] as const;

export default function Captures() {
  const queryClient = useQueryClient();
  const list = useQuery({
    queryKey: ['captures'],
    queryFn: () => api.get<{ captures: Capture[] }>('/lan/captures'),
    refetchInterval: (query) => (query.state.data?.captures.some((c) => c.running) ? 2_000 : 15_000),
  });
  const lan = useLanStatus();
  const [reading, setReading] = useState<Capture | null>(null);
  const refresh = () => queryClient.invalidateQueries({ queryKey: ['captures'] });

  if (list.isLoading) return <Spinner label="Reading the captures" />;
  if (list.isError) return <ErrorState error={list.error} onRetry={list.refetch} />;
  const captures = list.data!.captures;
  const clients = (lan.data?.clients ?? []).filter((c) => c.ip);
  return (
    <div className="fade-in">
      <Start running={captures.some((c) => c.running)} clients={clients} onStarted={refresh} />
      <List captures={captures} onRead={setReading} onChanged={refresh} />
      {reading && <Reader capture={reading} onClose={() => setReading(null)} />}
    </div>
  );
}

function Start({ running, clients, onStarted }: {
  running: boolean;
  clients: { ip: string | null; hostname: string | null; mac: string }[];
  onStarted: () => void;
}) {
  const [address, setAddress] = useState('');
  const [port, setPort] = useState('');
  const [protocol, setProtocol] = useState<'' | 'tcp' | 'udp'>('');
  const [seconds, setSeconds] = useState('60');
  const start = useMutation({
    mutationFn: () => api.post('/lan/captures', {
      address: address || undefined, port: Number(port) || undefined, protocol: protocol || undefined,
      seconds: Number(seconds) || 60,
    }),
    onSuccess: onStarted,
  });
  return (
    <Section title="New Capture" icon={Radar}>
      {start.isError && <Notice tone="error">{(start.error as Error).message}</Notice>}
      <div className={styles.form}>
        <SelectField
          label="Device"
          value={address}
          onChange={setAddress}
          options={[{ value: '', label: 'Every device' },
                    ...clients.map((c) => ({ value: c.ip!, label: [c.hostname, c.ip].filter(Boolean).join(' ') }))]}
        />
        <TextField label="Port" mono inputMode="numeric" value={port} placeholder="Any"
                   onChange={(event) => setPort(event.target.value)} />
        <TextField label="Seconds" mono inputMode="numeric" value={seconds}
                   onChange={(event) => setSeconds(event.target.value)} />
      </div>
      <div className={styles.options}>
        <Segmented aria-label="Protocol" value={protocol} options={[...PROTOCOLS]} onChange={setProtocol} />
      </div>
      <div className={styles.actions}>
        <Button variant="primary" loading={start.isPending} disabled={running} onClick={() => start.mutate()}>
          Start
        </Button>
      </div>
    </Section>
  );
}

const column = createColumnHelper<Capture>();

function List({ captures, onRead, onChanged }: {
  captures: Capture[];
  onRead: (c: Capture) => void;
  onChanged: () => void;
}) {
  const act = useMutation({
    mutationFn: ({ what, id }: { what: 'stop' | 'delete'; id: string }) => api.post(`/lan/captures/${what}`, { id }),
    onSuccess: onChanged,
  });
  const columns = useMemo(
    () => [
      column.accessor('started', {
        header: 'Started',
        size: 120,
        cell: (info) => `${duration(Math.floor(Date.now() / 1000) - info.getValue())} ago`,
      }),
      column.accessor('filter', {
        header: 'Filter',
        cell: (info) => <span className="mono">{info.getValue() ?? 'everything'}</span>,
      }),
      column.accessor('interface', { header: 'Interface', size: 100, cell: (info) => <span className="mono">{info.getValue()}</span> }),
      column.accessor('bytes', { header: 'Size', size: 90, cell: (info) => bytes(info.getValue()) }),
      column.accessor('running', { header: 'State', size: 90, cell: (info) => (info.getValue() ? 'Running' : 'Done') }),
      column.display({
        id: 'actions',
        header: '',
        size: 260,
        cell: (info) => {
          const c = info.row.original;
          return (
            <span className={styles.status}>
              {c.running ? (
                <Button onClick={() => act.mutate({ what: 'stop', id: c.id })}>Stop</Button>
              ) : (
                <>
                  <Button onClick={() => onRead(c)}><FileSearch size={14} strokeWidth={2} />Read</Button>
                  <a className={styles.linkButton} href={`/api/lan/captures/download?id=${c.id}`} download>
                    <Download size={14} strokeWidth={2} />pcap
                  </a>
                  <Button variant="danger" onClick={() => act.mutate({ what: 'delete', id: c.id })}>Delete</Button>
                </>
              )}
            </span>
          );
        },
      }),
    ],
    [act, onRead],
  );
  const table = useReactTable({ data: captures, columns, getRowId: (row) => row.id, getCoreRowModel: getCoreRowModel() });
  return (
    <Section title="Captures" icon={FileSearch} wide>
      {act.isError && <Notice tone="error">{(act.error as Error).message}</Notice>}
      {captures.length > 0 ? (
        <DataTable table={table} fill="filter" />
      ) : (
        <FactList>
          <Fact label="Captures" value="None" />
        </FactList>
      )}
    </Section>
  );
}

function Reader({ capture, onClose }: { capture: Capture; onClose: () => void }) {
  const [hex, setHex] = useState(false);
  const read = useQuery({
    queryKey: ['capture', capture.id, hex],
    queryFn: () => api.post<{ text: string; truncated: boolean }>('/lan/captures/read', { id: capture.id, hex, limit: 500 }),
  });
  return (
    <Dialog open onClose={onClose} title={capture.filter ?? 'Every Device'}
            actions={<Segmented aria-label="View" value={hex ? 'hex' : 'packets'}
                                options={[{ value: 'packets', label: 'Packets' }, { value: 'hex', label: 'Bytes' }]}
                                onChange={(v) => setHex(v === 'hex')} />}>
      {read.isLoading && <Spinner label="Reading the capture" />}
      {read.isError && <Notice tone="error">{(read.error as Error).message}</Notice>}
      {read.data && <pre className={styles.pre}>{read.data.text || 'No packets.'}</pre>}
    </Dialog>
  );
}
