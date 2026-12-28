import { Segmented as SharedSegmented } from '@pulzr/ui';

export interface SegmentedOption<V extends string | number> {
  value: V;
  label: string;
}

/**
 * A row of buttons where exactly one is chosen: a time range, a policy. Two to
 * four options read faster this way than behind a dropdown, and one tap
 * changes it.
 */
export default function Segmented<V extends string | number>({
  value,
  options,
  onChange,
  disabled,
  size,
  'aria-label': ariaLabel,
}: {
  value: V;
  options: SegmentedOption<V>[];
  onChange: (value: V) => void;
  disabled?: boolean;
  /** small fits a table row at the table's own height. */
  size?: 'small';
  'aria-label': string;
}) {
  // Astryx sizes the segments; `size` is kept for the pages that pass it.
  void size;
  return <SharedSegmented value={value} options={options} onChange={onChange} disabled={disabled} aria-label={ariaLabel} />;
}
