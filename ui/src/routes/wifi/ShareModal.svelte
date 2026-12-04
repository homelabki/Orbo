<!--
  @component
  Share a Wi-Fi network: a big QR code to scan (made on this device), the name and the password.
-->
<script lang="ts">
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import { securityLabel } from './format';
  import type { WifiNet } from './model';
  import Qr from './Qr.svelte';

  let { net: n, onclose }: { net: WifiNet; onclose: () => void } = $props();
  let show = $state(false);
</script>

<Modal
  open
  icon="qr"
  title={t('wifi.shareTitle', { ssid: n.ssid })}
  description={t('wifi.shareLead')}
  onClose={onclose}
  width={420}
>
  <div class="body">
    <Qr
      ssid={n.ssid}
      encryption={n.encryption}
      password={n.key_}
      hidden={n.hidden}
      label={t('wifi.net.qr', { ssid: n.ssid })}
      size={240}
    />
    <dl>
      <div>
        <dt>{t('wifi.form.ssid')}</dt>
        <dd>{n.ssid}</dd>
      </div>
      <div>
        <dt>{t('wifi.net.security')}</dt>
        <dd>{securityLabel(n.encryption)}</dd>
      </div>
      {#if n.encryption !== 'none'}
        <div>
          <dt>{t('wifi.net.password')}</dt>
          <dd class="pw">
            <code>{show ? n.key_ : '••••••••••••'}</code>
            <Button size="sm" variant="ghost" onclick={() => (show = !show)} aria-pressed={show}>
              {t(show ? 'wifi.hide' : 'wifi.show')}
            </Button>
          </dd>
        </div>
      {/if}
    </dl>
  </div>
  {#snippet footer()}
    <Button variant="primary" readonlyOk onclick={onclose}>{t('common.done')}</Button>
  {/snippet}
</Modal>

<style>
  .body {
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 16px;
  }
  dl {
    margin: 0;
    width: 100%;
    display: flex;
    flex-direction: column;
    gap: 8px;
    font-size: 14px;
  }
  dl div {
    display: flex;
    justify-content: space-between;
    align-items: center;
    gap: 8px;
  }
  dt {
    color: var(--ink-muted);
  }
  dd {
    margin: 0;
    font-weight: 600;
    text-align: right;
    min-width: 0;
    overflow-wrap: anywhere;
  }
  .pw {
    display: flex;
    align-items: center;
    gap: 6px;
  }
  code {
    font-family: var(--font-mono);
  }
</style>
