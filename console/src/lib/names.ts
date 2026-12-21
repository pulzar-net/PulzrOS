/** What the gateway's uplinks are called, by @pulzr/ui's interfaceNames: the
    one rule Pulzr Cloud's gateway pages use too, so a WAN jack, "Wi-Fi 5 GHz"
    and "Cellular" read the same in both consoles. Wi-Fi is named by its band,
    which only /radios knows; a second uplink on one band numbers both. */

import { useMemo } from 'react';
import { useQuery } from '@tanstack/react-query';
import { interfaceNames, portName, type Nameable } from '@pulzr/ui';
import { api } from '@/services/api';
import type { UplinkIface, UplinksStatus } from '@/types';
import type { RadiosStatus } from '@/pages/radios/model';

const KIND: Record<string, Nameable['kind']> = { wwan: 'cellular', usbwan: 'usb-cellular' };

/** A wired uplink's port from its netifd name when the status gave none:
    wan_lan1 is lan1, wan_wan_20 is wan.20, wan the single board's Ethernet. */
const portOf = (iface: string) => (iface === 'wan' ? null : iface.replace(/^wan_/, '').replace(/_(\d+)$/, '.$1'));

export type UplinkNamer = (iface: UplinkIface, device?: string | null) => string;

export function uplinkNamer(uplinks: UplinksStatus | undefined, radios: RadiosStatus | undefined): UplinkNamer {
  const band = (iface: string) => {
    const radio = radios?.uplinks.find((u) => u.iface === iface)?.radio;
    return radios?.radios.find((r) => r.id === radio)?.band ?? null;
  };
  const names = interfaceNames((uplinks?.uplinks ?? []).map((u) => ({
    id: u.iface,
    kind: u.kind,
    device: u.kind === 'ethernet' ? (u.device ?? portOf(u.iface)) : null,
    band: u.kind === 'wifi' ? band(u.iface) : null,
  })));
  return (iface, device) => {
    const known = names.get(iface);
    if (known) return known;
    // An uplink the status does not list (a speed test from before it was removed).
    const kind = KIND[iface] ?? (iface.startsWith('wwifi') ? 'wifi' : 'ethernet');
    return interfaceNames([{ id: iface, kind, device: kind === 'ethernet' ? (device ?? portOf(iface)) : null, band: kind === 'wifi' ? band(iface) : null }])
      .get(iface) ?? portName(device);
  };
}

/** uplinkNamer over the shared ['uplinks'] and ['radios'] queries. */
export function useUplinkNames(): UplinkNamer {
  const uplinks = useQuery({
    queryKey: ['uplinks'],
    queryFn: () => api.get<UplinksStatus>('/uplinks/status'),
    staleTime: 15_000,
  });
  const radios = useQuery({
    queryKey: ['radios'],
    queryFn: () => api.get<RadiosStatus>('/radios'),
    staleTime: 15_000,
    retry: false,
  });
  return useMemo(() => uplinkNamer(uplinks.data, radios.data), [uplinks.data, radios.data]);
}
