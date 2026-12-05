<!--
  @component
  DNS statistics (#294, board "1 · grid of cards"): counters, lookups over 24 h or 7 days (allowed vs
  blocked), then three top-10 lists: most looked-up, most blocked (with Allow) and busiest devices. A
  device opens its own figures (DeviceModal). Only while the query log is on; nothing is kept otherwise.
-->
<script lang="ts">
  import { backend, type DnsRange } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Segmented from '$lib/components/Segmented.svelte';
  import Stat from '$lib/components/Stat.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import Bars from './Bars.svelte';
  import DeviceModal from './DeviceModal.svelte';
  import { bars, chartLabel, counters, rows } from './insights';
  import TopList from './TopList.svelte';

  interface Props {
    /** The query log is on (as the router runs it). */
    enabled: boolean;
    /** It is set in the config (maybe not applied yet). */
    configured: boolean;
    filtering: boolean;
    allow: string[];
    device: (ip: string | undefined) => string;
    onallow: (domain: string) => void;
    onlog: (on: boolean) => void;
    busy: boolean;
    /** Changes when the screen reloads after a safe-apply step. */
    tick?: unknown;
  }
  let { enabled, configured, filtering, allow, device, onallow, onlog, busy, tick }: Props = $props();

  let range = $state<DnsRange>('24h');
  const stats = resource(() => backend.dns.stats({ range }), { poll: 60_000 });
  $effect(() => {
    void range;
    void tick;
    void stats.reload();
  });
  let open = $state<string | null>(null);

  const s = $derived(stats.data);
  const daily = $derived(s?.range === '7d');
  const chart = $derived(s ? bars(s.buckets, daily) : []);
  const ticks = $derived.by(() => {
    if (!chart.length) return [];
    if (daily) return chart.map((b) => b.label);
    return [0, 6, 12, 18].map((i) => chart[i]?.label ?? '').concat(t('dns.ins.now'));
  });
  const when = $derived(t(daily ? 'dns.ins.week' : 'dns.ins.today'));
</script>

<Card title={t('dns.ins.title')} meta={t(daily ? 'dns.ins.meta7d' : 'dns.ins.meta24h')}>
  {#snippet action()}
    {#if enabled}
      <Segmented
        size="sm"
        label={t('dns.ins.period')}
        options={[
          { value: '24h', label: t('dns.ins.24h') },
          { value: '7d', label: t('dns.ins.7d') },
        ]}
        bind:value={range}
      />
    {/if}
  {/snippet}
  {#if !enabled}
    <div class="off">
      <p class="small">{configured ? t('dns.log.afterApply') : t('dns.ins.off')}</p>
      {#if !configured}
        <div>
          <Button variant="primary" disabled={busy} onclick={() => onlog(true)}>{t('dns.log.turnOn')}</Button>
        </div>
      {/if}
    </div>
  {:else if s}
    <Banner tone="info" flat icon="info">
      {t('dns.ins.privacy')}
      {#snippet actions()}
        <Button size="sm" variant="ghost" disabled={busy} onclick={() => onlog(false)}>
          {t('dns.ins.turnOff')}
        </Button>
      {/snippet}
    </Banner>
    <div class="tiles">
      {#each counters(s) as c (c.label)}
        <Stat class="tile" label={c.label} value={c.value} sub={c.sub} />
      {/each}
    </div>
    <div class="legend" aria-hidden="true">
      <span><i class="dot accent"></i>{t('dns.ins.allowed')}</span>
      <span><i class="dot warning"></i>{t('dns.ins.blockedKey')}</span>
    </div>
    <Bars bars={chart} label={chartLabel(s.buckets, daily)} {ticks} />
    <div class="lists">
      <TopList title={t('dns.ins.topDomains')} meta={when} tone="accent" mono rows={rows(s.top_domains)} />
      <TopList title={t('dns.ins.topBlocked')} meta={when} tone="warning" mono rows={rows(s.top_blocked)}>
        {#snippet sub(item)}
          {#if item.client}{t('dns.top.mostly', { device: device(item.client) })}{/if}
        {/snippet}
        {#snippet action(item)}
          {@const allowed = allow.includes(item.domain)}
          <Button
            size="sm"
            variant="ghost"
            disabled={allowed}
            aria-label={allowed
              ? t('dns.top.allowed', { domain: item.domain })
              : t('dns.top.allow', { domain: item.domain })}
            onclick={() => onallow(item.domain)}
          >
            {allowed ? t('dns.top.allowedShort') : t('dns.top.allowShort')}
          </Button>
        {/snippet}
      </TopList>
      <TopList
        title={t('dns.ins.topClients')}
        meta={when}
        tone="success"
        rows={rows(
          s.top_clients.map((c) => ({ ...c, domain: c.client })),
          (c) => device(c.client),
        )}
        onopen={(c) => (open = c.client)}
        openLabel={(r) => t('dns.ins.open', { device: r.name })}
      />
    </div>
    {#if !filtering && !s.top_blocked.length}
      <p class="muted tiny">{t('dns.top.filteringOff')}</p>
    {/if}
  {/if}
</Card>

{#if open}
  <DeviceModal
    client={open}
    name={device(open)}
    homeLookups={s?.range === '24h' ? (s?.lookups ?? 0) : 0}
    {allow}
    {onallow}
    onclose={() => (open = null)}
  />
{/if}

<style>
  .off {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .small {
    margin: 0;
    font-size: 13px;
  }
  .tiles {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 150px), 1fr));
    gap: 12px;
  }
  .tiles > :global(.tile) {
    padding: 12px 14px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .legend {
    display: flex;
    gap: 14px;
    font-size: 12px;
    color: var(--ink-muted);
  }
  .legend span {
    display: flex;
    align-items: center;
    gap: 6px;
  }
  .dot {
    width: 10px;
    height: 10px;
    border-radius: 3px;
  }
  .dot.accent {
    background: var(--accent);
  }
  .dot.warning {
    background: var(--warning);
  }
  .lists {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 240px), 1fr));
    gap: 16px;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .tiny {
    font-size: 12px;
  }
</style>
