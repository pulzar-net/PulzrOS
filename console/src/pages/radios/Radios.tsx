import { useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { Radios, type RadiosStatus, type WifiFailureInfo } from '@pulzr/ui/wifi';
import { api } from '@/services/api';
import type { AccessStatus, UplinksStatus } from '@/types';
import Spinner from '@/components/ui/Spinner';
import ErrorState from '@/components/ErrorState';
import type { useApplyChange } from '@/hooks/useApplyChange';
import { useVendor } from '@/lib/oui';
import { useWifiBackend } from './backend';

/**
 * The Wi-Fi part of the Network page: a card per radio, each hosting networks
 * or joining one, drawn by @pulzr/ui's Radios, which Pulzr Cloud's Wi-Fi page
 * draws too. Here a change is made at once, as the page's one
 * apply-with-undo (`change`): a wrong choice on a gateway whose only way home
 * is this Wi-Fi comes back on its own.
 */

type Change = ReturnType<typeof useApplyChange>;

export default function WifiSettings({ change, radio, onRadio }: {
  change: Change;
  /** The radio whose settings are open, from the page's diagram. */
  radio: string | null;
  onRadio: (radio: string | null) => void;
}) {
  const queryClient = useQueryClient();
  const [watchUntil, setWatchUntil] = useState(0);
  // Quick while a change settles, and while a handover runs: it can take two
  // minutes, longer than the change's own watch.
  const interval = () => (Date.now() < watchUntil
    || queryClient.getQueryData<RadiosStatus>(['radios'])?.handover?.state === 'joining' ? 3000 : 15_000);

  const radios = useQuery({
    queryKey: ['radios'],
    queryFn: () => api.get<RadiosStatus>('/radios'),
    refetchInterval: interval,
  });
  const access = useQuery({
    queryKey: ['access'],
    queryFn: () => api.get<AccessStatus>('/access/status'),
    refetchInterval: interval,
  });
  const detail = useQuery({
    queryKey: ['wifi-detail'],
    queryFn: () => api.get<{ failure?: WifiFailureInfo | null }>('/access/wifi'),
    refetchInterval: interval,
  });
  const backend = useWifiBackend(change);

  if (radios.isLoading) return <Spinner label="Reading the radios" />;
  if (radios.isError) return <ErrorState error={radios.error} onRetry={radios.refetch} />;

  const wifi = access.data?.wifi;
  return (
    <Radios
      backend={backend}
      status={radios.data!}
      reach={(iface) => (iface === 'wwifi' && wifi?.configured && wifi.up ? wifi.uplink : undefined)}
      failure={wifi?.configured && !wifi.up ? detail.data?.failure : null}
      ClientName={ClientName}
      open={radio}
      onOpen={onRadio}
      onSent={() => {
        setWatchUntil(Date.now() + 60_000);
        window.setTimeout(() => {
          for (const key of ['radios', 'access', 'wifi-detail']) queryClient.invalidateQueries({ queryKey: [key] });
        }, 3000);
      }}
    />
  );
}

/** A client's maker from its MAC, looked up only while the uplink is not metered. */
function ClientName({ mac }: { mac: string }) {
  const uplinks = useQuery({
    queryKey: ['uplinks'],
    queryFn: () => api.get<UplinksStatus>('/uplinks/status'),
    staleTime: 30_000,
    retry: false,
  });
  const active = uplinks.data?.uplinks.find((u) => u.iface === uplinks.data?.active);
  const vendor = useVendor(mac, active !== undefined && !active.metered);
  return <>{vendor && 'name' in vendor ? vendor.name : vendor && 'private' in vendor ? 'Private Address' : ''}</>;
}
