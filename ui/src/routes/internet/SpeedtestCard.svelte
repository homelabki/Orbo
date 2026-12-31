<!--
  @component
  Speed test on the Internet page (#309): one row per line the router can test, with its last download,
  upload and bufferbloat grade, and a Run button (the same test as QoS / SQM, `orbo.speedtest`). One
  test at a time: while a line is tested, its row shows the progress and the other buttons wait. Below, the
  tests at a chosen time (#397) and what the last one says about each line.
-->
<script lang="ts">
  import { backend, type WanOverview } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import { href } from '$lib/router.svelte';
  import { dataSize, speedtestRun } from '$lib/speedtest/run.svelte';
  import SpeedtestControls from '$lib/speedtest/SpeedtestControls.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { daysAgo, gradeTone, mbit } from '../qos/model';
  import { uplinkName } from './format';
  import type { Configs } from './ops';
  import { speedRows } from './speedtest';
  import { lastText, whenText } from './speedsched';
  import SpeedScheduleModal from './SpeedScheduleModal.svelte';

  interface Props {
    cfg: Configs;
    overview: WanOverview;
    /** The uplinks in the page's order. */
    order: string[];
  }

  let { cfg, overview, order }: Props = $props();

  const settings = resource(() => backend.speedtest.settings(), { connection: null });
  const history = resource(() => backend.speedtest.history({ limit: 30 }), { connection: null });
  const run = speedtestRun({ onend: () => void history.reload() });
  // scheduled speed tests (#397)
  const schedule = resource(() => backend.speedtest.schedule(), { connection: null });
  let editing = $state(false);
  const said = (iface: string) => {
    const l = schedule.data?.lines.find((x) => x.iface === iface);
    return l ? lastText(schedule.data!, l) : null;
  };

  const rows = $derived(speedRows(settings.data, history.data ?? [], order));
  const several = $derived(rows.length > 1);
  const name = (iface: string) => uplinkName(iface, cfg, overview);
  const speed = (bps: number) => t('unit.mbps', { n: mbit(bps) });
  const when = (ts: number) => {
    const d = new Date(ts * 1000);
    const days = daysAgo(ts, Date.now());
    const time = d.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
    if (days === 0) return t('qos.when.today', { time });
    if (days === 1) return t('qos.when.yesterday', { time });
    return t('qos.when.date', { date: d.toLocaleDateString([], { day: 'numeric', month: 'short' }), time });
  };
</script>

{#if settings.data}
  <Card title={t('internet.speedtest.title')} meta={t('internet.speedtest.meta')}>
    {#snippet action()}
      <a class="link" href={href('/qos')}>{t('internet.speedtest.more')}</a>
    {/snippet}
    {#if !rows.length}
      <p class="muted small">{t('internet.speedtest.none')}</p>
    {/if}
    {#each rows as r (r.iface)}
      <div class="row" data-iface={r.iface}>
        <div class="text">
          <strong>{name(r.iface)}</strong>
          {#if r.last}
            <span class="num">
              {t('internet.speedtest.result', { down: speed(r.last.down_bps), up: speed(r.last.up_bps) })}
              {#if r.last.grade}
                <Badge tone={gradeTone(r.last.grade)}>{t('qos.head.grade', { grade: r.last.grade })}</Badge>
              {/if}
            </span>
            <span class="muted small">{t('internet.speedtest.when', { when: when(r.last.ts) })}</span>
          {:else}
            <span class="muted small">{t('internet.speedtest.never')}</span>
          {/if}
          {#if said(r.iface)}
            {const s = $derived(said(r.iface)!)}
            <span class={['small', s.tone === 'warning' ? 'warn' : 'muted']}>
              {t('internet.speedsched.last', { text: s.text })}
            </span>
          {/if}
          {#if !r.allowed}
            <span class="muted small">{t('internet.speedtest.needsMwan3')}</span>
          {/if}
        </div>
        <div class="controls">
          <SpeedtestControls
            {run}
            iface={r.iface}
            disabled={!r.allowed}
            variant={several ? 'secondary' : 'primary'}
            ariaLabel={several ? t('internet.speedtest.runOn', { line: name(r.iface) }) : undefined}
          />
        </div>
      </div>
    {/each}
    {#if schedule.data}
      <div class="row schedule">
        <div class="text">
          <strong>{t('internet.speedsched.title')}</strong>
          <span class="muted small">{whenText(schedule.data)}</span>
        </div>
        <Button
          size="sm"
          onclick={() => (editing = true)}
          aria-label={t(schedule.data.enabled ? 'internet.speedsched.edit' : 'internet.speedsched.setUp')}
        >
          {t(schedule.data.enabled ? 'internet.edit' : 'internet.speedsched.set')}
        </Button>
      </div>
    {/if}
    {#if run.status}
      <p class="muted tiny">
        {t('qos.test.uses', { server: run.status.server, size: dataSize(run.status.estimate.bytes) })}
      </p>
    {/if}
  </Card>
{/if}

{#if editing && schedule.data}
  <SpeedScheduleModal
    schedule={schedule.data}
    {name}
    onclose={() => (editing = false)}
    onsaved={(s) => {
      editing = false;
      schedule.data = s;
    }}
  />
{/if}

<style>
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 10px 24px;
    padding: 12px 0;
    border-top: 1px solid var(--border);
  }
  .row:first-of-type {
    border-top: none;
    padding-top: 0;
  }
  .text {
    flex: 1 1 240px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .num {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px 10px;
    font-variant-numeric: tabular-nums;
  }
  .controls {
    flex: 0 1 260px;
    min-width: 0;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  .warn {
    color: var(--warning);
    font-weight: 600;
  }
  .tiny {
    font-size: 12px;
    line-height: 17px;
  }
  .link {
    color: var(--accent);
    font-size: 13px;
    font-weight: 600;
    min-height: 24px;
    display: inline-flex;
    align-items: center;
  }
  .link:hover {
    color: var(--accent-hover);
  }
</style>
