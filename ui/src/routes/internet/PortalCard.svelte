<!--
  @component
  Captive portal sign-in on the Wi-Fi uplink (#185): check for a sign-in page (by itself only right after
  joining the network), let this device through to it (`portalOpen`), open it, and check again when the
  user comes back. The direct access ends when the network is online (`portalClose`) or after 10 minutes.
-->
<script lang="ts">
  import { onDestroy } from 'svelte';
  import { backend, type ApiError, type PortalAccess, type PortalCheck } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import { describeError } from '$lib/states/describe';
  import { openedByName, safeUrl, takeJoin } from './portal';

  interface Props {
    ssid: string;
    /** No staged or unconfirmed change: the Wi-Fi uplink shown is the one in use. */
    settled: boolean;
  }

  let { ssid, settled }: Props = $props();

  let result = $state.raw<PortalCheck | null>(null);
  let access = $state.raw<PortalAccess | null>(null);
  let busy = $state(false);
  let failure = $state<string | null>(null);
  let expiry: ReturnType<typeof setTimeout> | undefined;

  const url = $derived(safeUrl(result?.url));

  function failed(error: ApiError) {
    const d = describeError(error);
    failure = error.fields?.client ? t('internet.portal.noClient') : `${d.reason} ${d.fix}`;
  }

  async function check() {
    if (busy) return;
    busy = true;
    failure = null;
    const r = await backend.wan.portalCheck();
    if (r.ok) result = r.data;
    else failed(r.error);
    if (r.ok && r.data.state === 'online' && access) await close();
    busy = false;
  }

  async function open() {
    if (busy || !url) return;
    busy = true;
    failure = null;
    const r = await backend.wan.portalOpen();
    busy = false;
    if (!r.ok) return failed(r.error);
    access = r.data;
    clearTimeout(expiry);
    expiry = setTimeout(() => (access = null), r.data.seconds * 1000);
    // A browser that blocks this still has the link in the card.
    window.open(url, '_blank', 'noopener,noreferrer');
  }

  async function close() {
    const r = await backend.wan.portalClose();
    if (!r.ok) return failed(r.error);
    clearTimeout(expiry);
    access = null;
  }

  async function cancel() {
    busy = true;
    failure = null;
    await close();
    busy = false;
  }

  $effect(() => {
    if (settled && takeJoin(ssid)) void check();
  });

  function back() {
    if (access && document.visibilityState === 'visible') void check();
  }

  onDestroy(() => clearTimeout(expiry));
</script>

<svelte:document onvisibilitychange={back} />

{#snippet recheck()}
  <Button size="sm" onclick={check} disabled={busy}>
    {t(busy ? 'internet.portal.checking' : 'internet.portal.recheck')}
  </Button>
{/snippet}

{#if !result}
  <Banner tone="info" icon="wifi" title={t('internet.portal.title', { ssid })}>
    {t('internet.portal.lead')}
    {#snippet actions()}
      <Button size="sm" onclick={check} disabled={busy}>
        {t(busy ? 'internet.portal.checking' : 'internet.portal.check')}
      </Button>
    {/snippet}
  </Banner>
{:else if result.state === 'portal' && access}
  <Banner tone="warning" icon="wifi" title={t('internet.portal.opened')}>
    {t('internet.portal.openedBody', { client: access.client, ssid })}
    {#if access.router && openedByName(location.hostname)}
      {t('internet.portal.address', {
        address: `${location.protocol}//${access.router}${location.port ? `:${location.port}` : ''}`,
      })}
    {/if}
    {#snippet actions()}
      {#if url}
        <Button size="sm" href={url} target="_blank" rel="noopener noreferrer" iconEnd="external">
          {t('internet.portal.link')}
        </Button>
      {/if}
      {@render recheck()}
      <Button size="sm" variant="ghost" onclick={cancel} disabled={busy}>{t('internet.portal.stop')}</Button>
    {/snippet}
  </Banner>
{:else if result.state === 'portal'}
  <Banner tone="warning" icon="wifi" title={t('internet.portal.found', { ssid })}>
    {t('internet.portal.foundBody', { ssid })}
    {#snippet actions()}
      <Button size="sm" variant="primary" onclick={open} disabled={busy || !url} iconEnd="external">
        {t('internet.portal.open')}
      </Button>
      {@render recheck()}
    {/snippet}
  </Banner>
{:else if result.state === 'online'}
  <Banner tone="success" title={t('internet.portal.online', { ssid })} actions={recheck}>
    {t('internet.portal.onlineBody')}
  </Banner>
{:else}
  <Banner
    tone="warning"
    title={t(result.state === 'offline' ? 'internet.portal.offline' : 'internet.portal.notConnected', {
      ssid,
    })}
    actions={recheck}
  >
    {t(
      result.state === 'offline'
        ? `internet.portal.offline.${result.reason ?? 'no-answer'}`
        : 'internet.portal.notConnectedBody',
    )}
  </Banner>
{/if}
{#if failure}<Banner tone="danger">{failure}</Banner>{/if}
