<!--
  @component
  Captive portal sign-in on the Wi-Fi uplink (#185): let this device through to the sign-in page
  (`portalOpen`), open it, and check again when the user comes back. The direct access ends when the
  network is online (`portalClose`) or after 10 minutes.
  sign-in check (#291): nothing shows while the internet works. Checks run by themselves right after
  joining (here) and when the health checks start failing (the router, `watch`). A sign-in page found
  shows "Open the sign-in page"; failing checks without one show a warning with "Check for a sign-in page".
-->
<script lang="ts">
  import { onDestroy } from 'svelte';
  import { backend, type ApiError, type PortalAccess, type PortalCheck, type PortalWatch } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import { describeError } from '$lib/states/describe';
  import { openedByName, safeUrl, takeJoin } from './portal';

  interface Props {
    ssid: string;
    /** No staged or unconfirmed change: the Wi-Fi uplink shown is the one in use. */
    settled: boolean;
    /** sign-in check (#291): what the router watches (`orbo.wan portalWatch`). */
    watch?: PortalWatch;
  }

  let { ssid, settled, watch }: Props = $props();

  let result = $state.raw<PortalCheck | null>(null);
  let access = $state.raw<PortalAccess | null>(null);
  let busy = $state(false);
  let failure = $state<string | null>(null);
  let expiry: ReturnType<typeof setTimeout> | undefined;

  /** The user pressed a check button: its "online" answer is shown too. */
  let asked = $state(false);
  const mine = $derived(watch?.ssid === ssid ? watch : undefined);
  /** A sign-in page the router found by itself, while the checks fail. */
  const auto = $derived(mine?.failing && mine.check?.state === 'portal' ? (mine.check as PortalCheck) : null);
  const shown = $derived(
    result && (result.state !== 'online' || asked || access) ? result : result ? null : auto,
  );
  const url = $derived(safeUrl(shown?.url));
  const hhmm = (s: number) =>
    new Date(s * 1000).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });

  function failed(error: ApiError) {
    const d = describeError(error);
    failure = error.fields?.client ? t('internet.portal.noClient') : `${d.reason} ${d.fix}`;
  }

  async function check(byHand = false) {
    if (busy) return;
    if (byHand || access) asked = true;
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
  <Button size="sm" onclick={() => check(true)} disabled={busy}>
    {t(busy ? 'internet.portal.checking' : 'internet.portal.recheck')}
  </Button>
{/snippet}

{#if !shown}
  {#if mine?.failing}
    <Banner tone="warning" icon="wifi" title={t('internet.portal.title', { ssid })}>
      {t('internet.portal.lead', { ssid })}
      {#if mine.check && mine.check.state !== 'portal'}
        {t('internet.portal.autoNone', { time: hhmm(mine.check.at) })}
      {/if}
      {#snippet actions()}
        <Button size="sm" variant="primary" onclick={() => check(true)} disabled={busy}>
          {t(busy ? 'internet.portal.checking' : 'internet.portal.check')}
        </Button>
      {/snippet}
    </Banner>
  {/if}
{:else if shown.state === 'portal' && access}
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
{:else if shown.state === 'portal'}
  <Banner tone="warning" icon="wifi" title={t('internet.portal.found', { ssid })}>
    {#if shown === auto && mine?.check}{t('internet.portal.autoFound', { time: hhmm(mine.check.at) })}{/if}
    {t('internet.portal.foundBody', { ssid })}
    {#snippet actions()}
      <Button size="sm" variant="primary" onclick={open} disabled={busy || !url} iconEnd="external">
        {t('internet.portal.open')}
      </Button>
      {@render recheck()}
    {/snippet}
  </Banner>
{:else if shown.state === 'online'}
  <Banner tone="success" title={t('internet.portal.online', { ssid })} actions={recheck}>
    {t('internet.portal.onlineBody')}
  </Banner>
{:else}
  <Banner
    tone="warning"
    title={t(shown.state === 'offline' ? 'internet.portal.offline' : 'internet.portal.notConnected', {
      ssid,
    })}
    actions={recheck}
  >
    {t(
      shown.state === 'offline'
        ? `internet.portal.offline.${shown.reason ?? 'no-answer'}`
        : 'internet.portal.notConnectedBody',
    )}
  </Banner>
{/if}
{#if failure}<Banner tone="danger">{failure}</Banner>{/if}
