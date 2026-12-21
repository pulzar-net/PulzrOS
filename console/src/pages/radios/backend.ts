import { useMemo } from 'react';
import type { ProbeResult, ScanAnswer, WifiBackend } from '@pulzr/ui/wifi';
import { api } from '@/services/api';
import type { useApplyChange, Pending } from '@/hooks/useApplyChange';
import { useWifiSignIn } from '@/pages/network/signin';

/**
 * What @pulzr/ui's Wi-Fi parts ask of this console: each change posted to the
 * gateway's own route and kept by the page's apply-with-undo (`change`), the
 * scan and the certificate probe asked of it directly.
 */
export function useWifiBackend(change: ReturnType<typeof useApplyChange>): WifiBackend {
  const signIn = useWifiSignIn();
  const { watch } = change;
  const start = signIn.start;
  return useMemo<WifiBackend>(() => ({
    async send(route, body) {
      const answer = await api.post<{ pending?: Pending | null }>(route, body);
      // Confirmed in the background: the dialog's outcome follows the radios.
      void watch(answer.pending);
      return { live: true };
    },
    scan: (radio) => api.get<ScanAnswer>(radio ? `/radios/scan?radio=${encodeURIComponent(radio)}` : '/access/scan'),
    probe: {
      start: (body) => api.post('/access/wifi/probe', body),
      read: () => api.get<ProbeResult>('/access/wifi/probe'),
    },
    // Queued on the gateway and sent once it is adopted; its key is read from
    // the access point then (lib/orgwifi.uc).
    saveHosted: (network) => api.post('/radios/ap/save', { ssid: network.ssid }),
    signIn: start,
  }), [watch, start]);
}
