import { lazy, useState, type ReactNode } from 'react';
import { Navigate, Route, Routes, useLocation } from 'react-router';
import { useQuery } from '@tanstack/react-query';
import { useSession } from '@/contexts/SessionContext';
import { api } from '@/services/api';
import type { ClaimStatus, Feature } from '@/types';
import { useFeatures } from '@/hooks/useFeatures';
import Layout from '@/components/Layout';
import Login from '@/pages/Login';
import Spinner from '@/components/ui/Spinner';
import PasswordPrompt from '@/components/PasswordPrompt';

/**
 * Routing.
 *
 * Only Overview is in the initial bundle. The rest are lazy: a gateway console
 * is usually opened to answer one question, and on a Pi 3 over a slow link the
 * difference between parsing one page and parsing seven is visible.
 */
const Backhaul = lazy(() => import('@/pages/backhaul/Backhaul'));
const Network = lazy(() => import('@/pages/network/Network'));
const Wan = lazy(() => import('@/pages/network/Wan'));
const Cellular = lazy(() => import('@/pages/network/Cellular'));
const Wifi = lazy(() => import('@/pages/network/Wifi'));
const Forwarders = lazy(() => import('@/pages/lorawan/Forwarders'));
const Tunnels = lazy(() => import('@/pages/network/Tunnels'));
const Forwarding = lazy(() => import('@/pages/network/Forwarding'));
const Dns = lazy(() => import('@/pages/network/Dns'));
const SpeedTest = lazy(() => import('@/pages/network/SpeedTest'));
const Gnss = lazy(() => import('@/pages/Gnss'));
const Bluetooth = lazy(() => import('@/pages/Bluetooth'));
const Panel = lazy(() => import('@/pages/Panel'));
const Logs = lazy(() => import('@/pages/Logs'));
const Resources = lazy(() => import('@/pages/system/Resources'));
const Maintenance = lazy(() => import('@/pages/system/Maintenance'));
const AgentAccess = lazy(() => import('@/pages/system/AgentAccess'));
const Overview = lazy(() => import('@/pages/Overview'));
// Not lazy: on an unadopted gateway this is the *only* thing anyone sees, and
// a spinner before the first screen of a brand-new device reads as a fault.
import Onboarding from '@/pages/Onboarding';

export default function App() {
  const { session, loading } = useSession();

  // Set when somebody chooses to look around before claiming. Deliberately
  // not persisted: it is a decision about this visit, and a gateway that
  // quietly stops offering to be adopted because of a click last week is
  // worse than one that asks again.
  const [browsing, setBrowsing] = useState(false);

  // Adoption state, signed in only. The claim code is a key to the gateway:
  // whoever holds it can adopt it into any organization they run, so the API
  // shows it to a session and nobody else. On an unadopted gateway the label's
  // password is that session. The endpoint stops answering once adopted.
  const claim = useQuery({
    queryKey: ['claim-status'],
    queryFn: () => api.get<ClaimStatus>('/claim/status'),
    enabled: !!session,
    retry: false,
    staleTime: 10_000,
  });

  // Wait for both probes before deciding. Rendering one screen and replacing
  // it a moment later makes every refresh look like a fault.
  if (loading || (!!session && claim.isLoading)) {
    return <Spinner label="Connecting to the gateway" />;
  }

  // Reclaiming is adopted with a revoked claim: the claim screen opens as it
  // does on an unadopted gateway, but nothing about the gateway is local-only.
  const claimable = !!claim.data && claim.data.adoption !== 'adopted';
  const reclaiming = claim.data?.adoption === 'reclaiming';
  const unadopted = claimable && !reclaiming;

  if (!session) return <Login />;

  // A gateway still on the password it generated at first boot is a gateway
  // anybody holding the label can open. Nothing else is reachable until it is
  // dealt with — a dismissible banner is a banner that gets dismissed.
  if (session.mustChangePassword) return <PasswordPrompt />;

  // Claiming is what an unadopted gateway is usually here to do, so it is what
  // opens after sign-in — but not a wall: the console is reachable before
  // adoption, because looking at a gateway before committing it to an
  // organization is a reasonable thing to want.
  if (claimable && !browsing) {
    return <Onboarding onBrowse={() => setBrowsing(true)} />;
  }

  return (
    <Routes>
      <Route element={<Layout unadopted={unadopted} reclaiming={reclaiming} />}>
        <Route path="adopt" element={<Onboarding />} />
        <Route index element={<Overview />} />
        <Route path="backhaul" element={<Backhaul />} />
        {/* Backhaul became one page (29 Nov 2026): each uplink's settings are
            Network's, and Tracking is a card on Backhaul. Old links land. */}
        <Route path="backhaul/ethernet" element={<Navigate to="/network/wan" replace />} />
        <Route path="backhaul/cellular" element={<Navigate to="/network/cellular" replace />} />
        <Route path="backhaul/wifi" element={<Navigate to="/network/wifi" replace />} />
        <Route path="backhaul/tracking" element={<Navigate to="/backhaul" replace />} />
        <Route path="lorawan" element={<Navigate to="/lorawan/forwarders/1/status" replace />} />
        <Route path="lorawan/forwarders" element={<Navigate to="/lorawan/forwarders/1/status" replace />} />
        <Route path="lorawan/forwarders/:forwarder/:tab" element={<Gated feature="lorawan"><Forwarders /></Gated>} />
        {/* One LoRaWAN page (23 Dec 2026): the region and delivery are its
            header card. Old links to its Settings land on it. */}
        <Route path="lorawan/settings" element={<Navigate to="/lorawan/forwarders/1/status" replace />} />
        <Route path="network" element={<Network />} />
        {/* Ports, LAN and WiFi became the Network page (27 Nov 2026); a
            port or a radio named in an old link opens there. */}
        <Route path="network/ports" element={<Moved />} />
        <Route path="network/lan" element={<Navigate to="/network" replace />} />
        <Route path="network/wan" element={<Wan />} />
        <Route path="network/wifi" element={<Gated feature="wifi"><Wifi /></Gated>} />
        <Route path="network/cellular" element={<Gated feature="cellular"><Cellular /></Gated>} />
        <Route path="network/tunnels" element={<Gated feature="lan"><Tunnels /></Gated>} />
        <Route path="network/forwarding" element={<Gated feature="lan"><Forwarding /></Gated>} />
        {/* Captures left the Network tab (21 Dec 2026): a capture is started
            from a port's right-click on the Network page. */}
        <Route path="network/captures" element={<Navigate to="/network" replace />} />
        <Route path="network/dns" element={<Gated feature="dns"><Dns /></Gated>} />
        <Route path="network/speed" element={<Gated feature="speedtest"><SpeedTest /></Gated>} />
        <Route path="gnss" element={<Gated feature="gnss"><Gnss /></Gated>} />
        {/* WiFi moved under Network (23 Nov 2026); old links still land. */}
        <Route path="wifi" element={<Navigate to="/network" replace />} />
        <Route path="bluetooth" element={<Gated feature="bluetooth"><Bluetooth /></Gated>} />
        {/* Where concentrator hardware used to be; it is a forwarder's tab now. */}
        <Route path="hardware" element={<Navigate to="/lorawan/forwarders/1/concentrator" replace />} />
        {/* The Access page went (23 Nov 2026): its tunnel is on Backhaul, its
            setup access point on Network. */}
        <Route path="access" element={<Navigate to="/backhaul" replace />} />
        <Route path="io" element={<Panel />} />
        <Route path="logs" element={<Logs />} />
        <Route path="system" element={<Navigate to="/system/resources" replace />} />
        <Route path="system/resources" element={<Resources />} />
        <Route path="system/maintenance" element={<Maintenance />} />
        <Route path="system/agents" element={<AgentAccess />} />
        {/* A deep link to a page this build does not have goes home rather
            than rendering nothing. */}
        <Route path="*" element={<Navigate to="/" replace />} />
      </Route>
    </Routes>
  );
}

/** A page for a feature this board was not built with goes home, as an
    unknown path does; the API would only answer it with 404s. */
function Gated({ feature, children }: { feature: Feature; children: ReactNode }) {
  const features = useFeatures();
  if (features.loading) return <Spinner label="Loading" />;
  return features.has(feature) ? children : <Navigate to="/" replace />;
}

/** Network > Ports' ?port= kept, so a link to one port still opens it. */
function Moved() {
  const { search } = useLocation();
  return <Navigate to={`/network${search}`} replace />;
}
