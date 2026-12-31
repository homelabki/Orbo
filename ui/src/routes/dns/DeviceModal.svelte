<!--
  @component
  DNS statistics (#294): one device's day — lookups and blocked, its last lookup, lookups per hour over
  24 h, its most looked-up and blocked names (Allow next to each blocked one).
-->
<script lang="ts">
  import { backend } from '$api';
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Stat from '$lib/components/Stat.svelte';
  import { href } from '$lib/router.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import Bars from './Bars.svelte';
  import { bars, rows } from './insights';
  import { clock, num } from './model';
  import TopList from './TopList.svelte';

  interface Props {
    client: string;
    name: string;
    /** The home's lookups over the last 24 h, for "x% of the home" (0: not shown). */
    homeLookups: number;
    allow: string[];
    onallow: (domain: string) => void;
    onclose: () => void;
  }
  let { client, name, homeLookups, allow, onallow, onclose }: Props = $props();

  const r = resource(() => backend.dns.stats({ range: '24h', client }));
  const d = $derived(r.data?.device);
  const pct = (a: number, b: number) => (b > 0 ? Math.round((a / b) * 100) : 0);
</script>

<Modal
  open
  title={t('dns.ins.dev.title', { device: name })}
  description={t('dns.ins.dev.desc', { address: client })}
  onClose={onclose}
  width={520}
  class="dns-device"
>
  {#if d}
    <div class="tiles">
      <Stat
        label={t('dns.ins.dev.lookups')}
        value={num(d.lookups)}
        sub={homeLookups ? t('dns.ins.dev.ofHome', { pct: pct(d.lookups, homeLookups) }) : undefined}
      />
      <Stat
        label={t('dns.ins.dev.blocked')}
        value={num(d.blocked)}
        sub={t('dns.ins.dev.ofOwn', { pct: pct(d.blocked, d.lookups) })}
      />
      <Stat label={t('dns.ins.dev.last')} value={d.last ? clock(d.last.t) : '—'} sub={d.last?.domain} />
    </div>
    <div class="chart">
      <span class="label">{t('dns.ins.dev.perHour')}</span>
      <Bars bars={bars(d.buckets, false)} label={t('dns.ins.dev.chart', { device: name })} height={80} />
    </div>
    <TopList
      title={t('dns.ins.dev.domains')}
      meta={t('dns.ins.today')}
      tone="accent"
      mono
      rows={rows(d.top_domains)}
    />
    <TopList
      title={t('dns.ins.dev.blockedList')}
      meta={t('dns.ins.today')}
      tone="warning"
      mono
      rows={rows(d.top_blocked)}
    >
      {#snippet action(item)}
        {const allowed = $derived(allow.includes(item.domain))}
        <Button
          size="sm"
          variant="secondary"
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
    <p class="note">{t('dns.ins.dev.note')}</p>
  {/if}
  {#snippet footer()}
    <Button variant="ghost" href={href('/clients')} iconEnd="chevron-right">
      {t('dns.ins.dev.clients')}
    </Button>
  {/snippet}
</Modal>

<style>
  .tiles {
    display: grid;
    grid-template-columns: repeat(3, minmax(0, 1fr));
    gap: 12px;
    margin-bottom: 16px;
  }
  .chart {
    display: flex;
    flex-direction: column;
    gap: 8px;
    margin-bottom: 16px;
  }
  .label {
    font-size: 13px;
    font-weight: 600;
  }
  .note {
    margin: 12px 0 0;
    font-size: 12px;
    color: var(--ink-muted);
  }
</style>
