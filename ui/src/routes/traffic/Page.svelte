<!--
  @component
  Traffic (#59): usage over the last 24 hours or 30 days from `orbo.traffic` — download and upload per
  hour (or day), the split by network plus "router itself", the busiest devices, the 30-day history and
  the history settings, with the nlbwmon install card for longer per-device history. Every number comes
  from one summary, so the networks and "router itself" add up to the total.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend } from '$api';
  import { t } from '$i18n';
  import AreaChart from '$lib/components/AreaChart.svelte';
  import Card from '$lib/components/Card.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import Select from '$lib/components/Select.svelte';
  import Stat from '$lib/components/Stat.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { toast } from '$lib/toast.svelte';
  import { href } from '$lib/router.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import { describeError } from '$lib/states/describe';
  import { features } from '$lib/states/features.svelte';
  import InstallCard from '$lib/states/InstallCard.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import Segmented from '../internet/Segmented.svelte';
  import {
    axisLabels,
    byNetwork,
    bytes,
    devicesPerNetwork,
    headline,
    networkLabel,
    networkRole,
    pct,
    sum,
    topDevices,
    type Range,
  } from './model';

  let range = $state<Range>('day');
  let network = $state('all');

  const summary = resource(() => backend.traffic.summary({ limit: 0 }), { poll: 60_000 });
  const series = resource(
    () =>
      backend.traffic.series({
        ...(network === 'all' ? { scope: 'total' as const } : { scope: 'interface' as const, id: network }),
        range: range === 'day' ? '24h' : '30d',
        step: range === 'day' ? 3600 : 86400,
      }),
    { poll: 60_000 },
  );
  const days = resource(() => backend.traffic.series({ range: '30d', step: 86400 }), { poll: 300_000 });
  const settings = resource(() => backend.traffic.settings());
  const hints = resource(() => backend.hosts.hints(), { poll: 120_000 });
  const ifaces = resource(() => backend.network.interfaces(), { poll: 120_000 });

  // A new range or network loads its own series.
  let seen = '';
  $effect(() => {
    const k = `${range}:${network}`;
    untrack(() => {
      if (seen && k !== seen) void series.reload();
      seen = k;
    });
  });

  const s = $derived(summary.data);
  const nets = $derived(ifaces.data ?? []);
  const perNet = $derived(s ? devicesPerNetwork(s, range, nets) : {});
  const rows = $derived(s ? byNetwork(s, range, perNet) : []);
  const total = $derived(s ? sum(s[range]) : 0);
  const selected = $derived(
    network === 'all' ? s?.[range] : s?.interfaces.find((i) => i.name === network)?.[range],
  );
  const selTotal = $derived(selected ? sum(selected) : 0);
  const devices = $derived(s ? topDevices(s, range, hints.data, nets, network) : []);
  const netOptions = $derived([
    { value: 'all', label: t('traffic.net.all') },
    ...(s?.interfaces.filter((i) => i.role === 'lan') ?? []).map((i) => ({
      value: i.name,
      label: networkLabel(i.name),
    })),
  ]);

  const hour = (ts: number) =>
    new Date(ts * 1000).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
  const day = (ts: number) => new Date(ts * 1000).toLocaleDateString([], { day: 'numeric', month: 'short' });
  const weekday = (ts: number) =>
    new Date(ts * 1000).toLocaleDateString([], { weekday: 'short', day: 'numeric', month: 'short' });

  const busiest = $derived.by(() => {
    if (!s) return null;
    if (range === 'day') {
      const h = s.day.busiest_hour;
      return h
        ? {
            label: t('traffic.stat.busiestHour'),
            value: t('traffic.hourSpan', { from: hour(h.start), to: hour(h.start + 3600) }),
            sub: bytes(h.down + h.up),
          }
        : null;
    }
    const d = s.month.busiest_day;
    return d
      ? { label: t('traffic.stat.busiestDay'), value: bytes(d.down + d.up), sub: weekday(d.start) }
      : null;
  });

  const chart = $derived.by(() => {
    const d = series.data;
    if (!d) return null;
    const gb = (v: number) => v / 1e9;
    return {
      series: [
        {
          name: t('traffic.down'),
          values: d.down.map(gb),
          current: bytes(selected?.down ?? 0),
        },
        { name: t('traffic.up'), values: d.up.map(gb), current: bytes(selected?.up ?? 0) },
      ],
      labels: axisLabels(d.start, d.step, d.down.length),
    };
  });

  const history = $derived.by(() => {
    const d = days.data;
    if (!d || !s) return null;
    const totals = d.down.map((v, i) => v + (d.up[i] ?? 0));
    const done = totals.slice(0, -1).filter((v) => v > 0);
    const top = Math.max(1, ...totals);
    const last = totals.length - 1;
    return {
      // Totals and the busiest day come from the summary, like the rest of the screen.
      total: sum(s.month),
      avg: done.length ? done.reduce((a, b) => a + b, 0) / done.length : 0,
      best: s.month.busiest_day,
      today: totals.at(-1) ?? 0,
      from: d.start,
      bars: totals.map((v, i) => ({
        h: Math.max(v > 0 ? 2 : 0, (v / top) * 100),
        today: i === last,
        title:
          i === last
            ? t('traffic.days.todayBar', { value: bytes(v) })
            : t('traffic.days.bar', { day: day(d.start + i * 86400), value: bytes(v) }),
        label: i === last ? t('traffic.axis.today') : i % 10 === 0 ? day(d.start + i * 86400) : '',
      })),
    };
  });

  $effect(() => {
    void features.ensure();
  });
  const nlbwmon = $derived(features.get('nlbwmon'));
  let saving = $state(false);
  async function setPersist(on: boolean) {
    saving = true;
    const r = await backend.traffic.configure({ persist: on });
    saving = false;
    if (r.ok) {
      settings.data = r.data;
      toast({ tone: 'success', title: t(on ? 'traffic.history.onToast' : 'traffic.history.offToast') });
    } else {
      toast({ tone: 'danger', title: t('traffic.history.failed'), body: describeError(r.error).reason });
    }
  }
</script>

{#if summary.status === 'loading' && !s}
  <LoadingSkeleton shape="grid" count={4} what={t('traffic.what')} />
{:else if !s}
  {#if summary.error}
    <ErrorBanner
      error={summary.error}
      what={t('traffic.what')}
      reassure
      at={summary.failedAt}
      retrying={summary.refreshing}
      onRetry={summary.reload}
    />
  {/if}
{:else}
  <div class="head">
    <h2 class="title">{headline(s, range, rows)}</h2>
    <Segmented
      label={t('traffic.range')}
      options={[
        { value: 'day', label: t('traffic.range.day') },
        { value: 'month', label: t('traffic.range.month') },
      ]}
      bind:value={range}
    />
    <Select class="net" label={t('traffic.network')} options={netOptions} bind:value={network} />
  </div>

  {#if summary.error}
    <ErrorBanner
      error={summary.error}
      what={t('traffic.what')}
      at={summary.failedAt}
      retrying={summary.refreshing}
      onRetry={summary.reload}
    />
  {/if}

  <div class="grid">
    <div class="w8">
      <Card
        title={t('traffic.chart.title')}
        meta={t(range === 'day' ? 'traffic.chart.metaDay' : 'traffic.chart.metaMonth')}
      >
        <div class="stats four">
          <Stat
            label={t('traffic.stat.total')}
            value={bytes(selTotal)}
            sub={network === 'all' ? t('traffic.net.all') : networkLabel(network)}
          />
          <Stat
            label={t('traffic.stat.down')}
            value={bytes(selected?.down ?? 0)}
            sub={t('traffic.stat.share', { pct: pct(selected?.down ?? 0, selTotal) })}
          />
          <Stat
            label={t('traffic.stat.up')}
            value={bytes(selected?.up ?? 0)}
            sub={t('traffic.stat.share', { pct: pct(selected?.up ?? 0, selTotal) })}
          />
          {#if busiest}
            <Stat label={busiest.label} value={busiest.value} sub={busiest.sub} />
          {/if}
        </div>
        {#if chart}
          <AreaChart
            height={220}
            series={chart.series}
            xLabels={chart.labels}
            label={t(range === 'day' ? 'traffic.chart.labelDay' : 'traffic.chart.labelMonth')}
          />
        {:else if series.error}
          <ErrorBanner error={series.error} what={t('traffic.chart.what')} onRetry={series.reload} />
        {:else}
          <div class="chart-wait" aria-hidden="true"></div>
        {/if}
      </Card>
    </div>

    <div class="w4">
      <Card
        title={t('traffic.net.title')}
        meta={t(range === 'day' ? 'traffic.chart.metaDayShort' : 'traffic.chart.metaMonthShort')}
      >
        <ul class="nets">
          {#each rows as r (r.id)}
            <li>
              <div class="net-head">
                <RoleTag role={r.role}>{r.router ? t('traffic.net.routerTag') : t(`role.${r.role}`)}</RoleTag>
                <strong>{r.label}</strong>
                <strong class="num end">{bytes(sum(r.bytes))}</strong>
              </div>
              <Meter value={pct(sum(r.bytes), total)} label={t('traffic.net.share', { name: r.label })} />
              <span class="muted tiny">
                {#if r.router}
                  {t('traffic.net.routerSub', { down: bytes(r.bytes.down), up: bytes(r.bytes.up) })}
                {:else}
                  {t(r.devices === 1 ? 'traffic.net.subOne' : 'traffic.net.sub', {
                    count: r.devices ?? 0,
                    down: bytes(r.bytes.down),
                    up: bytes(r.bytes.up),
                  })}
                {/if}
              </span>
            </li>
          {/each}
        </ul>
        <p class="muted tiny">{t('traffic.net.routerNote')}</p>
      </Card>
    </div>

    <div class="w7">
      <Card
        title={t('traffic.top.title')}
        meta={t(range === 'day' ? 'traffic.chart.metaDayShort' : 'traffic.chart.metaMonthShort')}
      >
        {#snippet action()}
          <a class="link" href={href('/clients')}>{t('traffic.top.all', { count: s.clients_total })}</a>
        {/snippet}
        {#if s.source === 'none'}
          <p class="muted small">{t('traffic.top.none')}</p>
        {:else if devices.length === 0}
          <p class="muted small">{t('traffic.top.empty')}</p>
        {:else}
          <!-- Scrolls sideways when the columns do not fit: focusable so the keyboard can scroll it. -->
          <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
          <div class="table-wrap" tabindex="0" role="region" aria-label={t('traffic.top.title')}>
            <table class="devices">
              <thead>
                <tr>
                  <th scope="col">{t('traffic.top.device')}</th>
                  <th scope="col">{t('traffic.top.network')}</th>
                  <th scope="col" class="r">{t('traffic.top.down')}</th>
                  <th scope="col" class="r">{t('traffic.top.up')}</th>
                  <th scope="col" class="r">{t('traffic.top.total')}</th>
                  <th scope="col" class="share"><span class="muted">{t('traffic.top.share')}</span></th>
                </tr>
              </thead>
              <tbody>
                {#each devices as d (d.id)}
                  <tr>
                    <td>
                      <strong>{d.name}</strong>
                      {#if d.ip && d.ip !== d.name}<span class="muted tiny num">{d.ip}</span>{/if}
                    </td>
                    <td>
                      {#if d.network}
                        <RoleTag role={networkRole(d.network)}>{networkLabel(d.network)}</RoleTag>
                      {/if}
                    </td>
                    <td class="r num">{bytes(d.bytes.down)}</td>
                    <td class="r num">{bytes(d.bytes.up)}</td>
                    <td class="r num"><strong>{bytes(d.total)}</strong></td>
                    <td class="share">
                      <Meter value={d.share} label={t('traffic.top.shareOf', { name: d.name })} />
                    </td>
                  </tr>
                {/each}
              </tbody>
            </table>
          </div>
        {/if}
      </Card>
    </div>

    <div class="w5 stack">
      <Card title={t('traffic.days.title')} meta={history ? bytes(history.total) : undefined}>
        {#if history}
          <div class="stats three">
            <Stat
              label={t('traffic.stat.total')}
              value={bytes(history.total)}
              sub={t('traffic.days.span', { from: day(history.from), to: t('traffic.axis.today') })}
            />
            <Stat label={t('traffic.days.avg')} value={bytes(history.avg)} />
            {#if history.best}
              <Stat
                label={t('traffic.stat.busiestDay')}
                value={bytes(history.best.down + history.best.up)}
                sub={weekday(history.best.start)}
              />
            {/if}
          </div>
          <figure
            class="bars"
            role="img"
            aria-label={t('traffic.days.label', { total: bytes(history.total), avg: bytes(history.avg) })}
          >
            <div class="cols">
              {#each history.bars as b, i (i)}
                <span class={['bar', b.today && 'today']} style:height="{b.h}%" title={b.title}></span>
              {/each}
            </div>
            <div class="cols labels" aria-hidden="true">
              {#each history.bars as b, i (i)}<span>{b.label}</span>{/each}
            </div>
          </figure>
          <p class="muted tiny">{t('traffic.days.todayNote', { value: bytes(history.today) })}</p>
        {:else if days.error}
          <ErrorBanner error={days.error} what={t('traffic.days.what')} onRetry={days.reload} />
        {/if}
      </Card>

      <Card title={t('traffic.history.title')}>
        {#if settings.data}
          <Toggle
            label={t('traffic.history.persist')}
            description={t('traffic.history.persistText')}
            checked={settings.data.persist}
            disabled={saving}
            onchange={(e) => setPersist((e.currentTarget as HTMLInputElement).checked)}
          />
        {/if}
        {#if nlbwmon && !nlbwmon.installed}
          <InstallCard feature="nlbwmon" />
        {:else if settings.data?.source === 'nlbwmon'}
          <p class="muted small">{t('traffic.history.nlbwmon')}</p>
        {/if}
        {#if settings.data}
          <details>
            <summary>{t('traffic.advanced')}</summary>
            <pre class="mono">/etc/config/orbo › traffic
option persist '{settings.data.persist ? 1 : 0}'
option save_interval '{settings.data.save_interval}'
option db '{settings.data.db}'
{t('traffic.advancedSource', { source: settings.data.source })}</pre>
          </details>
        {/if}
      </Card>
    </div>
  </div>
{/if}

<style>
  .head {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 12px 16px;
  }
  .title {
    margin: 0;
    flex: 1 1 420px;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .head :global(.net) {
    width: 200px;
  }
  /* The design has no visible label next to the network picker; screen readers still get it. */
  .head :global(.net .label) {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
    white-space: nowrap;
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(12, minmax(0, 1fr));
    gap: 16px;
    align-items: start;
  }
  .grid > * {
    grid-column: span 12;
    min-width: 0;
  }
  .stack {
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
  @container page (min-width: 1000px) {
    .w8 {
      grid-column: span 8;
    }
    .w4 {
      grid-column: span 4;
    }
    .w7 {
      grid-column: span 7;
    }
    .w5 {
      grid-column: span 5;
    }
  }
  .stats {
    display: grid;
    gap: 10px;
    grid-template-columns: repeat(2, minmax(0, 1fr));
  }
  @media (min-width: 720px) {
    .stats.four {
      grid-template-columns: repeat(4, minmax(0, 1fr));
    }
    .stats.three {
      grid-template-columns: repeat(3, minmax(0, 1fr));
    }
  }
  .chart-wait {
    height: 240px;
  }
  .nets {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .nets li {
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding: 10px 0;
    border-bottom: 1px solid var(--border);
  }
  .net-head {
    display: flex;
    align-items: center;
    gap: 8px;
    min-width: 0;
  }
  .end {
    margin-left: auto;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
  }
  .tiny {
    font-size: 12px;
    line-height: 17px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .link {
    font-size: 13px;
    min-height: 44px;
    display: inline-flex;
    align-items: center;
  }
  .table-wrap {
    overflow-x: auto;
  }
  .devices {
    width: 100%;
    border-collapse: collapse;
    font-size: 13px;
  }
  .devices th,
  .devices td {
    text-align: left;
    padding: 8px 8px;
    border-bottom: 1px solid var(--border);
    white-space: nowrap;
  }
  .devices th {
    font-weight: 600;
    color: var(--ink-muted);
    font-size: 12px;
  }
  .devices td:first-child {
    white-space: normal;
    min-width: 140px;
  }
  .devices td:first-child .tiny {
    margin-left: 4px;
  }
  .devices .r {
    text-align: right;
  }
  .devices .share {
    width: 110px;
    min-width: 80px;
  }
  .bars {
    margin: 0;
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .cols {
    display: grid;
    grid-template-columns: repeat(30, minmax(0, 1fr));
    gap: 3px;
    align-items: end;
  }
  .cols:not(.labels) {
    height: 150px;
    border-bottom: 1px solid var(--border-strong);
  }
  .bar {
    display: block;
    border-radius: 3px 3px 0 0;
    background: var(--chart-1);
  }
  .bar.today {
    opacity: 0.4;
  }
  .labels span {
    font-size: 11px;
    color: var(--ink-muted);
    white-space: nowrap;
    overflow: visible;
  }
  details summary {
    cursor: pointer;
    font-size: 13px;
    font-weight: 500;
    min-height: 44px;
    display: flex;
    align-items: center;
  }
  .mono {
    margin: 8px 0 0;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-family: var(--font-mono);
    font-size: 12px;
    line-height: 18px;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }
</style>
