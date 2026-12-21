import { useEffect, useRef, useState, type ReactNode } from 'react';
import { useMutation, useQuery } from '@tanstack/react-query';
import { ShieldCheck } from 'lucide-react';
import { StepLink, StepPage } from '@pulzr/ui';
import { api } from '@/services/api';
import { useSession } from '@/contexts/SessionContext';
import type { LoginMethods, Session } from '@/types';
import Button from '@/components/ui/Button';
import Notice from '@/components/ui/Notice';
import { TextField } from '@/components/ui/Field';
import Recovery from './Recovery';
import Brand from '@/components/Brand';

/**
 * The way in.
 *
 * What this screen offers depends on the gateway's adoption state, and the
 * gateway decides — not this component. An unadopted gateway offers a local
 * password because that is the only thing that could work; an adopted one
 * offers recovery, because the credential a thief could pull out of its flash
 * must not be a way in. See PulzrOS docs/src/content/docs/auth.md.
 *
 * Note that the *reason* text comes from the API too. It changes with adoption
 * state and there is no version of it that belongs in the frontend.
 */
/**
 * A handoff token in the fragment.
 *
 * Pulzr Cloud returns the browser here with `#sso=<token>`, and
 * `pulzr-local-access open` prints a link ending `#ticket=<hex>`. Either is
 * removed from the URL as soon as it is presented, success or not: a fragment
 * is never sent to a server, but it does stay in history, and the back button
 * on a shared laptop should not be a way back into somebody's session. The
 * gateway also refuses a token the second time, so this is the second of two
 * locks.
 *
 * Reading is kept pure and clearing happens in the effect that presents it.
 * This used to clear the fragment inside the useState initializer, which
 * StrictMode calls twice in development: the first call took the token, the
 * second found nothing, React kept the second, and no link ever signed anybody
 * in from `npm run dev`.
 */
type Handoff = { kind: 'sso' | 'ticket'; token: string };

function readHandoff(): Handoff | null {
  const params = new URLSearchParams(window.location.hash.replace(/^#/, ''));
  const sso = params.get('sso');
  const ticket = params.get('ticket');
  if (sso) return { kind: 'sso', token: sso };
  if (ticket) return { kind: 'ticket', token: ticket };
  return null;
}

export default function Login() {
  const [mode, setMode] = useState<'password' | 'recovery' | 'pulzr' | null>(null);
  const [handoffToken, setHandoffToken] = useState(readHandoff);
  const [unreachable, setUnreachable] = useState(false);
  const presented = useRef<string | null>(null);
  const { signIn } = useSession();

  // A link opened in a tab already showing this screen changes only the
  // fragment, which does not reload the page and so is never read above.
  useEffect(() => {
    const onHashChange = () => {
      const next = readHandoff();
      if (next) setHandoffToken(next);
    };
    window.addEventListener('hashchange', onHashChange);
    return () => window.removeEventListener('hashchange', onHashChange);
  }, []);

  const handoff = useMutation({
    mutationFn: (handoff: Handoff) =>
      handoff.kind === 'sso'
        ? api.signIn<Session>('/auth/sso', { token: handoff.token })
        : api.signIn<Session>('/auth/ticket', { ticket: handoff.token }),
    onSuccess: signIn,
  });

  useEffect(() => {
    // Once per token. StrictMode runs this effect twice in development, and a
    // second presentation of a spent token is a refusal the gateway counts
    // toward locking this address out.
    if (!handoffToken || presented.current === handoffToken.token) return;
    presented.current = handoffToken.token;
    window.history.replaceState(null, '', window.location.pathname + window.location.search);
    handoff.mutate(handoffToken);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [handoffToken]);

  const methods = useQuery({
    queryKey: ['auth-methods'],
    queryFn: () => api.get<LoginMethods>('/auth/methods'),
    retry: false,
  });

  const brand = <Brand size="sm" />;

  if (handoffToken && !handoff.isError) return <StepPage brand={brand} state="wait" title="Signing In" />;
  if (methods.isLoading) return <StepPage brand={brand} state="wait" title="Contacting the Gateway" />;
  if (methods.isError) {
    return (
      <StepPage brand={brand} state="error" title="Gateway Unreachable"
                actions={<Button onClick={() => methods.refetch()}>Retry</Button>}>
        {(methods.error as Error).message}
      </StepPage>
    );
  }

  const available = methods.data!;
  // An adopted gateway with local sign-in off has exactly one way in, so land
  // on it rather than making somebody click past a form they cannot use.
  // Adopted: Pulzr sign-in first. Recovery is for when the browser has no
  // internet either, which is the rarer case and one click away.
  const effective =
    mode ?? (available.local ? 'password' : available.sso ? 'pulzr' : 'recovery');

  // A refused LAN link is shown above whichever form follows, since none of
  // them is the way back in: that is a fresh link from the gateway's shell.
  const handoffError = handoff.isError ? (handoff.error as Error).message : null;
  const ssoError = handoffToken?.kind === 'sso' ? handoffError : null;
  const ticketError = handoffToken?.kind === 'ticket' ? handoffError : null;

  const notice = ticketError && <Notice tone="error">{ticketError}</Notice>;
  if (effective === 'recovery') {
    return (
      <Recovery
        brand={brand}
        canGoBack={available.local || available.sso}
        onBack={() => setMode(available.local ? 'password' : 'pulzr')}
        notice={<>{notice}{unreachable && <Notice tone="warning">This browser cannot reach Pulzr.</Notice>}</>}
      />
    );
  }
  if (effective === 'pulzr') {
    return (
      <PulzarSignIn
        brand={brand}
        notice={notice}
        methods={available}
        error={ssoError}
        onRecovery={() => setMode('recovery')}
        onUnreachable={() => {
          setUnreachable(true);
          setMode('recovery');
        }}
      />
    );
  }
  return <PasswordForm brand={brand} notice={notice} methods={available} onRecovery={() => setMode('recovery')} />;
}

/**
 * Sign in with a Pulzr account.
 *
 * Sends the browser to the platform, which names this gateway, asks the person
 * to confirm, and returns a short-lived token this gateway verifies offline.
 * Only the browser needs internet — the gateway does not talk to the platform
 * for any of it — so this works on a site where the gateway's own uplink is
 * down but the technician's phone or laptop has data of its own.
 *
 * Whether it has is asked before leaving, because the answer otherwise is the
 * browser's own error page, with this screen and the way to recovery behind
 * the back button. An opaque no-cors request cannot read anything, and does not
 * need to: it resolves if the platform answered and rejects if nothing did.
 *
 * The platform only returns a token to a console at a private IP, since a name
 * proves nothing about where it leads. So a browser that came by mDNS is
 * returned to the address the request arrived on. That is a different origin,
 * which is one more certificate warning and nothing else: nothing is signed in
 * yet.
 */
function PulzarSignIn({
  brand,
  notice,
  methods,
  error,
  onRecovery,
  onUnreachable,
}: {
  brand: ReactNode;
  notice: ReactNode;
  methods: LoginMethods;
  error: string | null;
  onRecovery: () => void;
  onUnreachable: () => void;
}) {
  const [checking, setChecking] = useState(false);
  const { hostname, origin } = window.location;
  const returnTo =
    methods.address && /\.local$|^[^.]+$/.test(hostname) ? `https://${methods.address}` : origin;
  const target = methods.platform && methods.deviceId
    ? `${methods.platform.replace(/\/$/, '')}/gateway-access#gw=${methods.deviceId}` +
      `&ret=${encodeURIComponent(returnTo)}`
    : null;

  const go = async () => {
    if (!target || !methods.platform) return;
    setChecking(true);
    const abort = new AbortController();
    const timer = window.setTimeout(() => abort.abort(), 5000);
    try {
      await fetch(methods.platform, { mode: 'no-cors', cache: 'no-store', signal: abort.signal });
      window.location.assign(target);
    } catch {
      setChecking(false);
      onUnreachable();
    } finally {
      window.clearTimeout(timer);
    }
  };

  return (
    <StepPage
      brand={brand}
      title="Sign In"
      actions={
        <Button variant="primary" disabled={!target} loading={checking} onClick={() => void go()}>
          Sign In with Pulzr
        </Button>
      }
      links={methods.recovery && <RecoveryLink onClick={onRecovery} />}
    >
      {notice}
      {error && <Notice tone="error">{error}</Notice>}
    </StepPage>
  );
}

function RecoveryLink({ onClick }: { onClick: () => void }) {
  return <StepLink icon={<ShieldCheck size={13} strokeWidth={2} />} onClick={onClick}>Recovery Access</StepLink>;
}

function PasswordForm({
  brand,
  notice,
  methods,
  onRecovery,
}: {
  brand: ReactNode;
  notice: ReactNode;
  methods: LoginMethods;
  onRecovery: () => void;
}) {
  const { signIn } = useSession();
  const [username, setUsername] = useState('pulzr');
  const [password, setPassword] = useState('');

  const login = useMutation({
    mutationFn: () => api.post<Session>('/auth/login', { username, password }),
    onSuccess: signIn,
  });

  return (
    <form
      onSubmit={(event) => {
        event.preventDefault();
        login.mutate();
      }}
    >
      <StepPage
        brand={brand}
        title="Sign In"
        actions={<Button variant="primary" type="submit" loading={login.isPending}>Sign In</Button>}
        links={methods.recovery && <RecoveryLink onClick={onRecovery} />}
      >
        {notice}
        {/* Only when the gateway has something non-obvious to say. */}
        {methods.note && (
          <Notice tone={methods.state === 'adopted' && methods.local ? 'warning' : 'info'}>{methods.note}</Notice>
        )}
        <TextField label="Username" autoComplete="username" value={username}
                   onChange={(event) => setUsername(event.target.value)} />
        <TextField label="Password" type="password" autoComplete="current-password" autoFocus value={password}
                   onChange={(event) => setPassword(event.target.value)} />
        {login.isError && <Notice tone="error">{(login.error as Error).message}</Notice>}
      </StepPage>
    </form>
  );
}
