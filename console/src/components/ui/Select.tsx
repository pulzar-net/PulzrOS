import { Selector } from '@astryxdesign/core/Selector';

export interface SelectOption<V extends string = string> {
  value: V;
  label: string;
  disabled?: boolean;
}

/**
 * The console's dropdown: Astryx's selector, themed by @pulzr/ui. Never the
 * browser's own <select>, whose menu cannot be themed and on a phone hides
 * the form behind a picker wheel. Its list opens in the top layer, so no
 * card clips it and no dialog covers it; past twelve options it filters.
 */
export default function Select<V extends string = string>({
  value,
  onChange,
  options,
  placeholder = 'Choose…',
  disabled,
  id,
  'aria-label': ariaLabel,
  inline,
}: {
  value: V | '' | null | undefined;
  onChange: (value: V) => void;
  options: SelectOption<V>[];
  placeholder?: string;
  disabled?: boolean;
  id?: string;
  'aria-label'?: string;
  /** Size to the chosen label (a card header) rather than fill the container (a form). */
  inline?: boolean;
}) {
  const known = options.some((option) => option.value === value);
  return (
    <Selector
      id={id}
      label={ariaLabel ?? placeholder}
      isLabelHidden
      value={known ? (value as string) : undefined}
      placeholder={placeholder}
      options={options.map((option) => ({ value: option.value, label: option.label, disabled: option.disabled }))}
      onChange={(next: string) => onChange(next as V)}
      isDisabled={disabled}
      size="sm"
      width={inline ? undefined : '100%'}
      hasSearch={options.length > 12}
    />
  );
}
