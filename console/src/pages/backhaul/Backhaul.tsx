import { useState } from 'react';
import { Link } from 'react-router';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { ArrowDown, ArrowUp, Gauge } from 'lucide-react';
import { UplinkOrder, type OrderedUplink, type UplinkColumn } from '@pulzr/ui';
import type { RadiosStatus } from '@pulzr/ui/wifi';
import { api } from '@/services/api';
import type {
  AccessStatus,
  BackhaulStatus,
  NetworkStatus,
  PortsStatus,
  SpeedResult,
  SpeedtestStatus,
  UplinkIface,
  UplinksStatus,
} from '@/types';
import Badge from '@/components/ui/Badge';
import Button from '@/components/ui/Button';
import Dialog from '@/components/ui/Dialog';
import Notice from '@/components/ui/Notice';
import Spinner from '@/components/ui/Spinner';
import ErrorState from '@/components/ErrorState';
import ApplyChangeNotice from '@/components/ApplyChangeNotice';
import { useApplyChange, type Pending } from '@/hooks/useApplyChange';
import { useFeatures } from '@/hooks/useFeatures';
import { useCellular } from '@/hooks/useCellular';
import { duration } from '@/lib/format';
import { uplinkRows, type LinkRow } from '@/lib/uplinks';
import ManagementTunnel from './ManagementTunnel';
import Tracking from './Tracking';
import styles from './Backhaul.module.css';

/**
 * Every backhaul connection on one card (@pulzr/ui's UplinkOrder, which Pulzr
 * Cloud's Backhaul draws too), in the order failover tries them, each the way
 * into its own settings page. Dragging one sets the order.
 *
 * The order is pulzr-uplinks' (POST /uplinks/order), the one that sets each
 * uplink's route metric and that tracking ranks on; scripts/test-router.sh
 * posts this page's body through the console API and checks the tracker
 * fails over in that order. It is applied like any uplink change, so an order
 * that cuts this browser off is undone unless it reaches the gateway again.
 *
 * A board without failover has fixed paths, Ethernet then WiFi then
 * cellular, so there is nothing to drag, and no Tracking card under it.
 *
 * One page since 29 Nov 2026 (owner): the order, Tracking and the management
 * tunnel. Each uplink's own settings are Network's (WAN, WiFi, Cellular), and
 * its row links there.
 *
 * Each row can run a speed test of that connection alone, whatever its place
 * in the order: pulzr-speedtest binds the test to the uplink's own device and
 * changes no route. A metered one asks first, with the data it will cost.
 */

export default function Backhaul() {
  const features = useFeatures();
  const failover = features.has('failover');
  const cellular = useCellular();
  const queryClient = useQueryClient();
  const change = useApplyChange();

  const order = useQuery({
    queryKey: ['uplinks'],
    queryFn: () => api.get<UplinksStatus>('/uplinks/status'),
    refetchInterval: 10_000,
    enabled: failover,
  });
  const paths = useQuery({
    queryKey: ['backhaul'],
    queryFn: () => api.get<BackhaulStatus>('/network/backhaul'),
    refetchInterval: 15_000,
  });
  const ports = useQuery({
    queryKey: ['ports'],
    queryFn: () => api.get<PortsStatus>('/ports/status'),
    refetchInterval: 15_000,
  });
  const access = useQuery({
    queryKey: ['access'],
    queryFn: () => api.get<AccessStatus>('/access/status'),
    refetchInterval: 15_000,
    enabled: features.has('wifi'),
  });
  const radios = useQuery({
    queryKey: ['radios'],
    queryFn: () => api.get<RadiosStatus>('/radios'),
    refetchInterval: 15_000,
    enabled: features.has('wifi'),
  });
  const network = useQuery({
    queryKey: ['network-status'],
    queryFn: () => api.get<NetworkStatus>('/network/status'),
    refetchInterval: 15_000,
    enabled: features.has('cellular'),
  });

  const speedtests = features.has('speedtest');
  const speed = useQuery({
    queryKey: ['speedtest'],
    queryFn: () => api.get<SpeedtestStatus>('/speedtest/status'),
    refetchInterval: (query) => (query.state.data?.running ? 3000 : 30_000),
    enabled: speedtests,
  });
  const runTest = useMutation({
    mutationFn: (body: { iface: string; metered: boolean }) => api.post('/speedtest/run', body),
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ['speedtest'] }),
  });
  // The metered connection whose cost is being asked about.
  const [confirm, setConfirm] = useState<LinkRow | null>(null);

  const refresh = () => {
    queryClient.invalidateQueries({ queryKey: ['uplinks'] });
    queryClient.invalidateQueries({ queryKey: ['backhaul'] });
  };
  const save = useMutation({
    mutationFn: (next: UplinkIface[]) =>
      api.post<UplinksStatus & { pending?: Pending }>('/uplinks/order', { order: next }),
    onSuccess: ({ pending, ...status }) => {
      queryClient.setQueryData(['uplinks'], status);
      change.watch(pending);
      refresh();
    },
  });

  const loading = failover ? order.isLoading : paths.isLoading;
  const failed = failover ? order : paths;
  if (features.loading || loading) return <Spinner label="Reading the uplinks" />;
  if (failed.isError) return <ErrorState error={failed.error} onRetry={failed.refetch} />;

  const rows = uplinkRows(
    {
      paths: paths.data,
      order: failover ? order.data : undefined,
      ports: ports.data,
      access: access.data,
      network: network.data,
      radios: radios.data,
      cellular: cellular.shown,
    },
    features,
  );
  const busy = save.isPending || change.phase === 'confirming';

  // The order card shows only the rows drawn: an uplink left off the list
  // (cellular with no modem in) keeps its place, the dropped order filling
  // the places of the ones shown.
  const reorder = (keys: string[]) => {
    const visible = new Set(keys);
    const queue = [...keys];
    const full = order.data?.order ?? (keys as UplinkIface[]);
    return save.mutateAsync(full.map((key) => (visible.has(key) ? queue.shift()! : key)) as UplinkIface[])
      .catch(() => undefined);
  };

  const latest = new Map<string, SpeedResult>();
  for (const r of speed.data?.history ?? []) if (r.test === 'direct' && r.iface) latest.set(r.iface, r);
  const running = speed.data?.running ?? null;
  const now = Math.floor(Date.now() / 1000);
  const cost = confirm && speed.data?.metered.find((m) => m.iface === confirm.iface);
  const test = (row: LinkRow) => {
    if (!row.iface) return;
    if (row.metered) setConfirm(row);
    else runTest.mutate({ iface: row.iface, metered: false });
  };

  const mutationError = (save.error ?? runTest.error) as Error | null;
  const anyUp = failover ? !!order.data?.active : rows.some((row) => row.active);

  return (
    <div className="fade-in">
      <ApplyChangeNotice change={change} />
      {!anyUp && <Notice tone="error">No uplink is up.</Notice>}

      {mutationError && <Notice tone="error">{mutationError.message}</Notice>}
      <UplinkOrder
        rows={rows.map((row): OrderedUplink => {
          const u = row.uplink;
          return {
            key: row.key,
            name: row.name,
            icon: row.icon,
            active: row.active,
            metered: row.metered,
            state: <Badge tone={row.tone}>{row.state}</Badge>,
            since: u?.state === 'offline' && u.since ? duration(now - u.since) : null,
            to: row.to,
            cells: {
              link: row.link,
              signal: row.signal,
              address: row.address && (
                <>{row.address}{row.addressing && <span className={styles.dim}> {row.addressing}</span>}</>
              ),
              speed: row.iface && latest.get(row.iface) ? <SpeedLine result={latest.get(row.iface)!} /> : null,
              checked: u?.checkedAt ? `${duration(Math.max(0, now - u.checkedAt))} ago` : null,
            },
            action: speedtests && (
              <SpeedButton
                row={row}
                testing={!!running && (running.iface ? running.iface === row.iface : !row.metered && row.tone !== 'neutral')}
                // One test at a time, and only out of a connection that is up.
                disabled={!!running || runTest.isPending || !row.iface || row.state === 'Down' || row.state === 'No modem'
                  || row.uplink?.state === 'portal'}
                onTest={() => test(row)}
              />
            ),
          };
        })}
        columns={columns(speedtests, failover)}
        sortable={failover}
        numbered={failover}
        disabled={busy}
        onOrder={reorder}
        link={Link}
        actions={speedtests}
      />

      {failover && <Tracking change={change} />}

      <ManagementTunnel />

      <Dialog
        open={!!confirm}
        onClose={() => setConfirm(null)}
        title={`Speed test over ${confirm?.name ?? ''}`}
        size="compact"
        footer={
          <>
            <Button onClick={() => setConfirm(null)}>Cancel</Button>
            <Button
              variant="primary"
              onClick={() => {
                if (confirm?.iface) runTest.mutate({ iface: confirm.iface, metered: true });
                setConfirm(null);
              }}
            >
              Run
            </Button>
          </>
        }
      >
        {cost
          ? `About ${cost.estimateMB} MB of billed data, ${cost.seconds} s each way${cost.from === 'last test' ? ', from its last test' : ''}.`
          : 'Billed data.'}
      </Dialog>

    </div>
  );
}

// Connection, Link, Signal, Address, Speed, Checked, State: the speed and
// checked columns only on a board that has them.
const columns = (speedtests: boolean, failover: boolean): UplinkColumn[] => [
  { id: 'link', header: 'Link', width: 'minmax(90px, 1fr)' },
  { id: 'signal', header: 'Signal', width: '72px', optional: true },
  { id: 'address', header: 'Address', width: '140px', optional: true, mono: true },
  ...(speedtests ? [{ id: 'speed', header: 'Speed', width: '200px', optional: true }] : []),
  ...(failover ? [{ id: 'checked', header: 'Checked', width: '90px', optional: true }] : []),
];

function SpeedButton({ row, testing, disabled, onTest }: {
  row: LinkRow;
  testing: boolean;
  disabled: boolean;
  onTest: () => void;
}) {
  return (
    <Button
      className={styles.test}
      aria-label={`Test the speed of ${row.name}`}
      title="Speed test"
      loading={testing}
      disabled={disabled}
      onClick={onTest}
    >
      {!testing && <Gauge size={14} strokeWidth={2} />}
    </Button>
  );
}

/** The connection's last speed test: down, up, ping and how long ago. */
function SpeedLine({ result: r }: { result: SpeedResult }) {
  const ago = duration(Math.max(0, Math.floor(Date.now() / 1000) - r.at));
  if (r.error) return <span className={styles.detail}>Speed test {ago} ago: {r.error}</span>;
  return (
    <span className={`${styles.detail} ${styles.speed}`}>
      <ArrowDown size={11} strokeWidth={2.4} />{r.downloadMbps?.toFixed(1)}
      <ArrowUp size={11} strokeWidth={2.4} />{r.uploadMbps?.toFixed(1)} Mb/s
      {r.pingMs != null && <> · {Math.round(r.pingMs)} ms</>} · {ago} ago
    </span>
  );
}
