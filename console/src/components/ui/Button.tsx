import type { ButtonHTMLAttributes, ReactNode } from 'react';
import { Button as SharedButton } from '@pulzr/ui';

type Variant = 'default' | 'primary' | 'danger' | 'quiet';

/**
 * @pulzr/ui's button (Astryx's underneath), under the prop names this
 * console's pages pass: `size="small"` is the shared `row`.
 */
export default function Button({ size, ...props }: Omit<ButtonHTMLAttributes<HTMLButtonElement>, 'color'> & {
  variant?: Variant;
  /** small fits a table row at the table's own height. */
  size?: 'small';
  /** Spins and blocks a second press. A submit that can be pressed twice will be. */
  loading?: boolean;
  children: ReactNode;
}) {
  return <SharedButton {...props} size={size ? 'row' : undefined} />;
}
