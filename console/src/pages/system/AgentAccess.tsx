import { useMemo, useState } from 'react';
import { Bot, Check, Copy, KeyRound } from 'lucide-react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { createColumnHelper, getCoreRowModel, useReactTable } from '@tanstack/react-table';
import { api } from '@/services/api';
import Section from '@/components/ui/Section';
import Button from '@/components/ui/Button';
import Dialog from '@/components/ui/Dialog';
import Notice from '@/components/ui/Notice';
import Segmented from '@/components/ui/Segmented';
import { TextField } from '@/components/ui/Field';
import Fact, { FactList } from '@/components/Fact';
import DataTable from '@/components/DataTable';
import Spinner from '@/components/ui/Spinner';
import ErrorState from '@/components/ErrorState';
import { duration } from '@/lib/format';
import styles from '../Pages.module.css';

/**
 * System > Agent Access: the gateway's MCP server (lib/mcp.uc) and the
 * tokens agents use with it. A token is shown once, when it is made; the
 * gateway keeps its hash. Read sees, Operate also changes what is not
 * destructive and works with LAN devices, Admin reaches everything, and the
 * root shell only where the gateway gives one (staff, or the local admin of
 * a gateway nobody has adopted).
 */
type Role = 'read' | 'operate' | 'admin';

interface Token {
  id: string;
  name: string;
  role: Role;
  created: number;
  by: string;
  used: number | null;
  expires: number | null;
}

const ROLES = [
  { value: 'read', label: 'Read' },
  { value: 'operate', label: 'Operate' },
  { value: 'admin', label: 'Admin' },
] as const;

const EXPIRY = [
  { value: '30', label: '30 Days' },
  { value: '90', label: '90 Days' },
  { value: '0', label: 'Never' },
] as const;

const ago = (t: number | null) => (t ? `${duration(Math.floor(Date.now() / 1000) - t)} ago` : 'Never');

function CopyText({ text }: { text: string }) {
  const [copied, setCopied] = useState(false);
  return (
    <span className={styles.status}>
      <span className="mono">{text}</span>
      {navigator.clipboard && (
        <Button onClick={() => void navigator.clipboard.writeText(text).then(() => setCopied(true))}>
          {copied ? <Check size={14} strokeWidth={2} /> : <Copy size={14} strokeWidth={2} />}
          {copied ? 'Copied' : 'Copy'}
        </Button>
      )}
    </span>
  );
}

export default function AgentAccess() {
  const access = useQuery({
    queryKey: ['agent-access'],
    queryFn: () => api.get<{ endpoint: string; shell: boolean; tools: number }>('/agent-access'),
  });
  const tokens = useQuery({
    queryKey: ['agent-tokens'],
    queryFn: () => api.get<{ tokens: Token[] }>('/agent-tokens'),
  });
  if (access.isLoading || tokens.isLoading) return <Spinner label="Reading agent access" />;
  if (access.isError) return <ErrorState error={access.error} onRetry={access.refetch} />;
  if (tokens.isError) return <ErrorState error={tokens.error} onRetry={tokens.refetch} />;
  const url = `${window.location.origin}${access.data!.endpoint}`;
  return (
    <div className="fade-in">
      <Section title="MCP Server" icon={Bot}>
        <FactList>
          <Fact label="Endpoint" value={<CopyText text={url} />} />
          <Fact label="Tools" value={String(access.data!.tools)} />
          <Fact label="Root Shell" value={access.data!.shell ? 'Available' : 'Pulzr staff only'} />
          <Fact label="Claude Code" value={
            <CopyText text={`claude mcp add --transport http pulzros ${url} --header "Authorization: Bearer <token>"`} />
          } />
        </FactList>
      </Section>
      <Tokens tokens={tokens.data!.tokens} />
    </div>
  );
}

const column = createColumnHelper<Token>();

function Tokens({ tokens }: { tokens: Token[] }) {
  const queryClient = useQueryClient();
  const [adding, setAdding] = useState(false);
  const revoke = useMutation({
    mutationFn: (id: string) => api.post('/agent-tokens/revoke', { id }),
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ['agent-tokens'] }),
  });
  const columns = useMemo(
    () => [
      column.accessor('name', { header: 'Name' }),
      column.accessor('role', { header: 'Role', size: 90, cell: (info) => ROLES.find((r) => r.value === info.getValue())?.label }),
      column.accessor('used', { header: 'Last Used', size: 120, cell: (info) => ago(info.getValue()) }),
      column.accessor('expires', {
        header: 'Expires', size: 120,
        cell: (info) => (info.getValue() ? `in ${duration(info.getValue()! - Math.floor(Date.now() / 1000))}` : 'Never'),
      }),
      column.display({
        id: 'revoke', header: '', size: 90,
        cell: (info) => <Button variant="danger" onClick={() => revoke.mutate(info.row.original.id)}>Revoke</Button>,
      }),
    ],
    [revoke],
  );
  const table = useReactTable({ data: tokens, columns, getRowId: (row) => row.id, getCoreRowModel: getCoreRowModel() });
  return (
    <Section title="Agent Tokens" icon={KeyRound} wide actions={<Button onClick={() => setAdding(true)}>Add</Button>}>
      {revoke.isError && <Notice tone="error">{(revoke.error as Error).message}</Notice>}
      {tokens.length > 0 ? (
        <DataTable table={table} fill="name" />
      ) : (
        <FactList>
          <Fact label="Tokens" value="None" />
        </FactList>
      )}
      {adding && <AddToken onClose={() => setAdding(false)} />}
    </Section>
  );
}

function AddToken({ onClose }: { onClose: () => void }) {
  const queryClient = useQueryClient();
  const [name, setName] = useState('');
  const [role, setRole] = useState<Role>('operate');
  const [days, setDays] = useState<'30' | '90' | '0'>('90');
  const make = useMutation({
    mutationFn: () => api.post<{ token: string }>('/agent-tokens', { name, role, days: Number(days) }),
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ['agent-tokens'] }),
  });
  return (
    <Dialog open size="compact" onClose={onClose} title="Add Agent Token">
      {make.data ? (
        <>
          <Notice tone="info">Shown once.</Notice>
          <FactList>
            <Fact label="Token" value={<CopyText text={make.data.token} />} />
          </FactList>
          <div className={styles.actions}>
            <Button variant="primary" onClick={onClose}>Done</Button>
          </div>
        </>
      ) : (
        <>
          {make.isError && <Notice tone="error">{(make.error as Error).message}</Notice>}
          <div className={styles.form}>
            <TextField label="Name" value={name} placeholder="Claude on my laptop" autoFocus
                       onChange={(event) => setName(event.target.value)} />
          </div>
          <div className={styles.options}>
            <Segmented aria-label="Role" value={role} options={[...ROLES]} onChange={setRole} />
          </div>
          <div className={styles.options}>
            <Segmented aria-label="Expires" value={days} options={[...EXPIRY]} onChange={setDays} />
          </div>
          <div className={styles.actions}>
            <Button variant="primary" loading={make.isPending} disabled={!name.trim()} onClick={() => make.mutate()}>
              Add
            </Button>
          </div>
        </>
      )}
    </Dialog>
  );
}
