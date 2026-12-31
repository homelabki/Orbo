<!--
  @component
  bridge mode (#232): the reconnect guide after bridge mode is turned on or off. 1. get a new address
  (re-plug the cable), 2. open Orbo at its new address (on: from the box's device list by the router's
  name, or the fallback address with a fixed address on the computer), 3. press Keep changes. While the
  change waits, the links carry a one-time reconnect token (#237, `api/handoff.ts`) so Keep works there.
-->
<script lang="ts">
  import { backend } from '$api';
  import { reconnectUrl } from '$api/handoff';
  import { t } from '$i18n';
  import Card from '$lib/components/Card.svelte';
  import { fixedFor, type BridgeTarget } from './bridge';

  interface Props {
    target: BridgeTarget;
    /** The change waits for Keep: show step 3. */
    confirming: boolean;
    /** The screen to open at the new address. */
    to?: string;
  }

  let { target, confirming, to = '/' }: Props = $props();

  let token: string | null = $state(null);
  $effect(() => {
    if (confirming) void backend.apply.reconnectToken().then((r) => (token = r.ok ? r.data.token : null));
  });
  const link = (url: string) => reconnectUrl(url, token, to);
  const fb = $derived(target.fallback);
  // mesh (#250): the satellite guide speaks of the main router instead of the box.
  const k = (key: string) =>
    target.satellite && target.on ? key.replace('bridge.reconnect.', 'mesh.reconnect.') : key;
  const main = $derived(target.main ?? t(target.ap ? 'ap.yourRouter' : 'mesh.theMain'));
  // access point mode (#345): its own title, the satellite steps with "your router".
  const title = $derived(
    target.ap && target.on
      ? t(target.switch ? 'switch.reconnect.titleOn' : 'ap.reconnect.titleOn')
      : t(k(target.on ? 'bridge.reconnect.titleOn' : 'bridge.reconnect.titleOff')),
  );
</script>

<Card {title}>
  <ol>
    <li>{t(k(target.on ? 'bridge.reconnect.renewOn' : 'bridge.reconnect.renewOff'), { main })}</li>
    <li>
      {t('bridge.reconnect.open')} <a href={link(target.url)}>{target.url}</a>
      {#if target.on}
        <br />{t(k('bridge.reconnect.find'), { hostname: target.hostname, main })}
        {#if fb}
          <br />{t('bridge.reconnect.fallback', { fixed: fixedFor(fb) })}
          {#if fb !== target.url}<a href={link(fb)}>{fb}</a>{/if}
        {/if}
      {/if}
    </li>
    {#if confirming}<li>{t('bridge.reconnect.keep')}</li>{/if}
  </ol>
</Card>

<style>
  ol {
    margin: 0;
    padding-left: 20px;
    display: flex;
    flex-direction: column;
    gap: 10px;
    overflow-wrap: anywhere;
  }
  a {
    font-family: var(--font-mono);
    font-weight: 600;
    color: var(--accent);
  }
</style>
