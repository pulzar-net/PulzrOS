import { useState } from 'react';
import { useMutation } from '@tanstack/react-query';
import { StepPage } from '@pulzr/ui';
import { api } from '@/services/api';
import { useSession } from '@/contexts/SessionContext';
import Button from './ui/Button';
import Notice from './ui/Notice';
import { TextField } from './ui/Field';
import Brand from './Brand';

/**
 * Forced password change on first sign-in.
 *
 * A gateway ships with a password generated on first boot and printed on the
 * serial banner — unique per unit, but written down somewhere and readable by
 * anyone who has been near the device. Until it is replaced, the console is
 * not reachable.
 *
 * This is a gate rather than a banner deliberately. The previous PulzrOS
 * shipped one fleet-wide default and relied on people changing it, which is
 * the same as not having a password.
 */
export default function PasswordPrompt() {
  const { session, signIn, signOut } = useSession();
  const [password, setPassword] = useState('');
  const [confirm, setConfirm] = useState('');

  const mismatch = confirm.length > 0 && password !== confirm;
  const tooShort = password.length > 0 && password.length < 12;

  const save = useMutation({
    mutationFn: () => api.post('/auth/password', { password }),
    onSuccess: () => {
      if (session) signIn({ ...session, mustChangePassword: false });
    },
  });

  return (
    <StepPage
      brand={<Brand size="sm" />}
      title="Choose a Password"
      actions={
        <>
          <Button onClick={signOut}>Sign Out</Button>
          <Button variant="primary" disabled={!password || mismatch || tooShort} loading={save.isPending}
                  onClick={() => save.mutate()}>
            Set Password
          </Button>
        </>
      }
    >
      <TextField label="New Password" type="password" autoComplete="new-password" autoFocus value={password}
                 onChange={(event) => setPassword(event.target.value)} />
      <TextField label="Confirm" type="password" autoComplete="new-password" value={confirm}
                 onChange={(event) => setConfirm(event.target.value)} />
      {mismatch && <Notice tone="error">The two passwords do not match.</Notice>}
      {save.isError && <Notice tone="error">{(save.error as Error).message}</Notice>}
    </StepPage>
  );
}
