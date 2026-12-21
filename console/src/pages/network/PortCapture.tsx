import { lazy, Suspense, useState, type ReactNode } from 'react';
import { captureItem, type MenuItem } from '@pulzr/ui';
import type { CaptureInterface, CaptureTransport } from '@pulzr/ui/capture';
import { api, stream } from '@/services/api';
import { useFeatures } from '@/hooks/useFeatures';

// Its own chunk, with the list and the worker: most sessions never capture.
const CaptureDialog = lazy(() => import('@pulzr/ui/capture').then((m) => ({ default: m.CaptureDialog })));

/** lib/capture.uc's routes: the stream, and its stop. */
const transport: CaptureTransport = {
  interfaces: async () => (await api.get<{ interfaces: CaptureInterface[] }>('/capture/interfaces')).interfaces,
  start: async (params, signal) => {
    const { captureResponse } = await import('@pulzr/ui/capture');
    return captureResponse(await stream('/capture', params, signal));
  },
  stop: async (id) => {
    await api.post('/capture/stop', { id });
  },
};

/**
 * A packet capture from a port's right-click menu: tcpdump here, streamed to
 * the browser, which dissects and saves it. Nothing stays on the gateway
 * once the stream ends. The same dialog Pulzr Cloud opens on this port.
 */
export function usePortCapture() {
  const features = useFeatures();
  const [port, setPort] = useState<{ name: string; label: string } | null>(null);

  const menu = (name: string, label: string): MenuItem[] =>
    features.has('capture') ? [captureItem(() => setPort({ name, label }))] : [];

  const dialog: ReactNode = port && (
    <Suspense fallback={null}>
      <CaptureDialog transport={transport} interface={port.name} title={`Capture ${port.label}`}
                     onClose={() => setPort(null)} />
    </Suspense>
  );

  return { menu, dialog };
}
