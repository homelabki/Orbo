<!--
  @component
  Connection quality over time (#254): latency, jitter and loss of the Internet (each uplink with dual WAN)
  over the last hour or 24 hours, outages shaded on the graph and failovers marked, the latest ones listed.
  Data: `orbo.wan quality`, sampled once a minute by the router and kept in its RAM.
-->
<script lang="ts">
  import type { ConnectionQuality, WanOverview } from '$api';
  import { t } from '$i18n';
  import AreaChart, { type Mark } from '$lib/components/AreaChart.svelte';
  import Card from '$lib/components/Card.svelte';
  import Segmented from '$lib/components/Segmented.svelte';
  import Stat from '$lib/components/Stat.svelte';
  import { ifaceName } from '$lib/uplinks';
  import { at, buckets, failovers, lines, outages, stats, within, type LineId } from './quality';

  interface Props {
    quality: ConnectionQuality;
    overview: WanOverview;
  }

  let { quality, overview }: Props = $props();

  type Range = '1h' | '24h';
  let range = $state<Range>('24h');
  let picked = $state<LineId | null>(null);

  const all = $derived(lines(quality, overview));
  const line = $derived(all.find((l) => l.id === picked) ?? all[0]);
  const name = (id: LineId) => (id === 'internet' ? t('internet.quality.internet') : ifaceName(id, overview));

  const to = $derived((quality.updated ?? Math.floor(Date.now() / 60_000) * 60) + 60);
  const from = $derived(to - (range === '1h' ? 3600 : 86400));
  const samples = $derived(line ? within(line.samples, from, to) : []);
  const s = $derived(stats(samples, line?.id));
  const points = $derived(buckets(samples, from, to, range === '1h' ? 60 : 288));

  const outs = $derived(line ? outages({ id: line.id, samples }) : []);
  const moves = $derived(all.length > 1 ? failovers(quality).filter((f) => f.t >= from && f.t < to) : []);

  const clock = (ts: number) =>
    new Date(ts * 1000).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
  const mins = (n: number) => t('internet.quality.minutes', { n: Math.max(1, n) });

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
              duration: mins((o.to - o.from) / 60),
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
  const source = $derived(
    quality.uplinks.find((x) => line && (x.interface === line.id || line.id === 'internet')),
  );
</script>

<Card
  title={t('internet.quality.title')}
  meta={t(range === '1h' ? 'internet.quality.lastHour' : 'internet.quality.lastDay')}
>
  {#snippet action()}
    <Segmented
      size="sm"
      label={t('internet.quality.range')}
      options={[
        { value: '1h', label: t('internet.quality.1h') },
        { value: '24h', label: t('internet.quality.24h') },
      ]}
      bind:value={range}
    />
  {/snippet}

  {#if !quality.enabled}
    <p class="muted small m0">{t('internet.quality.off')}</p>
  {:else if !line || !samples.length}
    <p class="muted small m0">{t('internet.quality.empty')}</p>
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
        sub={s.outages ? mins(s.outageMinutes) : undefined}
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
    />
    <AreaChart
      label={t('internet.quality.lossAria', { name: name(line.id) })}
      height={56}
      series={[{ name: t('internet.quality.loss'), values: points.loss }]}
      {marks}
    />
    {#if incidents.length}
      <ul class="incidents">
        {#each incidents as i (i.t + i.text)}
          <li><span class={['dot', i.tone]}></span>{i.text}</li>
        {/each}
      </ul>
    {/if}
    <p class="muted tiny m0">
      {t(source?.gateway ? 'internet.quality.howGateway' : 'internet.quality.how', {
        targets: source?.targets.join(', ') ?? '',
        count: quality.count,
      })}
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
