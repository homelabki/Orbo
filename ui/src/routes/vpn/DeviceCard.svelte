<!--
  @component
  "Add a device" (name and allowed access → `orbo.vpn addPeer`) and, once the router made the keys,
  the device's config: QR code, download, preview with the private key hidden. The config lives only
  in this page's memory: "Done", leaving the screen or a reload drops it (never stored in the browser).
-->
<script lang="ts">
  import type { VpnAccess, VpnServer } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import QrCode from '$lib/components/QrCode.svelte';
  import Segmented from '$lib/components/Segmented.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { encodeQr } from '$lib/qr';
  import { confName, maskKey } from './format';
  import type { Issued, Written } from './stage';

  interface Props {
    server: VpnServer | null;
    issued: Issued | null;
    onadd: (name: string, access: VpnAccess) => Promise<Written<unknown>>;
    ondone: () => void;
  }

  let { server, issued, onadd, ondone }: Props = $props();

  let name = $state('');
  let access = $state<VpnAccess>('full');
  let busy = $state(false);
  let nameError = $state<string | undefined>();
  let failure = $state<string | null>(null);

  const usable = $derived(!!server?.enabled);
  const fits = $derived(issued ? !!encodeQr(issued.config) : true);

  async function submit(e: SubmitEvent) {
    e.preventDefault();
    nameError = undefined;
    failure = null;
    if (!name.trim()) {
      nameError = t('vpn.error.required');
      return;
    }
    busy = true;
    const r = await onadd(name.trim(), access);
    busy = false;
    if (r.ok) {
      name = '';
      access = 'full';
    } else if (r.fields.name) nameError = r.fields.name;
    else failure = r.message;
  }

  function download() {
    if (!issued) return;
    const url = URL.createObjectURL(new Blob([issued.config], { type: 'text/plain' }));
    const a = document.createElement('a');
    a.href = url;
    a.download = confName(issued.peer.name);
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  }
</script>

{#if issued}
  {const p = $derived(issued.peer)}
  <Card
    title={t(issued.renewed ? 'vpn.new.renewTitle' : 'vpn.new.title', { name: p.name })}
    meta={t('vpn.new.meta')}
    class="device"
  >
    <div class="scan">
      {#if fits}
        <QrCode text={issued.config} label={t('vpn.new.qr', { name: p.name })} />
      {/if}
      <div class="how">
        <strong>{t('vpn.new.scan')}</strong>
        <span class="muted">{fits ? t('vpn.new.scanText') : t('vpn.new.tooLong')}</span>
        <span class="muted">{t('vpn.new.address')} <span class="mono ink">{p.address}</span></span>
      </div>
    </div>
    <div class="row">
      <Button icon="arrow-down" onclick={download}>{t('vpn.new.download')}</Button>
      <Button variant="ghost" onclick={ondone}>{t('common.done')}</Button>
    </div>
    <!-- A scrolling region must be reachable by keyboard. -->
    <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
    <pre role="region" tabindex="0" aria-label={t('vpn.new.preview')}>{maskKey(issued.config).trimEnd()}</pre>
    <span class="note muted">{t('vpn.new.once')}</span>
    {#if apply.status?.state === 'staged'}
      <span class="note muted">{t(issued.renewed ? 'vpn.new.pendingRenew' : 'vpn.new.pending')}</span>
    {/if}
  </Card>
{:else}
  <Card title={t('vpn.add.title')} class="device">
    <p class="muted text">{t('vpn.add.text')}</p>
    {#if !usable}
      <p class="muted text">{t('vpn.add.needServer')}</p>
    {/if}
    <form class="form" onsubmit={submit} novalidate>
      <TextField
        id="vpn-add-name"
        label={t('vpn.add.name')}
        placeholder={t('vpn.add.namePh')}
        bind:value={name}
        error={nameError}
        maxlength={64}
        autocomplete="off"
        disabled={!usable || busy}
      />
      <div class="field">
        <span class="label" aria-hidden="true">{t('vpn.peer.access')}</span>
        <Segmented
          size="sm"
          label={t('vpn.add.access')}
          bind:value={access}
          disabled={!usable || busy}
          options={[
            { value: 'full', label: t('vpn.access.full') },
            { value: 'lan', label: t('vpn.access.lan') },
          ]}
        />
      </div>
      {#if failure}
        <Banner tone="danger" title={failure} />
      {/if}
      <div class="row">
        <Button type="submit" variant="primary" icon="qr" disabled={!usable || busy}>
          {t('vpn.add.submit')}
        </Button>
      </div>
    </form>
  </Card>
{/if}

<style>
  .scan {
    display: flex;
    flex-wrap: wrap;
    gap: 14px;
    align-items: center;
  }
  .how {
    flex: 1 1 140px;
    display: flex;
    flex-direction: column;
    gap: 6px;
    font-size: 13px;
    line-height: 18px;
  }
  .muted {
    color: var(--ink-muted);
  }
  .ink {
    color: var(--ink);
  }
  .mono {
    font-family: var(--font-mono);
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
  }
  pre {
    margin: 0;
    padding: 12px 14px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-family: var(--font-mono);
    font-size: 12px;
    line-height: 18px;
    white-space: pre;
    overflow-x: auto;
    color: var(--ink);
  }
  .note {
    font-size: 12px;
    line-height: 17px;
  }
  .text {
    margin: 0;
    font-size: 13px;
    line-height: 18px;
  }
  .form {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  .field {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .label {
    font-size: 13px;
    font-weight: 600;
  }
</style>
