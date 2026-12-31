<!--
  @component
  Client list (#38): every device the router knows, as a sortable table on wide screens and cards on phones.
  Filter chips, a text filter, a Columns menu and CSV export. Sorting, filter, search and hidden columns are
  kept for the browser session. New (first seen this week) and blocked devices are flagged.
-->
<script lang="ts">
  import { MediaQuery } from 'svelte/reactivity';
  import { backend } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import SearchBar from '$lib/components/SearchBar.svelte';
  import { href } from '$lib/router.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import {
    COLUMNS,
    FILTERS,
    SpeedMeter,
    buildRows,
    counts as countRows,
    firstDir,
    formatBytes,
    loadView,
    matches,
    mbps,
    networkLabel,
    networkRole,
    saveView,
    search,
    signalBars,
    signalLevel,
    sortRows,
    toCsv,
    type ColumnKey,
    type Row,
    type SortKey,
    type Speed,
  } from './model';
  // device approval (#358)
  import { untrack } from 'svelte';
  import { apply } from '$lib/apply/apply.svelte';
  import ApprovalCard from './ApprovalCard.svelte';
  import Waiting from './Waiting.svelte';

  const POLL = 5000;
  const clients = resource(() => backend.clients.list(), { poll: POLL });
  const traffic = resource(() => backend.traffic.summary({ limit: 0 }), { poll: 10_000, connection: null });
  const ports = resource(() => backend.ports.list(), { poll: 30_000, connection: null });

  // device approval (#358): read again after every safe-apply step.
  const approval = resource(() => backend.approval.status(), { poll: 30_000, connection: null });
  let seen: string | null = null;
  $effect(() => {
    const k = apply.step;
    untrack(() => {
      if (seen !== null && k !== seen) reloadApproval();
      if (apply.state === 'staged') void apply.loadChanges();
      seen = k;
    });
  });
  function reloadApproval() {
    void approval.reload();
    void clients.reload();
  }

  const phone = new MediaQuery('max-width: 639.98px');

  let view = $state(loadView());
  $effect(() => saveView($state.snapshot(view)));

  const meter = new SpeedMeter();
  let speeds = $state.raw(new Map<string, Speed>());
  $effect(() => {
    const list = clients.data;
    if (list) speeds = meter.update(list, traffic.data, Date.now() / 1000);
  });

  const now = $derived(traffic.data?.now ?? Math.floor(Date.now() / 1000));
  const rows = $derived(
    clients.data ? buildRows(clients.data, { ports: ports.data, traffic: traffic.data, speeds, now }) : [],
  );
  const searched = $derived(rows.filter((r) => search(r, view.q)));
  const chipCounts = $derived(countRows(searched));
  const shown = $derived(
    sortRows(
      searched.filter((r) => matches(r, view.filter)),
      view.sort,
      view.dir,
    ),
  );
  const online = $derived(rows.filter((r) => r.online).length);
  const fresh = $derived(rows.filter((r) => r.isNew));
  const hasUsage = $derived(rows.some((r) => r.usage !== undefined));
  const visible = (c: ColumnKey) => !view.hidden.includes(c);

  const headline = $derived.by(() => {
    const n = fresh.length;
    const base = online === 1 ? 'clients.headline.one' : 'clients.headline';
    return n ? t(`${base}.new`, { n: online, count: n }) : t(base, { n: online });
  });

  const byNetwork = $derived(
    (['lan', 'guest', 'iot'] as const)
      .map((n) => ({ n, c: rows.filter((r) => r.network === n).length }))
      .filter((x) => x.c > 0)
      .map((x) => t('clients.footer.net', { name: t(`clients.network.${x.n}`), n: x.c }))
      .join(', '),
  );

  const footer = $derived(
    [
      shown.length === rows.length
        ? t('clients.footer.all', { n: rows.length })
        : t('clients.footer.some', { n: shown.length, total: rows.length }),
      byNetwork,
    ]
      .filter(Boolean)
      .join(' · '),
  );

  function sortBy(k: SortKey) {
    if (view.sort === k) view.dir = view.dir === 'asc' ? 'desc' : 'asc';
    else {
      view.sort = k;
      view.dir = firstDir(k);
    }
  }

  function toggleColumn(c: ColumnKey) {
    view.hidden = visible(c) ? [...view.hidden, c] : view.hidden.filter((x) => x !== c);
  }

  let columnsOpen = $state(false);
  let columnsEl = $state<HTMLElement>();
  function onWindowClick(e: MouseEvent) {
    if (columnsOpen && columnsEl && !columnsEl.contains(e.target as Node)) columnsOpen = false;
  }
  function onColumnsKey(e: KeyboardEvent) {
    if (e.key === 'Escape' && columnsOpen) {
      e.stopPropagation();
      columnsOpen = false;
      columnsEl?.querySelector<HTMLElement>('button')?.focus();
    }
  }

  function exportCsv() {
    const blob = new Blob([toCsv(shown)], { type: 'text/csv;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `orbo-clients-${new Date().toISOString().slice(0, 10)}.csv`;
    document.body.append(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  }

  const detail = (r: Row) => href(`/clients/${r.mac}`);
  const sortLabel = (k: SortKey) => t(`clients.col.${k}`);
  const ariaSort = (k: SortKey) =>
    view.sort === k ? (view.dir === 'desc' ? 'descending' : 'ascending') : undefined;
  const caption = $derived(
    t('clients.caption', {
      n: shown.length,
      col: sortLabel(view.sort),
      dir: t(`clients.dir.${view.dir}`),
    }),
  );
</script>

<svelte:window onclick={onWindowClick} />

{#snippet sortHead(k: SortKey, right = false)}
  <th scope="col" class={[right && 'right']} aria-sort={ariaSort(k)}>
    <button type="button" class={['sort', view.sort === k && 'on']} onclick={() => sortBy(k)}>
      {sortLabel(k)}
      {#if view.sort === k}<Icon name={view.dir === 'desc' ? 'arrow-down' : 'arrow-up'} size={12} />{/if}
    </button>
  </th>
{/snippet}

{#snippet badges(r: Row)}
  {#if r.isNew}<Badge tone="info">{t('clients.badge.new')}</Badge>{/if}
  {#if r.blocked}<Badge tone="danger">{t('clients.badge.blocked')}</Badge>{/if}
  {#if r.waiting}<Badge tone="warning">{t('approval.badge')}</Badge>{/if}
  {#if r.ap}<Badge tone="neutral">{t('clients.badge.ap')}</Badge>{/if}
{/snippet}

{#snippet signal(r: Row)}
  {#if r.signal !== undefined}
    {const lvl = $derived(signalLevel(r.signal))}
    {const n = $derived(signalBars(r.signal))}
    <span class="sig {lvl}">
      <span class="bars" aria-hidden="true">
        {#each [4, 7, 10, 13] as h, i (h)}<span class={[i < n && 'on']} style:height="{h}px"></span>{/each}
      </span>
      <span class="num strong">{t('clients.dbm', { n: r.signal })}</span>
      <span class="sr-only">{t(`clients.signal.${lvl}`)}</span>
    </span>
  {:else if r.wired}
    <span class="muted">{t('clients.wired')}</span>
  {:else}
    <span class="muted" aria-label={t('clients.none')}>—</span>
  {/if}
{/snippet}

{#snippet card(r: Row)}
  <a class={['card', r.isNew && 'fresh']} href={detail(r)}>
    <span class={['ico', 'big', r.blocked && 'blocked', r.network]}><Icon name={r.icon} size={20} /></span>
    <span class="card-main">
      <span class="name-line"><strong class="card-name">{r.name}</strong>{@render badges(r)}</span>
      <span class="muted num small ellipsis">{[r.ip, r.connection].filter(Boolean).join(' · ')}</span>
      <span class="name-line small">
        <RoleTag role={networkRole(r.network)}>{networkLabel(r)}</RoleTag>
        {#if r.vendor}<span class="muted">{r.vendor}</span>{/if}
      </span>
    </span>
    {#if r.usage !== undefined}
      <span class="card-usage">
        <strong class="num">{formatBytes(r.usage)}</strong>
        <span class="muted tiny">{t('clients.h24')}</span>
      </span>
    {/if}
  </a>
{/snippet}

{#if clients.status === 'loading'}
  <LoadingSkeleton shape="table" what={t('nav.clients')} />
{:else if clients.error && !clients.data}
  <ErrorBanner error={clients.error} what={t('clients.what')} onRetry={clients.reload} />
{:else}
  {#if clients.error}
    <ErrorBanner
      error={clients.error}
      what={t('clients.what')}
      onRetry={clients.reload}
      at={clients.failedAt}
    />
  {/if}
  <div class="head">
    <h2 class="title">{headline}</h2>
    <span class="muted small live">{t('clients.live')}</span>
  </div>

  <Waiting clients={clients.data} status={approval.data} onChange={reloadApproval} />

  <div class="toolbar" role="toolbar" aria-label={t('clients.toolbar')}>
    <SearchBar
      class="filter"
      bind:value={view.q}
      shortcut={false}
      placeholder={t('clients.filter')}
      aria-label={t('clients.filter')}
    />
    <div class="chips" role="group" aria-label={t('clients.show')}>
      {#each FILTERS.filter((f) => f !== 'ap' || chipCounts.ap || view.filter === 'ap') as f (f)}
        <button type="button" class="chip" aria-pressed={view.filter === f} onclick={() => (view.filter = f)}>
          {t(`clients.chip.${f}`)} <span class="n">{chipCounts[f]}</span>
        </button>
      {/each}
    </div>
    {#if !phone.current}
      <div class="actions">
        <!-- svelte-ignore a11y_no_static_element_interactions -->
        <div class="menu-wrap" bind:this={columnsEl} onkeydown={onColumnsKey}>
          <Button
            iconEnd="chevron-down"
            aria-expanded={columnsOpen}
            aria-haspopup="true"
            onclick={() => (columnsOpen = !columnsOpen)}
          >
            {t('clients.columns')}
          </Button>
          {#if columnsOpen}
            <div class="menu" role="group" aria-label={t('clients.columns')}>
              {#each COLUMNS as c (c)}
                <label class="menu-item">
                  <input type="checkbox" checked={visible(c)} onchange={() => toggleColumn(c)} />
                  {t(`clients.colname.${c}`)}
                </label>
              {/each}
            </div>
          {/if}
        </div>
        <Button icon="arrow-down" onclick={exportCsv} disabled={!shown.length}>{t('clients.export')}</Button>
      </div>
    {/if}
  </div>

  {#if !rows.length}
    <EmptyState icon="clients" title={t('clients.empty.title')} body={t('clients.empty.body')} />
  {:else if !shown.length}
    <EmptyState icon="search" title={t('clients.nomatch.title')} body={t('clients.nomatch.body')}>
      {#snippet action()}
        <Button onclick={() => ((view.q = ''), (view.filter = 'all'))}>{t('clients.nomatch.clear')}</Button>
      {/snippet}
    </EmptyState>
  {:else if phone.current}
    {const newOnes = $derived(view.filter === 'all' && !view.q ? shown.filter((r) => r.isNew) : [])}
    {#if newOnes.length}
      <h3 class="overline">{t('clients.group.new')}</h3>
      <div class="cards">
        {#each newOnes as r (r.mac)}{@render card(r)}{/each}
      </div>
    {/if}
    <h3 class="overline">
      {t('clients.group.all', { col: sortLabel(view.sort).toLowerCase(), dir: t(`clients.dir.${view.dir}`) })}
    </h3>
    <div class="cards">
      {#each shown as r (r.mac)}{@render card(r)}{/each}
    </div>
  {:else}
    <!-- Scrolls sideways when the columns do not fit: focusable so the keyboard can scroll it. -->
    <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
    <div class="table-wrap" tabindex="0" role="region" aria-label={caption}>
      <table>
        <caption class="sr-only">{caption}</caption>
        <thead>
          <tr>
            {@render sortHead('name')}
            {#if visible('ip')}{@render sortHead('ip')}{/if}
            {#if visible('mac')}<th scope="col">{t('clients.col.mac')}</th>{/if}
            {#if visible('network')}{@render sortHead('network')}{/if}
            {#if visible('connection')}{@render sortHead('connection')}{/if}
            {#if visible('signal')}{@render sortHead('signal')}{/if}
            {#if visible('speed')}{@render sortHead('speed', true)}{/if}
            {#if visible('usage') && hasUsage}{@render sortHead('usage', true)}{/if}
          </tr>
        </thead>
        <tbody>
          {#each shown as r (r.mac)}
            <tr class={[!r.online && 'offline']}>
              <td>
                <div class="name-cell">
                  <span class={['ico', r.blocked && 'blocked']}><Icon name={r.icon} size={16} /></span>
                  <span class="name-col">
                    <span class="name-line">
                      <a class="name" href={detail(r)}>{r.name}</a>{@render badges(r)}
                    </span>
                    {#if r.vendor}<span class="muted tiny">{r.vendor}</span>{/if}
                  </span>
                </div>
              </td>
              {#if visible('ip')}<td class="num">{r.ip ?? '—'}</td>{/if}
              {#if visible('mac')}<td class="mono muted">{r.mac}</td>{/if}
              {#if visible('network')}
                <td><RoleTag role={networkRole(r.network)}>{networkLabel(r)}</RoleTag></td>
              {/if}
              {#if visible('connection')}<td class="nowrap">{r.connection}</td>{/if}
              {#if visible('signal')}<td class="nowrap">{@render signal(r)}</td>{/if}
              {#if visible('speed')}
                <td class="right num nowrap">
                  {#if r.speed}
                    <span>↓ {mbps(r.speed.down)}</span><span class="muted up">↑ {mbps(r.speed.up)}</span>
                  {:else}
                    <span class="muted">—</span>
                  {/if}
                </td>
              {/if}
              {#if visible('usage') && hasUsage}
                <td class="right num strong nowrap">{r.usage !== undefined ? formatBytes(r.usage) : '—'}</td>
              {/if}
            </tr>
          {/each}
        </tbody>
      </table>
    </div>
  {/if}

  <div class="foot muted small">
    <span>{footer}</span>
    <span class="legend">{t('clients.footer.legend')}</span>
  </div>

  {#if approval.data}<ApprovalCard status={approval.data} />{/if}
{/if}

<style>
  .head {
    display: flex;
    align-items: center;
    gap: 8px 16px;
    flex-wrap: wrap;
  }
  .title {
    margin: 0;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .live {
    margin-left: auto;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
  }
  .tiny {
    font-size: 12px;
    line-height: 16px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .mono {
    font-family: var(--font-mono);
    font-size: 12px;
  }
  .strong {
    font-weight: 600;
  }
  .nowrap {
    white-space: nowrap;
  }
  .ellipsis {
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .toolbar {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 12px;
  }
  .toolbar :global(.filter) {
    width: 280px;
    max-width: 100%;
  }
  .chips {
    display: flex;
    flex-wrap: wrap;
    gap: 6px;
  }
  .chip {
    height: 32px;
    padding: 0 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-pill);
    background: var(--surface);
    font: inherit;
    font-size: 13px;
    font-weight: 500;
    color: var(--ink);
    cursor: pointer;
    display: inline-flex;
    align-items: center;
    gap: 6px;
    white-space: nowrap;
    flex-shrink: 0;
  }
  .chip .n {
    color: var(--ink-muted);
    font-variant-numeric: tabular-nums;
  }
  .chip[aria-pressed='true'] {
    background: var(--accent-tint);
    border-color: var(--accent);
    color: var(--accent-ink);
    font-weight: 600;
  }
  .chip[aria-pressed='true'] .n {
    color: var(--accent-ink);
  }
  .actions {
    display: flex;
    gap: 8px;
    margin-left: auto;
  }
  .menu-wrap {
    position: relative;
  }
  .menu {
    position: absolute;
    right: 0;
    top: calc(100% + 4px);
    z-index: 20;
    min-width: 180px;
    padding: 6px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    box-shadow: var(--shadow-overlay);
    display: flex;
    flex-direction: column;
  }
  .menu-item {
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 6px 8px;
    border-radius: var(--radius-sm);
    font-size: 13px;
    cursor: pointer;
  }
  .menu-item:hover {
    background: var(--surface-sunken);
  }
  .table-wrap {
    /* positioned: keeps the sr-only header text inside the scroller, not widening the page */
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
    height: 46px;
    padding: 6px 12px;
    border-bottom: 1px solid var(--border);
    vertical-align: middle;
  }
  tbody tr:last-child td {
    border-bottom: 0;
  }
  tbody tr:hover {
    background: var(--surface-sunken);
  }
  tr.offline td {
    color: var(--ink-muted);
  }
  .right {
    text-align: right;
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
  .sort:hover,
  .sort.on {
    color: var(--ink);
  }
  .name-cell {
    display: flex;
    align-items: center;
    gap: 10px;
  }
  .name-col {
    display: flex;
    flex-direction: column;
    min-width: 0;
  }
  .name-line {
    display: flex;
    align-items: center;
    gap: 6px;
    flex-wrap: wrap;
  }
  .name {
    color: var(--ink);
    font-weight: 600;
    text-decoration: none;
  }
  .name:hover {
    color: var(--accent);
    text-decoration: underline;
  }
  .ico {
    width: 32px;
    height: 32px;
    border-radius: 9px;
    background: var(--surface-sunken);
    color: var(--ink-muted);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .ico.big {
    width: 40px;
    height: 40px;
    border-radius: 12px;
  }
  .ico.blocked {
    background: var(--danger-tint);
    color: var(--danger);
  }
  .sig {
    display: inline-flex;
    align-items: center;
    gap: 8px;
  }
  .bars {
    display: inline-flex;
    align-items: flex-end;
    gap: 2px;
    height: 13px;
  }
  .bars span {
    width: 4px;
    border-radius: 1px;
    background: var(--border);
  }
  .good {
    color: var(--success);
  }
  .fair {
    color: var(--warning);
  }
  .weak {
    color: var(--danger);
  }
  .bars .on {
    background: currentColor;
  }
  .up {
    margin-left: 8px;
  }
  .foot {
    display: flex;
    flex-wrap: wrap;
    gap: 4px 16px;
  }
  .legend {
    margin-left: auto;
  }
  .overline {
    margin: 4px 0 0;
    font-size: 12px;
    font-weight: 700;
    letter-spacing: 0.06em;
    text-transform: uppercase;
    color: var(--ink-muted);
  }
  .cards {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  .card {
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: 72px;
    padding: 12px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
    color: var(--ink);
    text-decoration: none;
  }
  .card:hover {
    background: var(--surface-sunken);
  }
  .card.fresh {
    border-color: var(--accent);
  }
  .card-main {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 3px;
  }
  .card-usage {
    display: flex;
    flex-direction: column;
    align-items: flex-end;
  }
  .ico.iot {
    color: var(--role-iot);
  }

  /* Touch (phones, tablets): finger-sized chips and sortable headers. */
  @media (max-width: 639.98px), (pointer: coarse) {
    .chip {
      height: var(--touch-target, 44px);
      padding: 0 14px;
      font-size: 14px;
    }
    .sort {
      min-height: var(--touch-target, 44px);
    }
  }
  @media (max-width: 639.98px) {
    .toolbar :global(.filter) {
      width: 100%;
    }
    .chips {
      flex-wrap: nowrap;
      overflow-x: auto;
      margin: 0 -16px;
      padding: 0 16px 4px;
    }
    .live,
    .legend {
      margin-left: 0;
    }
    .title {
      font-size: 16px;
      line-height: 22px;
    }
  }
</style>
