<!--
  @component
  A two-to-four option switch (radio group): arrow keys move the choice, Tab leaves the group.
  `size="sm"` is the compact one of the VPN board's peer rows (44 px on touch screens either way).
  `plain`: one line, the choice in ink rather than accent (the screens' period and view switches;
  src/routes/internet/Segmented.svelte passes it).

    <Segmented label="Allowed access for Sam's phone" options={[…]} value="full" onchange={…} />
-->
<script lang="ts" generics="V extends string">
  interface Props {
    label: string;
    options: { value: V; label: string }[];
    value: V;
    onchange?: (v: V) => void;
    size?: 'sm' | 'md';
    disabled?: boolean;
    plain?: boolean;
    id?: string;
  }

  let {
    label,
    options,
    value = $bindable(),
    onchange,
    size = 'md',
    disabled = false,
    plain = false,
    id,
  }: Props = $props();

  let root: HTMLDivElement | undefined = $state();

  function pick(v: V, focus = false) {
    if (disabled) return;
    if (v !== value) {
      value = v;
      onchange?.(v);
    }
    if (focus) root?.querySelector<HTMLButtonElement>(`[data-value="${v}"]`)?.focus();
  }

  function onkeydown(e: KeyboardEvent) {
    const i = options.findIndex((o) => o.value === value);
    const step =
      e.key === 'ArrowRight' || e.key === 'ArrowDown'
        ? 1
        : e.key === 'ArrowLeft' || e.key === 'ArrowUp'
          ? -1
          : 0;
    if (!step) return;
    e.preventDefault();
    pick(options[(i + step + options.length) % options.length]!.value, true);
  }
</script>

<div
  class={['seg', size, plain && 'plain']}
  role="radiogroup"
  aria-label={label}
  aria-disabled={disabled || undefined}
  {id}
  bind:this={root}
>
  {#each options as o (o.value)}
    <button
      type="button"
      role="radio"
      data-value={o.value}
      aria-checked={o.value === value}
      tabindex={o.value === value ? 0 : -1}
      {disabled}
      onclick={() => pick(o.value)}
      {onkeydown}
    >
      {o.label}
    </button>
  {/each}
</div>

<style>
  .seg {
    display: inline-flex;
    flex-wrap: wrap;
    padding: 3px;
    gap: 3px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    max-width: 100%;
  }
  .sm {
    padding: 2px;
    gap: 2px;
  }
  button {
    flex: 1 1 auto;
    min-height: 34px;
    padding: 0 16px;
    border: 0;
    border-radius: 6px;
    background: transparent;
    font: inherit;
    font-size: 13px;
    font-weight: 600;
    color: var(--ink-muted);
    cursor: pointer;
  }
  .sm button {
    min-height: 30px;
    padding: 0 12px;
    font-size: 12px;
    font-weight: 500;
  }
  button:hover:not(:disabled) {
    color: var(--ink);
  }
  button:disabled {
    cursor: not-allowed;
  }
  button[aria-checked='true'] {
    background: var(--surface);
    color: var(--accent-ink);
    box-shadow: var(--shadow-1);
    font-weight: 600;
  }
  .plain {
    flex-wrap: nowrap;
  }
  .plain button {
    white-space: nowrap;
  }
  .plain button[aria-checked='true'] {
    color: var(--ink);
    font-weight: 600;
  }
  @media (pointer: coarse) {
    button,
    .sm button {
      min-height: var(--touch-target);
    }
  }
</style>
