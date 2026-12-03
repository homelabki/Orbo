<!--
  @component
  bridge mode (#232): the reconnect guide once bridge mode is turned on or off. The computer keeps its old
  address until it asks again, so: 1. unplug and plug back its cable (or turn its Wi-Fi off and on),
  2. open Orbo at its new address (on: its address from the box, found in the box's device list under the
  router's name, or the fallback address with a fixed address on the computer), 3. press Keep changes before
  the timer ends. The link carries the session (`api/handoff.ts`) so Keep works at the new address.
-->
<script lang="ts">
  import { backend } from '$api';
  import { handoffUrl } from '$api/handoff';
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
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

  let copied = $state(false);
  const href = $derived(handoffUrl(target.url, backend.session.handoff(), to));
  const fallbackHref = $derived(
    target.fallback ? handoffUrl(target.fallback, backend.session.handoff(), to) : null,
  );

  async function copy() {
    try {
      await navigator.clipboard.writeText(target.url);
      copied = true;
      setTimeout(() => (copied = false), 2000);
    } catch {
      copied = false;
    }
  }
</script>

<Card title={t(target.on ? 'bridge.reconnect.titleOn' : 'bridge.reconnect.titleOff')} class="reconnect">
  <ol class="steps">
    <li>
      <span class="num" aria-hidden="true">1</span>
      <span class="body">
        <strong>{t('bridge.reconnect.renew')}</strong>
        <span class="muted">{t(target.on ? 'bridge.reconnect.renewOn' : 'bridge.reconnect.renewOff')}</span>
      </span>
    </li>
    <li>
      <span class="num" aria-hidden="true">2</span>
      <span class="body">
        <strong>{t('bridge.reconnect.open')}</strong>
        <span class="addr">
          <a class="url mono" {href}>{target.url}</a>
          <Button size="sm" onclick={() => void copy()}>
            {t(copied ? 'setup.review.reconnect.copied' : 'setup.review.reconnect.copy')}
          </Button>
        </span>
        {#if target.on}
          <span class="muted">{t('bridge.reconnect.find', { hostname: target.hostname })}</span>
          {#if target.fallback && target.fallback === target.url}
            <span class="muted">
              {t('bridge.reconnect.fallbackOnly', { fixed: fixedFor(target.fallback) })}
            </span>
          {:else if target.fallback && fallbackHref}
            <span class="muted">
              {t('bridge.reconnect.fallback', { fixed: fixedFor(target.fallback) })}
              <a class="mono" href={fallbackHref}>{target.fallback}</a>
            </span>
          {/if}
        {/if}
      </span>
    </li>
    {#if confirming}
      <li>
        <span class="num" aria-hidden="true">3</span>
        <span class="body">
          <strong>{t('setup.review.reconnect.keep')}</strong>
          <span class="muted">{t('bridge.reconnect.keepText')}</span>
        </span>
      </li>
    {/if}
  </ol>
</Card>

<style>
  .steps {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .steps li {
    display: flex;
    gap: 12px;
    align-items: flex-start;
  }
  .num {
    width: 24px;
    height: 24px;
    flex-shrink: 0;
    border-radius: 50%;
    background: var(--accent-tint);
    color: var(--accent-ink);
    display: inline-flex;
    align-items: center;
    justify-content: center;
    font-size: 13px;
    font-weight: 600;
  }
  .body {
    display: flex;
    flex-direction: column;
    gap: 4px;
    min-width: 0;
    overflow-wrap: anywhere;
  }
  .addr {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px;
  }
  .url {
    font-weight: 600;
    color: var(--accent);
  }
  .mono {
    font-family: var(--font-mono);
  }
  .muted {
    color: var(--ink-muted);
    font-size: 13px;
  }
</style>
