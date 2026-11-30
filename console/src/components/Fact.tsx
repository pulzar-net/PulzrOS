import type { ReactNode } from 'react';
import { Property, PropertyGrid } from '@pulzr/ui';

/**
 * One labeled fact: @pulzr/ui's property, its label over its value.
 *
 * A FactList was two columns of rows, one thing's facts read down a table.
 * It is now the property grid the Pulzr Cloud console draws too: as many
 * facts to a row as the card takes, so a gateway's facts read the same in
 * both consoles and ten of them take two lines rather than ten rows.
 */
export default function Fact({
  label,
  value,
  mono,
}: {
  label: string;
  value: ReactNode;
  /** Identifiers and addresses, which are read character by character. */
  mono?: boolean;
}) {
  return <Property label={label} mono={mono}>{value}</Property>;
}

/** The grid, inside the card it sits in: its rules, not a frame of its own. */
export function FactList({ children }: { children: ReactNode }) {
  return <PropertyGrid bare min={150}>{children}</PropertyGrid>;
}
