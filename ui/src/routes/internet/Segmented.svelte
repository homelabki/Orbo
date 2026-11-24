<!--
  @component
  A two-to-four option switch (radio group): arrow keys move the choice, Tab leaves the group.
-->
<script lang="ts" generics="V extends string">
  interface Props {
    label: string;
    options: { value: V; label: string }[];
    value: V;
    onchange?: (v: V) => void;
    id?: string;
  }

  let { label, options, value = $bindable(), onchange, id }: Props = $props();

  let root: HTMLDivElement | undefined = $state();

  function pick(v: V, focus = false) {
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

<div class="seg" role="radiogroup" aria-label={label} {id} bind:this={root}>
  {#each options as o (o.value)}
    <button
      type="button"
      role="radio"
      data-value={o.value}
      aria-checked={o.value === value}
      tabindex={o.value === value ? 0 : -1}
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
    padding: 3px;
    gap: 3px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    max-width: 100%;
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
    white-space: nowrap;
  }
  button:hover {
    color: var(--ink);
  }
  button[aria-checked='true'] {
    background: var(--surface);
    color: var(--ink);
    box-shadow: var(--shadow-1);
  }
  @media (pointer: coarse) {
    button {
      min-height: var(--touch-target);
    }
  }
</style>
