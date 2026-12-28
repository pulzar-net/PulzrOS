import { useState, type ReactNode } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { ExternalLink, Server, Settings, WifiOff } from 'lucide-react';
import { StepCode, StepLink, StepPage, StepQr } from '@pulzr/ui';
import { api } from '@/services/api';
import type { ClaimQr, ClaimStatus } from '@/types';
import Button from '@/components/ui/Button';
import Notice from '@/components/ui/Notice';
import { TextAreaField } from '@/components/ui/Field';
import Brand from '@/components/Brand';
import button from '@/components/ui/Button.module.css';

/**
 * One-touch provisioning: scan, sign in, pick the organization, done.
 *
 * The screen an installer sees most often, so it does one thing: the QR and
 * the code on one page, because the installer is holding a phone in the other
 * hand. The phone opens app.pulzr.net's Claim a Gateway, which is the same
 * page (@pulzr/ui's StepPage) with its own words; this one notices on its own
 * when the claim lands and turns into Adopted.
 *
 * The gateway polls Pulzr on its own backoff regardless; this page polls
 * faster, because somebody is standing there watching it.
 */
export default function Onboarding({ onBrowse }: { onBrowse?: () => void } = {}) {
  const queryClient = useQueryClient();
  const [offline, setOffline] = useState(false);
  const [manager, setManager] = useState(false);

  const status = useQuery({
    queryKey: ['claim-status'],
    queryFn: () => api.get<ClaimStatus>('/claim/status'),
    refetchInterval: (query) => (query.state.data?.adoption === 'adopted' ? false : 3000),
  });

  const qr = useQuery({
    queryKey: ['claim-qr'],
    queryFn: () => api.get<ClaimQr>('/claim/qr'),
    staleTime: Infinity,
  });

  const check = useMutation({
    mutationFn: () => api.post<ClaimStatus>('/claim/poll'),
    onSuccess: (next) => queryClient.setQueryData(['claim-status'], next),
  });

  const brand = <Brand size="sm" />;

  if (status.isLoading) return <StepPage brand={brand} state="wait" title="Preparing This Gateway" />;
  if (status.isError) {
    return (
      <StepPage brand={brand} state="error" title="Gateway Unreachable"
                actions={<Button onClick={() => status.refetch()}>Retry</Button>}>
        {(status.error as Error).message}
      </StepPage>
    );
  }

  const claim = status.data!;

  if (claim.adoption === 'adopted') {
    return (
      <StepPage brand={brand} state="done" title="Adopted"
                actions={<Button variant="primary" onClick={() => window.location.reload()}>Open the Console</Button>}>
        <span>Belongs to <strong>{claim.org}</strong>. Local sign-in is off.</span>
      </StepPage>
    );
  }

  // An offline bundle carries no claim, so it cannot replace a revoked one,
  // and the gateway refuses it once adopted.
  if (offline && claim.adoption !== 'reclaiming') {
    return <OfflineBundle brand={brand} onBack={() => setOffline(false)} onDone={() => status.refetch()} />;
  }

  // Before the claim only: a manager comes from the adoption after it.
  if (manager && claim.adoption === 'unadopted') {
    return (
      <ManagerSettings brand={brand} named={!!claim.managerNamed} onBack={() => setManager(false)}
                       onDone={(next) => {
                         queryClient.setQueryData(['claim-status'], next);
                         queryClient.invalidateQueries({ queryKey: ['claim-qr'] });
                         setManager(false);
                       }} />
    );
  }

  return (
    <StepPage
      brand={brand}
      state="wait"
      title="Claim This Gateway"
      actions={
        <>
          <Button loading={check.isPending} onClick={() => check.mutate()}>Check Now</Button>
          {/* The URL the QR encodes, for whoever is already at a browser on
              this console rather than holding a phone. */}
          {claim.url && (
            <a className={`${button.btn} ${button.primary}`} href={claim.url} target="_blank" rel="noreferrer noopener">
              Open in Pulzr
              <ExternalLink size={13} strokeWidth={2} />
            </a>
          )}
        </>
      }
      links={
        <>
          {onBrowse && (
            <StepLink icon={<Settings size={13} strokeWidth={2} />} onClick={onBrowse}>Look Around First</StepLink>
          )}
          {claim.adoption !== 'reclaiming' && (
            <StepLink icon={<WifiOff size={13} strokeWidth={2} />} onClick={() => setOffline(true)}>
              This Gateway Will Never Have Internet
            </StepLink>
          )}
          {claim.adoption === 'unadopted' && (
            <StepLink icon={<Server size={13} strokeWidth={2} />} onClick={() => setManager(true)}>
              Use Another Manager
            </StepLink>
          )}
        </>
      }
    >
      {/* The SVG is rendered on the device by qrencode: our own output. */}
      {qr.data && <StepQr svg={qr.data.svg} label="Claim code" />}
      {qr.isError && <Notice tone="error">Could not render the QR. Use the code below.</Notice>}
      <StepCode>{claim.claimId}</StepCode>
      {claim.managerNamed && claim.platform && <Notice tone="info">Claims at {claim.platform.host}.</Notice>}
      {!claim.online && <Notice tone="warning">No internet. The code still works from a phone with signal.</Notice>}
      {!claim.registered && claim.online && <Notice tone="info">Registering with Pulzr.</Notice>}
    </StepPage>
  );
}

/**
 * For a gateway that genuinely cannot reach Pulzr: a basement, an air-gapped
 * site, a network that will not route. Pulzr produces a signed adoption
 * bundle; the operator carries it back and pastes it here. The gateway
 * verifies it against the fleet public key baked into the image, so this is
 * not a way to adopt a gateway into a fleet you do not own.
 */
function OfflineBundle({ brand, onBack, onDone }: { brand: ReactNode; onBack: () => void; onDone: () => void }) {
  const [bundle, setBundle] = useState('');
  const apply = useMutation({
    mutationFn: () => api.post('/claim/apply', { bundle: bundle.trim() }),
    onSuccess: onDone,
  });
  return (
    <StepPage
      brand={brand}
      title="Adopt Offline"
      actions={
        <>
          <Button onClick={onBack}>Back</Button>
          <Button variant="primary" disabled={!bundle.trim()} loading={apply.isPending} onClick={() => apply.mutate()}>
            Adopt
          </Button>
        </>
      }
    >
      <TextAreaField label="Adoption Bundle" placeholder="Paste the signed bundle from Pulzr" spellCheck={false}
                     autoCapitalize="off" autoCorrect="off" value={bundle}
                     onChange={(event) => setBundle(event.target.value)} />
      {apply.isError && <Notice tone="error">{(apply.error as Error).message}</Notice>}
    </StepPage>
  );
}

/**
 * The manager to claim at, for a gateway flashed from the public image: the
 * settings that manager gives out (its URL and the keys it signs with),
 * pasted before the claim. The gateway checks them, trusts those keys in
 * place of the image's, and shows a new code for that manager. pulzr-claim
 * manager is the same from a shell.
 */
function ManagerSettings({ brand, named, onBack, onDone }: {
  brand: ReactNode; named: boolean; onBack: () => void; onDone: (next: ClaimStatus) => void;
}) {
  const [settings, setSettings] = useState('');
  const apply = useMutation({
    mutationFn: (value: string | null) =>
      api.post<{ ok: true; status: ClaimStatus }>('/claim/manager', { manager: value }),
    onSuccess: (result) => onDone(result.status),
  });
  return (
    <StepPage
      brand={brand}
      title="Use Another Manager"
      actions={
        <>
          <Button onClick={onBack}>Back</Button>
          {named && (
            <Button loading={apply.isPending && apply.variables === null} onClick={() => apply.mutate(null)}>
              Use the Default
            </Button>
          )}
          <Button variant="primary" disabled={!settings.trim()} loading={apply.isPending && apply.variables !== null}
                  onClick={() => apply.mutate(settings.trim())}>
            Use This Manager
          </Button>
        </>
      }
    >
      <TextAreaField label="Manager Settings" placeholder="Paste the settings from your manager" spellCheck={false}
                     autoCapitalize="off" autoCorrect="off" value={settings}
                     onChange={(event) => setSettings(event.target.value)} />
      {apply.isError && <Notice tone="error">{(apply.error as Error).message}</Notice>}
    </StepPage>
  );
}
