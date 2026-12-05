<!--
  @component
  Connection quality over time (#254): latency, jitter and loss of the Internet (each uplink with dual WAN)
  over the last 5 or 15 minutes, hour or 24 hours, outages shaded on the graph and failovers marked, the latest
  ones listed. Data: `orbo.wan quality`, sampled once a minute by the router and kept in its RAM.
  Live (#308): the last 60 s, `orbo.wan qualityLive` every 2 s while Live is chosen and the page is visible;
  the points stay in this component's memory.
-->
<script lang="ts">
  import { backend, type ConnectionQuality, type QualityLive, type WanOverview } from '$api';
  import { t } from '$i18n';
  import AreaChart, { type Mark } from '$lib/components/AreaChart.svelte';
  import Card from '$lib/components/Card.svelte';
  import Segmented from '$lib/components/Segmented.svelte';
  import Stat from '$lib/components/Stat.svelte';
  import { ifaceName } from '$lib/uplinks';
  import { at, buckets, failovers, lines, outages, stats, within, type LineId } from './quality';
  import { liveAdd, liveQuality, period, RANGES, series, type Range } from './quality'; // live view (#308)

  interface Props {
    quality: ConnectionQuality;
    overview: WanOverview;
  }

  let { quality, overview }: Props = $props();

  let range = $state<Range>('24h');
  let picked = $state<LineId | null>(null);

  // live view (#308): rounds polled while Live is chosen, dropped when another period is.
  const live = $derived(range === 'live');
  const enabled = $derived(quality.enabled);
  let rounds = $state<QualityLive[]>([]);

  $effect(() => {
    if (!live || !enabled) return;
    let stop = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const tick = async () => {
      let wait = 2000;
      if (!document.hidden) {
        const r = await backend.wan.qualityLive();
        if (stop) return;
        if (r.ok) {
          rounds = liveAdd(rounds, r.data);
          // The first call only starts a round (about 1 s): ask again soon.
          wait = rounds.length ? r.data.interval * 1000 : 1200;
        }
      }
      if (!stop) timer = setTimeout(tick, wait);
    };
    void tick();
    return () => {
      stop = true;
      clearTimeout(timer);
      rounds = [];
    };
  });

  const p = $derived(period(range));
  const source0 = $derived(live ? liveQuality(rounds) : quality);
  const all = $derived(lines(source0, overview));
  const line = $derived(all.find((l) => l.id === picked) ?? all[0]);
  const name = (id: LineId) => (id === 'internet' ? t('internet.quality.internet') : ifaceName(id, overview));

  const to = $derived((source0.updated ?? Math.floor(Date.now() / 60_000) * 60) + p.step);
  const from = $derived(to - p.seconds);
  const samples = $derived(line ? within(line.samples, from, to) : []);
  const s = $derived(stats(samples, line?.id, p.step));
  const points = $derived(live ? series(samples, p.points) : buckets(samples, from, to, p.points));

  const outs = $derived(line ? outages({ id: line.id, samples }, p.step) : []);
  const moves = $derived(all.length > 1 ? failovers(source0).filter((f) => f.t >= from && f.t < to) : []);

  const clock = (ts: number) =>
    new Date(ts * 1000).toLocaleTimeString([], {
      hour: '2-digit',
      minute: '2-digit',
      ...(live ? { second: '2-digit' as const } : {}),
      hourCycle: 'h23',
    });
  /** An outage's length: seconds under a minute (#308), else minutes. */
  const duration = (sec: number) =>
    sec < 60
      ? t('internet.quality.seconds', { n: Math.max(1, Math.round(sec)) })
      : t('internet.quality.minutes', { n: Math.round(sec / 60) });
  const META: Record<Range, () => string> = {
    live: () => t('internet.quality.lastLive'),
    '5m': () => t('internet.quality.last5m'),
    '15m': () => t('internet.quality.last15m'),
    '1h': () => t('internet.quality.lastHour'),
    '24h': () => t('internet.quality.lastDay'),
  };
  const LABEL: Record<Range, () => string> = {
    live: () => t('internet.quality.live'),
    '5m': () => t('internet.quality.5m'),
    '15m': () => t('internet.quality.15m'),
    '1h': () => t('internet.quality.1h'),
    '24h': () => t('internet.quality.24h'),
  };

  const marks = $derived<Mark[]>([
    ...outs.map((o) => ({
      from: at(o.from, from, to),
      to: at(o.to, from, to),
      tone: 'danger' as const,
      label: t('internet.quality.outageAt', { from: clock(o.from), to: clock(o.to) }),
    })),
    ...moves.map((f) => ({
      from: at(f.t, from, to),
      tone: 'warning' as const,
      label: t('internet.quality.failoverAt', { time: clock(f.t), name: name(f.to) }),
    })),
  ]);

  const xLabels = $derived(Array.from({ length: 5 }, (_, i) => clock(from + ((to - from) * i) / 4)));

  /** Newest first, five at most. */
  const incidents = $derived(
    [
      ...outs.map((o) => ({
        t: o.from,
        tone: 'danger' as const,
        text: o.ongoing
          ? t('internet.quality.outageNow', { from: clock(o.from) })
          : t('internet.quality.outageRow', {
              from: clock(o.from),
              to: clock(o.to),
              duration: duration(o.to - o.from),
            }),
      })),
      ...moves.map((f) => ({
        t: f.t,
        tone: 'warning' as const,
        text: t('internet.quality.failoverRow', { time: clock(f.t), from: name(f.from), to: name(f.to) }),
      })),
    ]
      .sort((a, b) => b.t - a.t)
      .slice(0, 5),
  );

  const ms = (v: number | undefined) => (v === undefined ? '—' : t('internet.quality.ms', { n: v }));

  /** Tooltip of chart point `i` (#308): its time, then latency, jitter and lost pings. */
  const fig = (v: number | undefined, f: (n: number) => string) =>
    v === undefined || Number.isNaN(v) ? '—' : f(v);
  const tip = (i: number) => {
    const ts = points.t[i];
    if (ts === undefined || Number.isNaN(ts)) return [];
    const head = range === '24h' ? `${clock(ts)}–${clock(ts + 300)}` : clock(ts);
    if ([points.ms[i], points.jitter[i], points.loss[i]].every((v) => v === undefined || Number.isNaN(v)))
      return [head, t('internet.quality.nothing')];
    return [
      head,
      `${t('internet.quality.latency')}: ${fig(points.ms[i], (n) => t('internet.quality.ms', { n }))}`,
      `${t('internet.quality.jitter')}: ${fig(points.jitter[i], (n) => t('internet.quality.ms', { n }))}`,
      `${t('internet.quality.loss')}: ${fig(points.loss[i], (n) => t('internet.quality.pct', { n }))}`,
    ];
  };
  const source = $derived(
    source0.uplinks.find((x) => line && (x.interface === line.id || line.id === 'internet')) ??
      quality.uplinks.find((x) => line && (x.interface === line.id || line.id === 'internet')),
  );
</script>

<Card title={t('internet.quality.title')} meta={META[range]()}>
  {#snippet action()}
    <Segmented
      size="sm"
      label={t('internet.quality.range')}
      options={RANGES.map((r) => ({ value: r, label: LABEL[r]() }))}
      bind:value={range}
    />
  {/snippet}

  {#if !quality.enabled}
    <p class="muted small m0">{t('internet.quality.off')}</p>
  {:else if !line || !samples.length}
    <p class="muted small m0">{t(live ? 'internet.quality.liveEmpty' : 'internet.quality.empty')}</p>
  {:else}
    {#if all.length > 1}
      <Segmented
        size="sm"
        label={t('internet.quality.uplink')}
        options={all.map((l) => ({ value: l.id, label: name(l.id) }))}
        value={line.id}
        onchange={(v) => (picked = v)}
      />
    {/if}
    <div class="stats">
      <Stat label={t('internet.quality.latency')} value={ms(s.ms)} />
      <Stat label={t('internet.quality.jitter')} value={ms(s.jitter)} />
      <Stat
        label={t('internet.quality.loss')}
        value={s.loss === undefined ? '—' : t('internet.quality.pct', { n: s.loss })}
        tone={(s.loss ?? 0) >= 5 ? 'danger' : (s.loss ?? 0) >= 1 ? 'warning' : undefined}
      />
      <Stat
        label={t('internet.quality.outages')}
        value={String(s.outages)}
        sub={s.outages ? duration(s.outageSeconds) : undefined}
        tone={s.outages ? 'danger' : undefined}
      />
    </div>
    <AreaChart
      label={t('internet.quality.aria', { name: name(line.id) })}
      height={150}
      fill={false}
      series={[
        { name: t('internet.quality.latency'), values: points.ms },
        { name: t('internet.quality.jitter'), values: points.jitter },
      ]}
      {marks}
      {xLabels}
      {tip}
    />
    <AreaChart
      label={t('internet.quality.lossAria', { name: name(line.id) })}
      height={56}
      series={[{ name: t('internet.quality.loss'), values: points.loss }]}
      {marks}
      {tip}
    />
    {#if incidents.length}
      <ul class="incidents">
        {#each incidents as i (i.t + i.text)}
          <li><span class={['dot', i.tone]}></span>{i.text}</li>
        {/each}
      </ul>
    {/if}
    <p class="muted tiny m0">
      {t(
        live
          ? 'internet.quality.howLive'
          : source?.gateway
            ? 'internet.quality.howGateway'
            : 'internet.quality.how',
        {
          targets: source?.targets.join(', ') ?? '',
          count: quality.count,
        },
      )}
    </p>
  {/if}
</Card>

<style>
  .stats {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(120px, 1fr));
    gap: 8px;
  }
  .incidents {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 4px;
    font-size: 13px;
  }
  .incidents li {
    display: flex;
    align-items: center;
    gap: 8px;
  }
  .dot {
    width: 8px;
    height: 8px;
    border-radius: 50%;
    flex: none;
  }
  .dot.danger {
    background: var(--danger);
  }
  .dot.warning {
    background: var(--warning);
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
  }
  .tiny {
    font-size: 12px;
  }
  .m0 {
    margin: 0;
  }
</style>
