<!--
  @component
  What's open (#396): everything reachable from the Internet, with an opinion on each and a way to close it.
  The report is model.ts, from UCI and the live state. Closing is staged into safe apply; the shell shows the
  pending banner, the countdown and Keep / Revert.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, ok, type Result } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import { readOnly } from '$lib/access.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import { href } from '$lib/router.svelte';
  import { readConfigs } from '$lib/states/configs';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import type { Configs } from '../firewall/model';
  import { stage } from '../firewall/stage';
  import { analyse, type Item, type LineState, type Sources, type Verdict } from './model';

  const CONFIGS = ['network', 'firewall', 'orbo', 'wireless', 'dhcp', 'upnpd'];

  async function load(): Promise<Result<Sources>> {
    // Without `network` nothing can be said. A missing `firewall` is reported as unknown by the model.
    const [cfg, ifaces, exposure, upnp, tailscale, leases, hints] = await Promise.all([
      readConfigs<Configs>(CONFIGS, 'network'),
      backend.network.interfaces(),
      backend.exposure.status(),
      backend.upnp.status(),
      backend.tailscale.status(),
      backend.hosts.leases(),
      backend.hosts.hints(),
    ]);
    if (!cfg.ok) return cfg;
    const data = <T,>(r: Result<T>) => (r.ok ? r.data : undefined);
    return ok({
      cfg: cfg.data,
      ifaces: data(ifaces),
      exposure: data(exposure),
      upnp: data(upnp),
      tailscale: data(tailscale),
      leases: data(leases)?.dhcp_leases,
      hints: data(hints),
    });
  }

  const src = resource(load, { poll: 60_000 });

  // Read again after each safe-apply step (staged, applied, kept, reverted).
  let seen: string | null = null;
  $effect(() => {
    const k = apply.step;
    untrack(() => {
      if (seen !== null && k !== seen) void src.reload();
      seen = k;
    });
  });

  const r = $derived(src.data ? analyse(src.data) : null);
  const count = (v: Verdict) => r?.items.filter((i) => i.verdict === v).length ?? 0;
  /** This browser came in through an uplink's address: closing can cut it off. */
  const outside = $derived(!!r?.lines.some((l) => l.address === location.hostname));

  const head = $derived.by((): { tone: 'danger' | 'warning' | 'success'; title: string } => {
    const close = count('close');
    const check = count('check');
    if (r?.firewallOff) return { tone: 'danger', title: t('exposure.head.off') };
    if (close)
      return {
        tone: 'danger',
        title: close === 1 ? t('exposure.head.close.one') : t('exposure.head.close.many', { n: close }),
      };
    if (check)
      return {
        tone: 'warning',
        title: check === 1 ? t('exposure.head.check.one') : t('exposure.head.check.many', { n: check }),
      };
    // Never "nothing" or "fine" while a source is missing.
    if (r?.unknown.length) return { tone: 'warning', title: t('exposure.head.unknown') };
    return { tone: 'success', title: t(r?.items.length ? 'exposure.head.fine' : 'exposure.head.none') };
  });

  const TONE = { close: 'danger', check: 'warning', fine: 'success', normal: 'neutral' } as const;
  const LINE = {
    public: 'info',
    cgnat: 'warning',
    private: 'neutral',
    none: 'neutral',
  } as const satisfies Record<LineState, string>;

  let busy = $state(false);
  let failure = $state<string | null>(null);

  async function close(i: Item) {
    if (!i.close) return;
    busy = true;
    failure = await stage(i.close, t('exposure.label', { name: i.title }));
    busy = false;
  }
</script>

{#snippet entry(i: Item)}
  <li>
    <div class="text">
      <span class="name">
        <strong>{i.title}</strong>
        {#if i.ports}<span class="muted num">{i.ports}</span>{/if}
        {#if i.family}<Badge>{i.family}</Badge>{/if}
      </span>
      <span>{i.why}</span>
      <span class="muted small">
        {t('exposure.item.to', { target: i.target })} · {t('exposure.item.by', { who: i.who })}
      </span>
    </div>
    {#if i.verdict !== 'normal'}
      <Badge tone={TONE[i.verdict]}>{t(`exposure.verdict.${i.verdict}`)}</Badge>
      <div class="acts">
        {#if i.close}
          <Button
            size="sm"
            variant={i.verdict === 'close' ? 'danger-quiet' : 'secondary'}
            disabled={busy || readOnly()}
            aria-label={t('exposure.closeName', { name: i.title })}
            onclick={() => close(i)}
          >
            {t('exposure.close')}
          </Button>
        {/if}
        {#if i.link}
          <Button
            size="sm"
            variant="ghost"
            href={href(i.link.path)}
            aria-label={t('exposure.openFor', { screen: i.link.label, name: i.title })}
          >
            {t('exposure.open', { screen: i.link.label })}
          </Button>
        {/if}
      </div>
    {/if}
  </li>
{/snippet}

{#if !r}
  {#if src.error}
    <Banner tone="warning">{t('exposure.failed')}</Banner>
    <ErrorBanner
      error={src.error}
      what={t('exposure.what')}
      at={src.failedAt}
      retrying={src.refreshing}
      onRetry={src.reload}
    />
  {:else}
    <LoadingSkeleton shape="card" count={2} what={t('exposure.what')} />
  {/if}
{:else if !r.applies}
  <Card>
    <EmptyState
      icon="ap"
      title={t('exposure.na.title')}
      body={t(
        r.mode === 'bridge'
          ? 'exposure.na.bridge'
          : r.mode === 'ap' || r.mode === 'satellite'
            ? 'exposure.na.ap'
            : r.mode === 'switch' // switch mode (#401)
              ? 'exposure.na.switch'
              : 'exposure.na.none',
      )}
    />
  </Card>
{:else}
  <div class="head">
    <span class={['shield', head.tone]}><Icon name="firewall" size={22} /></span>
    <div class="head-text">
      <h2>{head.title}</h2>
      <span class="muted small">{t('exposure.head.text')}</span>
    </div>
  </div>

  {#if src.error}
    <ErrorBanner
      error={src.error}
      what={t('exposure.what')}
      at={src.failedAt}
      retrying={src.refreshing}
      onRetry={src.reload}
    />
  {/if}
  {#if r.firewallOff}<Banner tone="danger">{t('exposure.off.text')}</Banner>{/if}
  {#if apply.state === 'staged'}<Banner>{t('exposure.staged')}</Banner>{/if}
  {#if outside}<Banner tone="warning">{t('exposure.outside')}</Banner>{/if}
  {#if failure}<Banner tone="danger" title={t('firewall.saveFailed')}>{failure}</Banner>{/if}
  {#if r.unknown.length}
    <Banner tone="warning" title={t('exposure.unknown.title')}>
      <ul class="unknown">
        {#each r.unknown as u (u)}
          <li>{t(`exposure.unknown.${u}`, { files: r.files.join(', ') })}</li>
        {/each}
      </ul>
    </Banner>
  {/if}

  {#if r.lines.length}
    <Card title={t('exposure.lines.title')}>
      <ul class="rows">
        {#each r.lines as l (l.id)}
          <li>
            <div class="text">
              <span class="name">
                <strong>{l.name}</strong>
                {#if l.address}<span class="muted num">{l.address}</span>{/if}
              </span>
              <span>{t(`exposure.line.${l.state}.text`)}</span>
              <span class="muted small">{t(l.ipv6 ? 'exposure.line.v6' : 'exposure.line.noV6')}</span>
            </div>
            <Badge tone={LINE[l.state]}>{t(`exposure.line.${l.state}`)}</Badge>
          </li>
        {/each}
      </ul>
    </Card>
  {/if}

  <Card title={t('exposure.list.title')}>
    {#if r.items.length}
      <ul class="rows" aria-label={t('exposure.list.title')}>
        {#each r.items as i (i.kind + i.id)}{@render entry(i)}{/each}
      </ul>
    {:else}
      <p class="muted">{t(r.unknown.length ? 'exposure.list.nonePart' : 'exposure.list.none')}</p>
    {/if}
    {#if r.normal.length}
      <details>
        <summary>{t('exposure.normal.title', { n: r.normal.length })}</summary>
        <ul class="rows">
          {#each r.normal as i (i.id)}{@render entry(i)}{/each}
        </ul>
      </details>
    {/if}
    {#if r.off.length}
      <details>
        <summary>{t('exposure.offList.title', { n: r.off.length })}</summary>
        <p class="muted small">{t('exposure.offList.text')}</p>
        <ul class="unknown">
          {#each r.off as o (o.id)}<li>{o.name}</li>{/each}
        </ul>
      </details>
    {/if}
  </Card>
{/if}

<style>
  .head {
    display: flex;
    align-items: center;
    gap: 16px;
  }
  .shield {
    width: 44px;
    height: 44px;
    border-radius: var(--radius-md);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .shield.success {
    background: var(--success-tint);
    color: var(--success);
  }
  .shield.warning {
    background: var(--warning-tint);
    color: var(--warning);
  }
  .shield.danger {
    background: var(--danger-tint);
    color: var(--danger);
  }
  .head-text,
  .text {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  h2 {
    margin: 0;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .rows,
  .unknown {
    margin: 0;
    padding: 0;
    list-style: none;
  }
  .unknown li {
    overflow-wrap: anywhere;
  }
  .rows li {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px 12px;
    padding: 12px 0;
    border-bottom: 1px solid var(--border);
  }
  .rows li:last-child {
    border-bottom: 0;
  }
  .text {
    flex: 1 1 320px;
    overflow-wrap: anywhere;
  }
  .name {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 4px 8px;
  }
  .acts {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }
  @container page (min-width: 900px) {
    .acts {
      width: 230px;
      justify-content: flex-end;
    }
  }
  summary {
    cursor: pointer;
    font-weight: 600;
    min-height: 24px;
  }
  @media (pointer: coarse) {
    summary {
      min-height: var(--touch-target);
      align-content: center;
    }
  }
</style>
