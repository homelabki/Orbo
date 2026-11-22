<!--
  @component
  A labelled native dropdown for one choice among a short list (up to about ten options),
  so phones show their own picker. For more, or options that need explaining, use radio cards.
-->
<script lang="ts" module>
  export type SelectOption = string | { value: string; label: string; disabled?: boolean };
</script>

<script lang="ts">
  import type { HTMLSelectAttributes } from 'svelte/elements';
  import Icon from './Icon.svelte';

  interface Props extends Omit<HTMLSelectAttributes, 'class' | 'value'> {
    label: string;
    options: SelectOption[];
    value?: string;
    hint?: string;
    error?: string;
    class?: string;
  }

  let { label, options, value = $bindable(), hint, error, id, class: cls, ...rest }: Props = $props();

  const uid = $props.id();
  const selectId = $derived(id ?? `${uid}-select`);
  const opts = $derived(options.map((o) => (typeof o === 'string' ? { value: o, label: o } : o)));
</script>

<div class={['field', cls]}>
  <label class="label" for={selectId}>{label}</label>
  <div class={['input', error && 'invalid']}>
    <select
      id={selectId}
      bind:value
      aria-invalid={error ? 'true' : undefined}
      aria-describedby={error || hint ? `${uid}-msg` : undefined}
      {...rest}
    >
      {#each opts as o (o.value)}
        <option value={o.value} disabled={o.disabled}>{o.label}</option>
      {/each}
    </select>
    <Icon name="chevron-down" class="chevron" />
  </div>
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
    position: relative;
    display: flex;
    align-items: center;
    height: var(--control-md);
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
  select {
    appearance: none;
    flex: 1;
    min-width: 0;
    height: 100%;
    border: 0;
    padding: 0 36px 0 12px;
    background: transparent;
    font: inherit;
    font-size: 14px;
    color: var(--ink);
    outline: none;
    cursor: pointer;
  }
  select:disabled {
    cursor: not-allowed;
  }
  .input:has(select:disabled) {
    opacity: 0.5;
  }
  option {
    background: var(--surface);
    color: var(--ink);
  }
  .input :global(.chevron) {
    position: absolute;
    right: 12px;
    pointer-events: none;
  }
  @media (pointer: coarse) {
    .input {
      height: var(--control-lg);
    }
    select {
      font-size: 16px;
    }
  }
</style>
