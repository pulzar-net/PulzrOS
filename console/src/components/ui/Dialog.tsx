import type { ReactNode } from 'react';
import { Dialog as SharedDialog } from '@pulzr/ui';

/**
 * The console's old dialog API over @pulzr/ui's Dialog, for the pages not
 * yet switched to it (21 Dec 2026: the radios, the join wizard, Backhaul,
 * the ports). New code imports Dialog from @pulzr/ui; delete this once
 * nothing imports it.
 */
export default function Dialog({ size = 'large', ...props }: {
  open: boolean;
  onClose: () => void;
  title: string;
  actions?: ReactNode;
  footer?: ReactNode;
  size?: 'large' | 'compact';
  children: ReactNode;
}) {
  return <SharedDialog {...props} width={size === 'compact' ? 'sm' : 'xl'} />;
}
