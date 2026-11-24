<!--
  @component
  Dynamic DNS (ddns-scripts, optional): the address, provider and token of the service Orbo manages, and a
  dialog to set it up or change it. Rendered inside <FeatureGate feature="ddns">.
-->
<script lang="ts">
  import { backend, type WanOverview } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import DdnsModal from './DdnsModal.svelte';
  import { uplinkName } from './format';
  import { readDdns, type Configs } from './ops';

  interface Props {
    cfg: Configs;
    overview: WanOverview;
    /** Bumped by the page after each safe-apply step, to read the config again. */
    version: number;
  }

  let { cfg, overview, version }: Props = $props();

  const ddns = resource(() => backend.uci.get('ddns'));
  $effect(() => {
    if (version) void ddns.reload();
  });

  const service = $derived(ddns.data ? readDdns(ddns.data) : null);
  let open = $state(false);
  let reveal = $state(false);
  const masked = (s: string) => (s.length > 4 ? `••••••••${s.slice(-4)}` : '••••••••');
  const provider = (p: string) => {
    const k = `internet.ddns.provider.${p}`;
    return t(k) === k ? p : t(k);
  };
</script>

<Card title={t('internet.ddns.title')} class="ddns">
  {#snippet action()}
    {#if service}
      <Button
        size="sm"
        variant="ghost"
        icon="settings"
        onclick={() => (open = true)}
        aria-label={t('internet.ddns.edit')}
      >
        {t('internet.edit')}
      </Button>
    {/if}
  {/snippet}
  {#if ddns.status === 'loading'}
    <LoadingSkeleton shape="list" count={3} what={t('internet.ddns.title')} />
  {:else if ddns.status === 'error' && ddns.error}
    {#if ddns.error.kind === 'not-found'}
      <Banner tone="info" flat>{t('internet.ddns.missing')}</Banner>
    {:else}
      <ErrorBanner error={ddns.error} what={t('internet.ddns.what')} onRetry={ddns.reload} />
    {/if}
  {:else if !service}
    <p class="muted">{t('internet.ddns.empty')}</p>
    <div>
      <Button variant="primary" icon="plus" onclick={() => (open = true)}>{t('internet.ddns.setup')}</Button>
    </div>
  {:else}
    <div class="set first">
      <div class="set-text">
        <strong>{t('internet.ddns.address')}</strong>
        <span class="desc">{t('internet.ddns.addressText')}</span>
      </div>
      <strong class="mono">{service.hostname}</strong>
      <Badge tone={service.enabled ? 'success' : 'neutral'}>
        {t(service.enabled ? 'internet.ddns.on' : 'internet.ddns.off')}
      </Badge>
    </div>
    <div class="set">
      <div class="set-text">
        <strong>{t('internet.ddns.provider')}</strong>
        <span class="desc">
          {t('internet.ddns.follows', { name: uplinkName(service.interface, cfg, overview) })}
        </span>
      </div>
      <strong>{provider(service.provider)}</strong>
    </div>
    <div class="set last">
      <div class="set-text">
        <strong>{t('internet.ddns.token')}</strong>
        <span class="desc">{t('internet.ddns.tokenText')}</span>
      </div>
      <span class="mono secret">{reveal ? service.password : masked(service.password)}</span>
      <Button size="sm" variant="ghost" aria-pressed={reveal} onclick={() => (reveal = !reveal)}>
        {t(reveal ? 'internet.hideShort' : 'internet.showShort')}
      </Button>
    </div>
  {/if}
</Card>

{#if open && ddns.data}
  <DdnsModal ddns={ddns.data} {cfg} {overview} onclose={() => (open = false)} />
{/if}

<style>
  .muted {
    margin: 0;
    color: var(--ink-muted);
  }
  .set {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px 24px;
    padding: 14px 0;
    border-top: 1px solid var(--border);
  }
  .set.first {
    border-top: 0;
    padding-top: 0;
  }
  .set.last {
    padding-bottom: 0;
  }
  .set-text {
    flex: 1 1 200px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .desc {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
  .mono {
    font-family: var(--font-mono);
    font-size: 13px;
    overflow-wrap: anywhere;
  }
  .secret {
    letter-spacing: 0.04em;
  }
</style>
