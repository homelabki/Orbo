<!--
  @component
  A device's usage history on its detail page (#39): download and upload per day over 7 or 30 days.
  `series` is the device's daily traffic (30 days), loaded by the page.
-->
<script lang="ts">
  import type { TrafficSeries } from '$api';
  import { t } from '$i18n';
  import AreaChart from '$lib/components/AreaChart.svelte';
  import Card from '$lib/components/Card.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { sparseLabels, usageDays } from './detail';
  import { formatBytes } from './model';

  interface Props {
    /** The device's name, for the chart's label. */
    name: string;
    series: TrafficSeries | null | undefined;
    /** The series could not be loaded. */
    failed: boolean;
  }

  let { name, series, failed }: Props = $props();

  let range = $state<7 | 30>(7);
  const usage = $derived(series ? usageDays(series, range) : null);
  const usageLine = $derived(
    usage
      ? [
          t('clients.detail.usage.total', {
            days: range,
            down: formatBytes(usage.totalDown),
            up: formatBytes(usage.totalUp),
          }),
          usage.busiest ? t('clients.detail.usage.busiest', { day: usage.busiest }) : '',
        ]
          .filter(Boolean)
          .join(' ')
      : '',
  );
</script>

<Card title={t('clients.detail.usage.title')}>
  <div class="row between">
    <span class="muted small">{t('clients.detail.usage.sub')}</span>
    <div class="seg" role="group" aria-label={t('clients.detail.usage.range')}>
      <button type="button" aria-pressed={range === 7} onclick={() => (range = 7)}>
        {t('clients.detail.usage.d7')}
      </button>
      <button type="button" aria-pressed={range === 30} onclick={() => (range = 30)}>
        {t('clients.detail.usage.d30')}
      </button>
    </div>
  </div>
  {#if usage}
    <AreaChart
      label={t('clients.detail.usage.aria', { name, days: range })}
      height={170}
      series={[
        {
          name: t('clients.detail.usage.down'),
          values: usage.down,
          current: t('clients.detail.usage.today', { v: formatBytes(series!.down.at(-1) ?? 0) }),
        },
        {
          name: t('clients.detail.usage.up'),
          values: usage.up,
          current: t('clients.detail.usage.today', { v: formatBytes(series!.up.at(-1) ?? 0) }),
        },
      ]}
      xLabels={sparseLabels(usage.labels)}
    />
    <span class="muted tiny">
      {usageLine}
    </span>
  {:else if failed}
    <p class="muted small m0">{t('clients.detail.usage.none')}</p>
  {:else}
    <LoadingSkeleton shape="card" what={t('clients.detail.usage.title')} />
  {/if}
</Card>

<style>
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
  .m0 {
    margin: 0;
  }
  .row {
    display: flex;
    align-items: center;
    gap: 8px;
    flex-wrap: wrap;
  }
  .between {
    justify-content: space-between;
  }
  .seg {
    display: inline-flex;
    padding: 3px;
    gap: 2px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .seg button {
    height: 28px;
    padding: 0 12px;
    border: 0;
    border-radius: 6px;
    background: transparent;
    font: inherit;
    font-weight: 600;
    font-size: 12px;
    color: var(--ink-muted);
    cursor: pointer;
  }
  @media (pointer: coarse) {
    .seg button {
      height: 40px;
    }
  }
  .seg button[aria-pressed='true'] {
    background: var(--surface);
    color: var(--ink);
    box-shadow: var(--shadow-1);
  }
  @media (max-width: 639.98px) {
    .seg button {
      height: var(--touch-target);
    }
  }
</style>
