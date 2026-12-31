<!--
  @component
  Channel advisor: the router scans its neighbours (`wifi.advise`) and says per band whether to keep the
  channel or switch, with the number of nearby networks per channel. "Switch to channel N" stages it.
-->
<script lang="ts">
  import { clockTime } from '$lib/apply/format';
  import type { WifiAdvice } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import Segmented from '$lib/components/Segmented.svelte';
  import { stage } from '../internet/stage';
  import { bandLabel, tn } from './format';
  import { radioOps, type Configs, type Radio } from './model';

  interface Props {
    cfg: Configs;
    radios: Radio[];
    advice: WifiAdvice[] | undefined;
    loading: boolean;
    onrescan: () => void;
    /** channel plan (#356): this router has access points, which the advisor does not look at. */
    several?: boolean;
  }

  let { cfg, radios, advice, loading, onrescan, several = false }: Props = $props();

  const bands = $derived((advice ?? []).filter((a) => a.band && a.band !== '60g'));
  let pick = $state<string>('');
  const shown = $derived(
    bands.find((a) => a.radio === pick) ?? bands.find((a) => a.band === '5g') ?? bands[0],
  );
  const max = $derived(Math.max(1, ...(shown?.channels ?? []).map((c) => c.networks)));
  const scanned = $derived.by(() => {
    const at = Math.max(0, ...(advice ?? []).map((a) => a.scanned_at ?? 0));
    if (!at) return undefined;
    return clockTime(at);
  });
  let failure = $state<string | null>(null);
  let busy = $state(false);

  function message(a: WifiAdvice): { tone: 'success' | 'warning' | 'info'; title: string; body: string } {
    const cur = a.channels.find((c) => c.current);
    const rec = a.channels.find((c) => c.channel === a.recommended);
    if (a.skipped && !a.channels.length)
      return { tone: 'info', title: t(`wifi.advice.skip.${a.skipped}`), body: t('wifi.advice.skipBody') };
    if (a.action === 'switch' && rec)
      return {
        tone: 'warning',
        title: t('wifi.advice.switch', {
          band: bandLabel(a.band ?? ''),
          channel: a.channel ?? '',
          count: cur?.networks ?? 0,
        }),
        body: tn('wifi.advice.switchBody', rec.networks, { channel: rec.channel }),
      };
    const reason = a.reason ?? 'least-crowded';
    return {
      tone: 'success',
      title: t(`wifi.advice.keep.${reason}`, { channel: a.channel ?? '' }),
      body: tn('wifi.advice.keepBody', Math.max(0, cur?.networks ?? 0), { channel: a.channel ?? '' }),
    };
  }

  async function switchTo(a: WifiAdvice) {
    const r = radios.find((x) => x.section === a.radio);
    if (!r || !a.recommended) return;
    busy = true;
    failure = await stage(
      radioOps(cfg, r, String(a.recommended), r.width),
      t('wifi.label.channel', { band: bandLabel(r.band), channel: a.recommended }),
    );
    busy = false;
  }
</script>

<Card title={t('wifi.advice.title')} meta={scanned ? t('wifi.advice.scanned', { time: scanned }) : undefined}>
  {#snippet action()}
    <Button variant="ghost" size="sm" icon="refresh" onclick={onrescan} disabled={loading}>
      {t(loading ? 'wifi.advice.scanning' : 'wifi.advice.rescan')}
    </Button>
  {/snippet}
  {#if !advice}
    <Skeleton lines={4} announce />
  {:else if !shown}
    <p class="muted">{t('wifi.advice.none')}</p>
  {:else}
    {#if bands.length > 1}
      <Segmented
        plain
        label={t('wifi.advice.band')}
        options={bands.map((a) => ({ value: a.radio, label: bandLabel(a.band ?? '') }))}
        value={shown.radio}
        onchange={(v) => (pick = v)}
      />
    {/if}
    {const m = $derived(message(shown))}
    <Banner tone={m.tone} title={m.title}>
      {m.body}
      {#snippet actions()}
        {#if shown.action === 'switch' && shown.recommended}
          <Button size="sm" onclick={() => switchTo(shown)} disabled={busy}>
            {t('wifi.advice.switchTo', { channel: shown.recommended })}
          </Button>
        {/if}
      {/snippet}
    </Banner>
    {#if shown.channels.length}
      <div class="chart-head">
        <strong>{t('wifi.advice.chart', { band: bandLabel(shown.band ?? '') })}</strong>
        <span class="legend">
          <i class="sw mine"></i>{t('wifi.advice.yours')}<i class="sw"></i>{t('wifi.advice.others')}
        </span>
      </div>
      <ul class="bars" aria-label={t('wifi.advice.chart', { band: bandLabel(shown.band ?? '') })}>
        {#each shown.channels as c (c.channel)}
          <li
            class={{ mine: c.current, dfs: c.dfs }}
            aria-label={t(c.current ? 'wifi.advice.barMine' : 'wifi.advice.bar', {
              channel: c.channel,
              count: c.networks,
            })}
          >
            <span class="n" aria-hidden="true">{c.networks}</span>
            <span class="bar" style:height="{Math.max(2, (c.networks / max) * 80)}px" aria-hidden="true"
            ></span>
            <span class="ch" aria-hidden="true">{c.channel}</span>
          </li>
        {/each}
      </ul>
      {#if shown.channels.some((c) => c.dfs)}
        <p class="muted small">{t('wifi.advice.dfs')}</p>
      {/if}
    {/if}
    {#each bands.filter((a) => a.radio !== shown.radio && a.action === 'switch' && a.recommended) as a (a.radio)}
      <div class="other">
        <div class="text">
          <strong>
            {t('wifi.advice.otherTitle', { band: bandLabel(a.band ?? ''), channel: a.channel ?? '' })}
          </strong>
          <span class="muted small">
            {tn(
              'wifi.advice.switchBody',
              a.channels.find((c) => c.channel === a.recommended)?.networks ?? 0,
              {
                channel: a.recommended ?? '',
              },
            )}
          </span>
        </div>
        <Button size="sm" onclick={() => switchTo(a)} disabled={busy}>
          {t('wifi.advice.switchTo', { channel: a.recommended ?? '' })}
        </Button>
      </div>
    {/each}
    {#if several}<p class="muted small">{t('wifi.plan.advisor')}</p>{/if}
    {#if failure}<Banner tone="danger">{failure}</Banner>{/if}
  {/if}
</Card>

<style>
  .chart-head {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 6px 12px;
    font-size: 13px;
  }
  .legend {
    margin-left: auto;
    display: inline-flex;
    align-items: center;
    gap: 6px;
    font-size: 12px;
  }
  .sw {
    width: 10px;
    height: 10px;
    border-radius: 3px;
    background: var(--border-strong);
    margin-left: 6px;
  }
  .sw.mine {
    background: var(--accent);
  }
  .bars {
    list-style: none;
    margin: 0;
    padding: 0 2px;
    display: flex;
    align-items: flex-end;
    gap: 3px;
    min-height: 112px;
    overflow-x: auto;
  }
  .bars li {
    flex: 1 0 14px;
    min-width: 14px;
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 3px;
    font-size: 11px;
    line-height: 14px;
    color: var(--ink-muted);
    font-variant-numeric: tabular-nums;
  }
  .bar {
    display: block;
    width: 100%;
    border-radius: 3px 3px 0 0;
    background: var(--border-strong);
  }
  .mine .bar {
    background: var(--accent);
  }
  .mine .ch {
    font-weight: 700;
    color: var(--accent-ink);
  }
  .ch {
    border-top: 1px solid var(--border);
    width: 100%;
    text-align: center;
    padding-top: 2px;
  }
  .other {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px 20px;
    padding-top: 14px;
    border-top: 1px solid var(--border);
  }
  .text {
    flex: 1 1 200px;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 12px;
  }
</style>
