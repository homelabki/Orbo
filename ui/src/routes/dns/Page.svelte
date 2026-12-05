<!--
  @component
  DNS & filtering (#55): where lookups go (DNS-over-HTTPS providers), blocklists with their counts and
  update schedule, today's top blocked domains and recent lookups (with the query log on), the allowlist,
  rebind protection and the local domain. Lists are downloaded by the router's cron job, never in the
  browser. Every change is staged into safe apply (pending banner, apply with rollback, Keep / Revert).
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, ok, type DnsLog, type DnsLogEntry, type Result } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Stat from '$lib/components/Stat.svelte';
  import Table, { type Column } from '$lib/components/Table.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import AllowCard from './AllowCard.svelte';
  import ListsCard from './ListsCard.svelte';
  import { advanced, clock, deviceNames, headline, num, stats, type Configs } from './model';
  import SafetyCard from './SafetyCard.svelte';
  import { stageDns, type Failure } from './stage';
  import UpstreamCard from './UpstreamCard.svelte';

  /** Configs this screen reads; https-dns-proxy may be missing on a hand-made install. */
  const CONFIGS = ['dhcp', 'orbo', 'https-dns-proxy'];

  async function loadConfigs(): Promise<Result<Configs>> {
    const rs = await Promise.all(CONFIGS.map((c) => backend.uci.get(c)));
    const out: Configs = {};
    for (const [i, r] of rs.entries()) {
      if (r.ok) out[CONFIGS[i]!] = r.data;
      else if (r.error.kind !== 'not-found' || CONFIGS[i] === 'dhcp') return r;
    }
    return ok(out);
  }

  const LOOKUPS = 8;
  const dns = resource(() => backend.dns.status(), { poll: 15_000 });
  const log = resource(() => backend.dns.log({ limit: LOOKUPS }), { poll: 10_000 });
  const cfg = resource(loadConfigs);
  const leases = resource(() => backend.hosts.leases(), { poll: 60_000 });

  // Read everything again after each safe-apply step (staged, applied, kept, reverted, rolled back).
  let seen: string | null = null;
  $effect(() => {
    const s = apply.status;
    const k = `${s?.state}:${s?.changes}:${s?.last?.outcome}@${s?.last?.at}`;
    untrack(() => {
      if (seen !== null && k !== seen) {
        void dns.reload();
        void log.reload();
        void cfg.reload();
      }
      seen = k;
    });
  });

  const now = $derived.by(() => {
    void dns.data;
    return Math.floor(Date.now() / 1000);
  });
  const head = $derived(dns.data ? headline(dns.data) : null);
  const tiles = $derived(dns.data ? stats(dns.data, now) : []);
  const names = $derived(deviceNames(leases.data?.dhcp_leases, cfg.data ?? {}));
  const device = (ip: string | undefined) => (ip ? (names.get(ip) ?? ip) : '');
  const files = $derived(cfg.data ? advanced(cfg.data) : []);

  async function setAllow(allow: string[]): Promise<Failure | null> {
    const f = await stageDns(() => backend.dns.setFiltering({ allow }));
    void dns.reload();
    return f;
  }

  let logBusy = $state(false);
  let logFailure = $state<Failure | null>(null);
  async function setLog(on: boolean) {
    logBusy = true;
    logFailure = await stageDns(() => backend.dns.setFiltering({ query_log: on }));
    logBusy = false;
    void dns.reload();
  }
  let allowFailure = $state<Failure | null>(null);
  async function allowTop(domain: string) {
    if (!dns.data) return;
    allowFailure = await setAllow([...dns.data.allow, domain]);
  }

  const topCols: Column<TopRow>[] = [
    { key: 'domain', label: t('dns.top.domain') },
    { key: 'count', label: t('dns.top.count'), align: 'right', numeric: true },
    { key: 'action', label: t('dns.top.actions'), align: 'right' },
  ];
  type TopRow = DnsLog['top_blocked'][number] & { allowed: boolean };
  const topRows = $derived<TopRow[]>(
    (log.data?.top_blocked ?? []).map((d) => ({ ...d, allowed: !!dns.data?.allow.includes(d.domain) })),
  );
  type LogRow = DnsLogEntry & { key: string };
  const logCols: Column<LogRow>[] = [
    { key: 'time', label: t('dns.log.time'), numeric: true, muted: true },
    { key: 'device', label: t('dns.log.device') },
    { key: 'domain', label: t('dns.log.domain'), mono: true },
    { key: 'result', label: t('dns.log.result') },
  ];
  const logRows = $derived<LogRow[]>((log.data?.entries ?? []).map((e, i) => ({ ...e, key: `${e.t}:${i}` })));

  const RESULT_TONE = { blocked: 'danger', allowed: 'success', cached: 'info', local: 'neutral' } as const;
</script>

{#if dns.status === 'loading' && !dns.data}
  <LoadingSkeleton shape="grid" count={2} what={t('dns.what')} />
{:else if !dns.data}
  {#if dns.error}
    <ErrorBanner
      error={dns.error}
      what={t('dns.what')}
      reassure
      at={dns.failedAt}
      retrying={dns.refreshing}
      onRetry={dns.reload}
    />
  {/if}
{:else}
  {@const s = dns.data}
  {@const l = log.data}
  <div class="head">
    <div class="head-text">
      <h2 class="title">{head?.title}</h2>
      <p class="lead">{head?.body}</p>
    </div>
    <Badge tone={s.filtering ? 'success' : 'neutral'}>
      {s.filtering ? t('dns.badge.on') : t('dns.badge.off')}
    </Badge>
  </div>

  {#if dns.error}
    <ErrorBanner error={dns.error} what={t('dns.what')} onRetry={dns.reload} retrying={dns.refreshing} />
  {/if}
  {#if s.capped}
    <Banner tone="warning" flat>{t('dns.capped', { max: num(s.max_domains) })}</Banner>
  {/if}
  {#if !s.cron}
    <Banner tone="warning" flat>{t('dns.noCron')}</Banner>
  {/if}

  <section class="stats" aria-label={t('dns.stat.today')}>
    {#each tiles as tile (tile.label)}
      <Stat class="stat" label={tile.label} value={tile.value} sub={tile.sub} />
    {/each}
  </section>

  <div class="grid">
    <div class="half" id="dns-upstream"><UpstreamCard status={s} /></div>
    <div class="half" id="adblock"><ListsCard status={s} {now} onreload={dns.reload} /></div>

    <div class="narrow">
      <Card title={t('dns.top.title')} meta={t('dns.top.meta')}>
        {#if !l?.enabled}
          <p class="muted small">{t('dns.top.needsLog')}</p>
        {:else if !l.top_blocked.length}
          <p class="muted small">{s.filtering ? t('dns.top.none') : t('dns.top.filteringOff')}</p>
        {:else}
          <Table dense caption={t('dns.top.caption')} columns={topCols} rows={topRows} rowKey="domain">
            {#snippet cell({ row, column })}
              {#if column.key === 'domain'}
                <span class="cell">
                  <span class="mono ink">{row.domain}</span>
                  {#if row.client}
                    <span class="muted tiny">{t('dns.top.mostly', { device: device(row.client) })}</span>
                  {/if}
                </span>
              {:else if column.key === 'count'}
                <span class="strong">{num(row.count)}</span>
              {:else}
                <Button
                  size="sm"
                  variant="ghost"
                  disabled={row.allowed}
                  aria-label={row.allowed
                    ? t('dns.top.allowed', { domain: row.domain })
                    : t('dns.top.allow', { domain: row.domain })}
                  onclick={() => allowTop(row.domain)}
                >
                  {row.allowed ? t('dns.top.allowedShort') : t('dns.top.allowShort')}
                </Button>
              {/if}
            {/snippet}
          </Table>
        {/if}
        {#if allowFailure}
          <Banner tone="danger" flat>{allowFailure.message}</Banner>
        {/if}
      </Card>
    </div>

    <div class="wide" id="dns-query-log">
      <Card title={t('dns.log.title')} meta={l?.enabled ? t('dns.log.meta') : undefined}>
        {#snippet action()}
          {#if l?.enabled}
            <Button size="sm" variant="ghost" disabled={logBusy} onclick={() => setLog(false)}>
              {t('dns.log.turnOff')}
            </Button>
          {/if}
        {/snippet}
        {#if !l?.enabled}
          <div class="privacy">
            <p class="small">{s.query_log ? t('dns.log.afterApply') : t('dns.log.off')}</p>
            <p class="muted tiny">{t('dns.log.privacy')}</p>
            {#if !s.query_log}
              <div>
                <Button variant="primary" disabled={logBusy} onclick={() => setLog(true)}>
                  {t('dns.log.turnOn')}
                </Button>
              </div>
            {/if}
          </div>
        {:else if !l.entries.length}
          <p class="muted small">{t('dns.log.empty')}</p>
        {:else}
          <Table dense caption={t('dns.log.caption')} columns={logCols} rows={logRows} rowKey="key">
            {#snippet cell({ row, column })}
              {#if column.key === 'time'}
                {clock(row.t, true)}
              {:else if column.key === 'device'}
                {device(row.client)}
              {:else if column.key === 'domain'}
                <span class="domain">{row.domain}</span>
              {:else}
                <Badge tone={RESULT_TONE[row.result]}>{t(`dns.log.r.${row.result}`)}</Badge>
              {/if}
            {/snippet}
          </Table>
        {/if}
        {#if logFailure}
          <Banner tone="danger" flat>{logFailure.message}</Banner>
        {/if}
      </Card>
    </div>

    <div class="narrow" id="dns-allowlist"><AllowCard allow={s.allow} onchange={setAllow} /></div>
    <div class="wide" id="dns-local">
      {#if cfg.data}
        <SafetyCard rebind={s.rebind_protection} cfg={cfg.data} />
      {/if}
    </div>
  </div>

  {#if files.length}
    <details class="advanced">
      <summary>
        <strong>{t('dns.advanced.title')}</strong>
        <span class="muted small">{t('dns.advanced.text')}</span>
      </summary>
      <div class="files">
        {#each files as f (f.path)}
          <div class="file">
            <span class="path">{f.path}</span>
            <pre>{f.text}</pre>
          </div>
        {/each}
      </div>
    </details>
  {/if}
{/if}

<style>
  .head {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 12px 16px;
  }
  .head-text {
    flex: 1 1 320px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .title {
    margin: 0;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .lead {
    margin: 0;
    color: var(--ink-muted);
    font-size: 13px;
  }
  .stats {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 12px;
  }
  .stats > :global(.stat) {
    background: var(--surface);
    border: 1px solid var(--border);
  }
  @media (min-width: 900px) {
    .stats {
      grid-template-columns: repeat(4, minmax(0, 1fr));
      gap: 16px;
    }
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
    display: flex;
    flex-direction: column;
  }
  .grid > * > :global(*) {
    flex: 1;
  }
  @container page (min-width: 1000px) {
    .grid {
      align-items: stretch;
    }
    .half {
      grid-column: span 6;
    }
    .wide {
      grid-column: span 7;
    }
    .narrow {
      grid-column: span 5;
    }
  }
  .muted {
    color: var(--ink-muted);
  }
  .ink {
    color: var(--ink);
  }
  .small {
    font-size: 13px;
    margin: 0;
  }
  .tiny {
    font-size: 12px;
    margin: 0;
  }
  .mono {
    font-family: var(--font-mono);
  }
  .strong {
    font-weight: 600;
  }
  .cell {
    display: flex;
    flex-direction: column;
  }
  .domain {
    overflow-wrap: anywhere;
  }
  .privacy {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .privacy p {
    margin: 0;
  }
  .advanced {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
    padding: 16px 20px;
  }
  summary {
    cursor: pointer;
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 4px 10px;
    min-height: 24px;
  }
  .files {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 320px), 1fr));
    gap: 16px;
    margin-top: 14px;
  }
  .file {
    display: flex;
    flex-direction: column;
    gap: 6px;
    min-width: 0;
  }
  .path {
    font-family: var(--font-mono);
    font-size: 12px;
    color: var(--ink-muted);
  }
  pre {
    margin: 0;
    padding: 14px 16px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    font-family: var(--font-mono);
    font-size: 12px;
    line-height: 18px;
    color: var(--ink);
    white-space: pre;
    overflow-x: auto;
  }
  @media (pointer: coarse) {
    summary {
      min-height: var(--touch-target);
    }
  }
</style>
