<!--
  @component
  A label, a big tabular figure (already formatted with its unit) and an optional sub-line, on a sunken well.
  `tone` is a color token name (success, warning, danger...) for the value.
-->
<script lang="ts">
  interface Props {
    label: string;
    value: string | number;
    sub?: string;
    tone?: 'success' | 'warning' | 'danger' | 'accent' | 'ink-muted';
    class?: string;
  }

  let { label, value, sub, tone, class: cls }: Props = $props();
</script>

<div class={['stat', cls]}>
  <span class="label">{label}</span>
  <span class="value" style:color={tone ? `var(--${tone})` : undefined}>{value}</span>
  {#if sub}<span class="sub">{sub}</span>{/if}
</div>

<style>
  .stat {
    display: flex;
    flex-direction: column;
    gap: 2px;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    min-width: 0;
  }
  .label,
  .sub {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
  .value {
    font-size: 22px;
    line-height: 28px;
    font-weight: 600;
    font-variant-numeric: tabular-nums;
  }
</style>
