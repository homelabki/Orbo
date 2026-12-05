<!--
  @component
  DNS statistics (#294): stacked bars of lookups, allowed (accent) under blocked (warning), with a
  text alternative. Hover or focus a bar for its figures.
-->
<script lang="ts">
  import type { Bar } from './insights';

  let {
    bars,
    label,
    height = 140,
    ticks = [],
  }: { bars: Bar[]; label: string; height?: number; ticks?: string[] } = $props();
</script>

<div class="chart" role="img" aria-label={label} style:height="{height}px">
  {#each bars as b (b.t)}
    <div class="bar" title={b.tip}>
      {#if b.blocked}<span class="blocked" style:height="{b.blocked}%"></span>{/if}
      {#if b.allowed}<span class="allowed" style:height="{b.allowed}%"></span>{/if}
    </div>
  {/each}
</div>
{#if ticks.length}
  <div class="ticks" aria-hidden="true">
    {#each ticks as tk, i (i)}<span>{tk}</span>{/each}
  </div>
{/if}

<style>
  .chart {
    display: flex;
    align-items: stretch;
    gap: 3px;
    border-bottom: 1px solid var(--border);
  }
  .bar {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    justify-content: flex-end;
    gap: 1px;
  }
  .bar:hover {
    outline: 2px solid var(--ink);
    outline-offset: 1px;
  }
  .allowed {
    background: var(--accent);
  }
  .blocked {
    background: var(--warning);
    border-radius: 3px 3px 0 0;
  }
  .ticks {
    display: flex;
    justify-content: space-between;
    font-size: 11px;
    color: var(--ink-muted);
    font-variant-numeric: tabular-nums;
  }
</style>
