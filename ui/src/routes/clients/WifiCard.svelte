<!--
  @component
  Wi-Fi quality of a device over the last 24 hours (#355), on its detail page: what it means in a sentence, the
  access point it uses, the signal and the link rate over time, and its moves from one band or access point to another.
-->
<script lang="ts">
  import type { WifiQualityOf } from '$api';
  import { t } from '$i18n';
  import AreaChart from '$lib/components/AreaChart.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Card from '$lib/components/Card.svelte';
  import { clockTime } from '$lib/apply/format';
  import { linkLabel, VERDICT_TONE, wifiSeries } from './wifi-quality';

  let { name, quality }: { name: string; quality: WifiQualityOf } = $props();

  let view = $state<'signal' | 'rate'>('signal');
  const d = $derived(quality.device);
  const s = $derived(d ? wifiSeries(d.points, quality.now, quality.step) : null);
  const moves = $derived(d ? [...d.history].reverse().slice(0, 6) : []);
  /** Whether an access point other than this router is in the picture: then each is named. */
  const named = $derived(
    !!d && (!!d.link.ap || d.points.some((p) => p.ap) || d.history.some((m) => m.from.ap || m.to.ap)),
  );
  const mbps = (n: number | undefined) => t('unit.mbps', { n: n ?? 0 });
  const last = $derived(d?.points.at(-1));
</script>

{#if d && s}
  <Card title={t('clients.wifi.title')}>
    {#snippet action()}
      {#if d.verdict}<Badge tone={VERDICT_TONE[d.verdict]}>{t(`clients.wifi.badge.${d.verdict}`)}</Badge>{/if}
    {/snippet}
    <p>
      {t(`clients.wifi.say.${d.verdict ?? 'early'}`, { name, ap: d.link.ap ?? t('clients.wifi.thisRouter') })}
    </p>
    <p class="muted small">{t('clients.wifi.on', { link: linkLabel(d.link, true) })}</p>
    <div class="seg" role="group" aria-label={t('clients.wifi.show')}>
      {#each ['signal', 'rate'] as const as v (v)}
        <button type="button" aria-pressed={view === v} onclick={() => (view = v)}>
          {t(`clients.wifi.${v}`)}
        </button>
      {/each}
    </div>
    {#if view === 'signal'}
      <!-- -100 dBm at the bottom, -30 at the top -->
      <AreaChart
        label={t('clients.wifi.signalAria', { name })}
        height={130}
        max={70}
        series={[
          {
            name: t('clients.wifi.signal'),
            values: s.signal,
            current: t('clients.wifi.dbm', { n: d.signal }),
          },
        ]}
        tip={(i) => (s.at[i] ? [clockTime(s.at[i]!.t), t('clients.wifi.dbm', { n: s.at[i]!.signal })] : [])}
        xLabels={s.labels}
      />
    {:else}
      <AreaChart
        label={t('clients.wifi.rateAria', { name })}
        height={130}
        series={[
          { name: t('clients.wifi.toDevice'), values: s.tx, current: mbps(last?.tx) },
          { name: t('clients.wifi.fromDevice'), values: s.rx, current: mbps(last?.rx) },
        ]}
        tip={(i) =>
          s.at[i] ? [clockTime(s.at[i]!.t), `↓ ${mbps(s.at[i]!.tx)}`, `↑ ${mbps(s.at[i]!.rx)}`] : []}
        xLabels={s.labels}
      />
    {/if}
    {#if moves.length}
      <h3>{t('clients.wifi.moves')}</h3>
      <ul>
        {#each moves as m (m.t)}
          <li>
            <span class="muted">{clockTime(m.t)}</span>
            {linkLabel(m.from, named, m.from.ssid !== m.to.ssid)} → {linkLabel(
              m.to,
              named,
              m.from.ssid !== m.to.ssid,
            )}
          </li>
        {/each}
      </ul>
    {:else}
      <p class="muted small">{t('clients.wifi.noMoves')}</p>
    {/if}
    <p class="muted small">{t('clients.wifi.scope')}</p>
  </Card>
{/if}

<style>
  p,
  h3 {
    margin: 0;
  }
  h3 {
    font-size: 13px;
    font-weight: 600;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 12px;
  }
  .seg {
    display: inline-flex;
    gap: 6px;
  }
  .seg button {
    font: inherit;
    font-size: 13px;
    padding: 4px 12px;
    min-height: 32px;
    border: 1px solid var(--border);
    border-radius: var(--radius-pill);
    background: var(--surface);
    color: var(--ink);
    cursor: pointer;
  }
  .seg button[aria-pressed='true'] {
    background: var(--accent-tint);
    color: var(--accent);
    font-weight: 600;
  }
  ul {
    list-style: none;
    margin: 0;
    padding: 0;
    font-size: 13px;
  }
  li {
    display: flex;
    gap: 12px;
    padding: 5px 0;
  }
  @media (pointer: coarse) {
    .seg button {
      min-height: var(--touch-target);
    }
  }
</style>
