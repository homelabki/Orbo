<!--
  @component
  A labelled single-line input with optional hint, error (replaces the hint, marks the field invalid),
  leading icon, suffix (a unit), monospace digits (`mono`) and a password-strength meter (`strength` 0-4).
  Every field has a visible label; placeholders show an example, never the label.
-->
<script lang="ts">
  import type { Snippet } from 'svelte';
  import type { HTMLInputAttributes } from 'svelte/elements';
  import { t } from '$i18n';
  import type { IconName } from '$lib/icons';
  import Icon from './Icon.svelte';

  interface Props extends Omit<HTMLInputAttributes, 'class' | 'value'> {
    label: string;
    value?: string | number | null;
    hint?: string;
    error?: string;
    icon?: IconName;
    suffix?: string;
    mono?: boolean;
    strength?: 0 | 1 | 2 | 3 | 4;
    /** A control at the end of the field, e.g. a show/hide password button. */
    end?: Snippet;
    class?: string;
  }

  let {
    label,
    value = $bindable(''),
    hint,
    error,
    icon,
    suffix,
    mono = false,
    strength,
    end,
    id,
    type = 'text',
    class: cls,
    ...rest
  }: Props = $props();

  const uid = $props.id();
  const inputId = $derived(id ?? `${uid}-input`);
  const describedBy = $derived(
    [strength !== undefined && `${uid}-strength`, (error || hint) && `${uid}-msg`]
      .filter(Boolean)
      .join(' ') || undefined,
  );
  const STRENGTH_COLOR = [
    'var(--danger)',
    'var(--danger)',
    'var(--warning)',
    'var(--chart-1)',
    'var(--success)',
  ];
</script>

<div class={['field', cls]}>
  <label class="label" for={inputId}>{label}</label>
  <div class={['input', error && 'invalid', mono && 'mono']}>
    {#if icon}<Icon name={icon} />{/if}
    <input
      id={inputId}
      {type}
      bind:value
      aria-invalid={error ? 'true' : undefined}
      aria-describedby={describedBy}
      {...rest}
    />
    {#if suffix}<span class="suffix">{suffix}</span>{/if}
    {@render end?.()}
  </div>
  {#if strength !== undefined}
    <div class="strength">
      <div class="bars" aria-hidden="true">
        {#each [1, 2, 3, 4] as i (i)}
          <span style:background={i <= strength ? STRENGTH_COLOR[strength] : undefined}></span>
        {/each}
      </div>
      <span id="{uid}-strength" class="strength-label" style:color={STRENGTH_COLOR[strength]}>
        {t(`field.strength.${strength}`)}
      </span>
    </div>
  {/if}
  {#if error}
    <span id="{uid}-msg" class="error">{error}</span>
  {:else if hint}
    <span id="{uid}-msg" class="hint">{hint}</span>
  {/if}
</div>

<style>
  .field {
    display: flex;
    flex-direction: column;
    gap: 6px;
    min-width: 0;
  }
  .label {
    font-size: 13px;
    font-weight: 500;
    line-height: 18px;
    color: var(--ink);
  }
  .hint,
  .error {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
  .error {
    color: var(--danger);
    font-weight: 500;
  }
  .input {
    display: flex;
    align-items: center;
    gap: var(--space-2);
    height: var(--control-md);
    padding: 0 12px;
    background: var(--surface);
    border: 1px solid var(--border-strong);
    border-radius: var(--radius-md);
    color: var(--ink-muted);
  }
  .input:focus-within {
    border-color: var(--accent);
    box-shadow: 0 0 0 1px var(--accent);
  }
  .invalid,
  .invalid:focus-within {
    border-color: var(--danger);
    box-shadow: 0 0 0 1px var(--danger);
  }
  input {
    flex: 1;
    min-width: 0;
    height: 100%;
    border: 0;
    padding: 0;
    background: transparent;
    font: inherit;
    font-size: 14px;
    color: var(--ink);
    outline: none;
  }
  input::placeholder {
    color: var(--ink-muted);
  }
  input:disabled {
    cursor: not-allowed;
  }
  .input:has(input:disabled) {
    opacity: 0.5;
  }
  .mono input {
    font-family: var(--font-mono);
    font-size: 13px;
  }
  .suffix {
    white-space: nowrap;
  }
  .strength {
    display: flex;
    align-items: center;
    gap: 10px;
  }
  .bars {
    flex: 1;
    display: grid;
    grid-template-columns: repeat(4, minmax(0, 1fr));
    gap: 4px;
  }
  .bars span {
    height: 4px;
    border-radius: 4px;
    background: var(--chart-grid);
  }
  .strength-label {
    font-size: 12px;
    line-height: 16px;
    font-weight: 600;
  }
  @media (pointer: coarse) {
    .input {
      height: var(--control-lg);
    }
    input {
      font-size: 16px; /* stops iOS zooming into the field */
    }
  }
</style>
