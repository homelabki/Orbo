<!--
  @component
  A loading placeholder shaped like the content it stands for, so nothing jumps when data arrives:
  `list` (rows with an avatar), `table` (the Clients table), `card` (a dashboard card), `grid` (a grid of
  cards) or `stats` (a row of stat tiles). Announced once as "Loading {what}"; the pulse stops when the user
  prefers reduced motion (Skeleton).
-->
<script lang="ts">
  import { t } from '$i18n';
  import Skeleton from '$lib/components/Skeleton.svelte';

  interface Props {
    shape?: 'list' | 'table' | 'card' | 'grid' | 'stats';
    /** Names the content for screen readers: "devices" → "Loading devices". */
    what: string;
    /** Rows (list, table) or items (grid, stats). */
    count?: number;
    /** Table columns. */
    columns?: number;
    class?: string;
  }

  let { shape = 'list', what, count, columns = 6, class: cls }: Props = $props();

  const DEFAULT_COUNT = { list: 5, table: 6, card: 1, grid: 3, stats: 4 } as const;
  const n = $derived(count ?? DEFAULT_COUNT[shape]);
  // Varied widths so the placeholder reads as text, not as a barcode. Fixed, so it does not flicker.
  const NAME = ['70%', '55%', '62%', '48%', '66%', '52%'];
  const CELL = ['90px', '120px', '48px', '84px', '56px', '72px'];
  const tableCols = $derived(
    columns > 1 ? `minmax(140px, 2fr) repeat(${columns - 1}, minmax(0, 1fr))` : 'minmax(0, 1fr)',
  );
  const w = (list: string[], i: number) => list[i % list.length]!;
</script>

{#snippet card()}
  <div class="card">
    <Skeleton width="45%" height="16px" />
    <div class="box">
      <div class="row">
        <Skeleton width="40px" height="20px" radius="6px" />
        <Skeleton width="40%" height="14px" />
        <span class="end"><Skeleton width="64px" height="20px" radius="99px" /></span>
      </div>
      <div class="cols3">
        <Skeleton height="28px" /><Skeleton height="28px" /><Skeleton height="28px" />
      </div>
    </div>
    <div class="cols2"><Skeleton height="56px" radius="10px" /><Skeleton height="56px" radius="10px" /></div>
    <Skeleton lines={3} />
  </div>
{/snippet}

<div
  class={['loading', shape, cls]}
  aria-busy="true"
  role="group"
  aria-label={t('skeleton.loading', { what })}
>
  {#if shape === 'list'}
    {#each { length: n }, i (i)}
      <div class="item">
        <Skeleton width="32px" height="32px" radius="9px" />
        <div class="text">
          <Skeleton width={w(NAME, i)} height="12px" />
          <Skeleton width="60px" height="10px" />
        </div>
        <Skeleton width="56px" height="12px" />
      </div>
    {/each}
  {:else if shape === 'table'}
    {#each { length: n }, i (i)}
      <div class="tr" style:grid-template-columns={tableCols}>
        <div class="item first">
          <Skeleton width="32px" height="32px" radius="9px" />
          <div class="text">
            <Skeleton width={w(NAME, i)} height="12px" />
            <Skeleton width="60px" height="10px" />
          </div>
        </div>
        {#each { length: columns - 1 }, c (c)}
          <span class="td"><Skeleton width={w(CELL, c + i)} height="12px" /></span>
        {/each}
      </div>
    {/each}
  {:else if shape === 'card'}
    {#each { length: n }, i (i)}{@render card()}{/each}
  {:else if shape === 'grid'}
    {#each { length: n }, i (i)}{@render card()}{/each}
  {:else}
    {#each { length: n }, i (i)}
      <div class="stat">
        <Skeleton width="50%" height="10px" />
        <Skeleton width="70%" height="24px" />
        <Skeleton width="40%" height="10px" />
      </div>
    {/each}
  {/if}
  <span class="sr-only" role="status">{t('skeleton.loading', { what })}</span>
</div>

<style>
  .loading {
    display: flex;
    flex-direction: column;
    gap: 12px;
    min-width: 0;
  }
  .item {
    display: flex;
    align-items: center;
    gap: 10px;
    min-width: 0;
  }
  .list .item {
    padding: 4px 0;
  }
  .text {
    display: flex;
    flex: 1;
    min-width: 0;
    flex-direction: column;
    gap: 5px;
  }
  .table {
    gap: 0;
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    overflow: hidden;
  }
  .tr {
    display: grid;
    align-items: center;
    gap: 16px;
    padding: 10px 16px;
    border-top: 1px solid var(--border);
  }
  .tr:first-child {
    border-top: 0;
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(min(100%, 260px), 1fr));
    gap: 16px;
  }
  .card {
    display: flex;
    flex-direction: column;
    gap: 12px;
    padding: 18px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .box {
    display: flex;
    flex-direction: column;
    gap: 10px;
    padding: 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .row {
    display: flex;
    align-items: center;
    gap: 8px;
  }
  .end {
    margin-left: auto;
    width: 64px;
  }
  .cols3,
  .cols2 {
    display: grid;
    gap: 8px;
  }
  .cols3 {
    grid-template-columns: repeat(3, minmax(0, 1fr));
  }
  .cols2 {
    grid-template-columns: repeat(2, minmax(0, 1fr));
  }
  .stats {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 140px), 1fr));
    gap: 12px;
  }
  .stat {
    display: flex;
    flex-direction: column;
    gap: 8px;
    padding: 14px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
  }
  .stat :global(.skel) {
    background: var(--border);
  }
  @media (max-width: 639px) {
    /* Phones show the name column and the last one, like the responsive Clients table. */
    .tr {
      grid-template-columns: minmax(0, 1fr) auto !important;
    }
    .td {
      display: none;
    }
    .td:last-child {
      display: block;
    }
  }
</style>
