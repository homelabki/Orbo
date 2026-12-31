<!--
  The reconnect guide (#34, board W8b): shown when this page will be lost after apply, because the router's
  address or the home Wi-Fi changed (`WizardValidation.reconnect`). 1. Join the new Wi-Fi (QR code and
  password), 2. open the new address, 3. press Keep changes before the timer runs out (only while confirming).
-->
<script lang="ts">
  import { backend, type WizardValidation } from '$api';
  import { reconnectUrl } from '$api/handoff';
  import BridgeReconnect from '$lib/bridge/BridgeReconnect.svelte'; // bridge mode (#232)
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { encodeQr, qrPath } from '$lib/qr';

  interface Props {
    reconnect: NonNullable<WizardValidation['reconnect']>;
    /** Password of the Wi-Fi to join, shown on request. */
    password?: string;
    /** The change set waits for Keep: show step 3. */
    confirming: boolean;
  }

  let { reconnect, password, confirming }: Props = $props();

  let show = $state(false);
  let copied = $state(false);

  const qr = $derived.by(() => {
    if (!reconnect.qr) return null;
    const code = encodeQr(reconnect.qr);
    return code && { size: code.size + 8, path: qrPath(code) };
  });
  const title = $derived(
    reconnect.ssid
      ? t(confirming ? 'setup.review.reconnect.titleWifi' : 'setup.review.reconnect.doneWifi')
      : t(confirming ? 'setup.review.reconnect.titleAddress' : 'setup.review.reconnect.doneAddress'),
  );

  // While the change set waits, the link carries a one-time reconnect token (#237, `api/handoff.ts`): Keep
  // then works at the new address. The bridge guide fetches its own.
  let token: string | null = $state(null);
  $effect(() => {
    if (confirming && !reconnect.bridge)
      void backend.apply.reconnectToken().then((r) => (token = r.ok ? r.data.token : null));
  });
  const href = $derived(reconnectUrl(reconnect.url, token, '/setup'));

  async function copy() {
    try {
      await navigator.clipboard.writeText(reconnect.url);
      copied = true;
      setTimeout(() => (copied = false), 2000);
    } catch {
      copied = false;
    }
  }
</script>

{#if reconnect.bridge}
  <BridgeReconnect
    target={{
      on: reconnect.bridge === 'on',
      url: reconnect.url,
      hostname: reconnect.hostname ?? 'OpenWrt',
      ...(reconnect.fallback ? { fallback: reconnect.fallback } : {}),
      ...(reconnect.satellite ? { satellite: true } : {}),
      ...(reconnect.main ? { main: reconnect.main } : {}),
      ...(reconnect.ap ? { ap: true } : {}),
      ...(reconnect.switch ? { switch: true } : {}),
    }}
    {confirming}
    to="/setup"
  />
{:else}
  <Card {title} class="reconnect">
    <ol class="steps">
      {#if reconnect.ssid}
        <li>
          <span class="num" aria-hidden="true">1</span>
          <div class="body">
            <span>
              <strong>{t('setup.review.reconnect.join', { ssid: reconnect.ssid })}</strong><br />
              <span class="muted">{t('setup.review.reconnect.joinText')}</span>
            </span>
            <div class="join">
              {#if qr}
                <svg
                  class="qr"
                  viewBox="0 0 {qr.size} {qr.size}"
                  role="img"
                  aria-label={t('setup.review.reconnect.qr', { ssid: reconnect.ssid })}
                  shape-rendering="crispEdges"
                >
                  <rect width={qr.size} height={qr.size} fill="#fff" />
                  <path d={qr.path} fill="#000" />
                </svg>
              {/if}
              {#if password}
                <div class="pw">
                  <TextField
                    label={t('setup.review.reconnect.password')}
                    type={show ? 'text' : 'password'}
                    value={password}
                    readonly
                    mono
                    class="grow"
                  />
                  <Button
                    aria-pressed={show}
                    aria-label={t(show ? 'setup.review.reconnect.hide' : 'setup.review.reconnect.show')}
                    onclick={() => (show = !show)}
                  >
                    {t(show ? 'setup.review.reconnect.hideShort' : 'setup.review.reconnect.showShort')}
                  </Button>
                </div>
              {/if}
            </div>
          </div>
        </li>
      {/if}
      <li>
        <span class="num" aria-hidden="true">{reconnect.ssid ? 2 : 1}</span>
        <div class="body">
          <span>
            <strong>{t('setup.review.reconnect.back')}</strong><br />
            <span class="muted">{t('setup.review.reconnect.backText')}</span>
          </span>
          <div class="addr">
            <a class="url mono" {href}>{reconnect.url}</a>
            <Button onclick={() => void copy()}>
              {t(copied ? 'setup.review.reconnect.copied' : 'setup.review.reconnect.copy')}
            </Button>
          </div>
        </div>
      </li>
      {#if confirming}
        <li>
          <span class="num" aria-hidden="true">{reconnect.ssid ? 3 : 2}</span>
          <span class="body">
            <span>
              <strong>{t('setup.review.reconnect.keep')}</strong><br />
              <span class="muted">{t('setup.review.reconnect.keepText')}</span>
            </span>
          </span>
        </li>
      {/if}
    </ol>
  </Card>
{/if}

<style>
  .steps {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  li {
    display: flex;
    gap: 16px;
    padding: 16px 0;
    border-bottom: 1px solid var(--border);
  }
  li:first-child {
    padding-top: 4px;
  }
  li:last-child {
    border-bottom: 0;
    padding-bottom: 0;
  }
  .num {
    width: 28px;
    height: 28px;
    border-radius: 99px;
    background: var(--accent);
    color: var(--on-accent);
    font-size: 13px;
    font-weight: 700;
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .body {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 10px;
    font-size: 14px;
    line-height: 20px;
  }
  .muted {
    color: var(--ink-muted);
    font-size: 13px;
  }
  .join {
    display: flex;
    gap: 16px;
    align-items: flex-end;
    flex-wrap: wrap;
  }
  .qr {
    width: 112px;
    height: 112px;
    flex-shrink: 0;
    border-radius: var(--radius-md);
    border: 1px solid var(--border-strong);
  }
  .pw {
    flex: 1;
    min-width: 200px;
    max-width: 380px;
    display: flex;
    align-items: flex-end;
    gap: 8px;
  }
  .pw :global(.grow) {
    flex: 1;
    min-width: 0;
  }
  .addr {
    display: flex;
    align-items: center;
    gap: 8px;
    max-width: 476px;
    flex-wrap: wrap;
  }
  .url {
    flex: 1;
    min-width: 0;
    min-height: 40px;
    box-sizing: border-box;
    display: flex;
    align-items: center;
    padding: 0 12px;
    font-size: 14px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    color: var(--ink);
    overflow-wrap: anywhere;
  }
  .mono {
    font-family: var(--font-mono);
  }
  @media (max-width: 639.98px) {
    .body :global(.btn),
    .url {
      min-height: 44px;
    }
  }
</style>
