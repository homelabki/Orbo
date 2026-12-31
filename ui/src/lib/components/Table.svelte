<!--
  @component
  A sortable data table for lists people scan and act on (clients, leases, port forwards, rules).
  Sorting is controlled: pass `sortKey`/`sortDir` and handle `onSort`. Render custom cells with the `cell`
  snippet ({ row, column, value }); otherwise `column.format(row)` or the raw value is shown.
  Below 640 px each row becomes a card with labelled fields (opt out with `stack={false}`).
  An empty list should show an EmptyState instead of the table.
-->
<script lang="ts" module>
  export interface Column<Row> {
    key: string;
    label: string;
    sortable?: boolean;
    align?: 'left' | 'right';
    mono?: boolean;
    numeric?: boolean;
    muted?: boolean;
    width?: string;
    format?: (row: Row) => string;
  }
</script>

<script lang="ts" generics="Row">
  import type { Snippet } from 'svelte';
  import Icon from './Icon.svelte';

  interface Props {
    columns: Column<Row>[];
    rows: Row[];
    rowKey?: string;
    sortKey?: string;
    sortDir?: 'asc' | 'desc';
    onSort?: (key: string) => void;
    selectedKey?: unknown;
    onRowClick?: (row: Row) => void;
    dense?: boolean;
    stack?: boolean;
    /** Read by screen readers. */
    caption?: string;
    cell?: Snippet<[{ row: Row; column: Column<Row>; value: unknown }]>;
    class?: string;
  }

  let {
    columns,
    rows,
    rowKey = 'id',
    sortKey,
    sortDir = 'asc',
    onSort,
    selectedKey,
    onRowClick,
    dense = false,
    stack = true,
    caption,
    cell,
    class: cls,
  }: Props = $props();

  const field = (row: Row, key: string): unknown => (row as Record<string, unknown>)[key];

  function rowKeydown(e: KeyboardEvent, row: Row) {
    if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) {
      e.preventDefault();
      onRowClick?.(row);
    }
  }
</script>

<div class={['wrap', stack && 'stack', cls]}>
  <table class={[dense && 'dense']}>
    {#if caption}<caption class="sr-only">{caption}</caption>{/if}
    <thead>
      <tr>
        {#each columns as c (c.key)}
          {const sorted = $derived(sortKey === c.key)}
          <th
            scope="col"
            class={[c.align === 'right' && 'right']}
            style:width={c.width}
            aria-sort={sorted ? (sortDir === 'desc' ? 'descending' : 'ascending') : undefined}
          >
            {#if c.sortable && onSort}
              <button type="button" class="sort" onclick={() => onSort(c.key)}>
                {c.label}
                {#if sorted}<Icon name={sortDir === 'desc' ? 'arrow-down' : 'arrow-up'} size={12} />{/if}
              </button>
            {:else}
              {c.label}
            {/if}
          </th>
        {/each}
      </tr>
    </thead>
    <tbody>
      {#each rows as row, i (field(row, rowKey) ?? i)}
        {const selected = $derived(selectedKey !== undefined && field(row, rowKey) === selectedKey)}
        <!-- Clickable rows are a convenience: each row's main cell should still hold a real link or button. -->
        <tr
          class={[selected && 'selected', onRowClick && 'clickable']}
          aria-selected={onRowClick ? selected : undefined}
          tabindex={onRowClick ? 0 : undefined}
          onclick={onRowClick ? () => onRowClick(row) : undefined}
          onkeydown={onRowClick ? (e) => rowKeydown(e, row) : undefined}
        >
          {#each columns as c (c.key)}
            {const value = $derived(field(row, c.key))}
            <td
              data-label={c.label}
              class={[
                c.align === 'right' && 'right',
                c.mono && 'mono',
                c.numeric && 'num',
                c.muted && 'muted',
              ]}
            >
              {#if cell}
                {@render cell({ row, column: c, value })}
              {:else}
                {c.format ? c.format(row) : (value ?? '')}
              {/if}
            </td>
          {/each}
        </tr>
      {/each}
    </tbody>
  </table>
</div>

<style>
  .wrap {
    /* positioned: keeps absolutely placed children (sr-only text) inside the scroller, not widening the page */
    position: relative;
    overflow-x: auto;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
  }
  table {
    width: 100%;
    border-collapse: collapse;
    font-size: 13px;
    line-height: 18px;
  }
  th {
    text-align: left;
    padding: 10px 12px;
    font-size: 12px;
    font-weight: 600;
    color: var(--ink-muted);
    background: var(--surface-sunken);
    border-bottom: 1px solid var(--border);
    white-space: nowrap;
  }
  td {
    padding: 9px 12px;
    border-bottom: 1px solid var(--border);
    vertical-align: middle;
  }
  tbody tr:last-child td {
    border-bottom: 0;
  }
  .dense td {
    padding: 6px 12px;
  }
  .right {
    text-align: right;
  }
  .mono {
    font-family: var(--font-mono);
    font-size: 12px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .muted {
    color: var(--ink-muted);
  }
  tbody tr:hover {
    background: var(--surface-sunken);
  }
  tr.selected,
  tr.selected:hover {
    background: var(--accent-tint);
  }
  .clickable {
    cursor: pointer;
  }
  .clickable:focus-visible {
    outline-offset: -2px;
  }
  .sort {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    padding: 0;
    border: 0;
    background: transparent;
    font: inherit;
    color: inherit;
    cursor: pointer;
  }
  .sort:hover {
    color: var(--ink);
  }

  @media (max-width: 639px) {
    .stack {
      overflow: visible;
      background: transparent;
      border: 0;
    }
    .stack table,
    .stack tbody,
    .stack tr,
    .stack td {
      display: block;
    }
    .stack thead {
      position: absolute;
      width: 1px;
      height: 1px;
      overflow: hidden;
      clip-path: inset(50%);
    }
    .stack tr {
      padding: 10px 14px;
      margin-bottom: var(--space-2);
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: var(--radius-lg);
    }
    .stack tr.selected {
      background: var(--accent-tint);
    }
    .stack td {
      display: flex;
      justify-content: space-between;
      gap: var(--space-3);
      padding: 4px 0;
      border: 0;
      text-align: right;
      min-height: 28px;
      align-items: center;
    }
    .stack td::before {
      content: attr(data-label);
      color: var(--ink-muted);
      font-family: var(--font-sans);
      font-size: 12px;
      text-align: left;
    }
    .stack td:first-child {
      font-weight: 600;
      font-size: 14px;
    }
    .stack td:first-child::before {
      content: none;
    }
  }
</style>
