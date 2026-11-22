<!--
  @component
  A thin bar for a share of a whole (memory use, a client's share of traffic). `value` is 0-100.
-->
<script lang="ts">
  interface Props {
    value: number;
    label: string;
    tone?: 'success' | 'warning' | 'danger' | 'accent';
    class?: string;
  }

  let { value, label, tone, class: cls }: Props = $props();

  const pct = $derived(Math.max(0, Math.min(100, Number.isFinite(value) ? value : 0)));
</script>

<div
  class={['meter', cls]}
  role="meter"
  aria-valuemin={0}
  aria-valuemax={100}
  aria-valuenow={Math.round(pct)}
  aria-label={label}
>
  <span style:width="{pct}%" style:background={tone ? `var(--${tone})` : undefined}></span>
</div>

<style>
  .meter {
    height: 6px;
    border-radius: 6px;
    background: var(--chart-grid);
    overflow: hidden;
  }
  span {
    display: block;
    height: 100%;
    border-radius: 6px;
    background: var(--chart-1);
  }
</style>
