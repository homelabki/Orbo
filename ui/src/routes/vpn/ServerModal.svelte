<!--
  @component
  Home VPN server settings (`orbo.vpn setServer`): the endpoint peers dial (a DDNS name), the UDP
  port and the VPN network. Staged into safe apply; devices made before keep their config.
-->
<script lang="ts">
  import { backend, type VpnServer } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { write } from './stage';

  interface Props {
    server: VpnServer;
    /** Peers exist: the VPN network can no longer change. */
    locked: boolean;
    onclose: () => void;
  }

  let { server, locked, onclose }: Props = $props();

  // A snapshot of the server when the dialog opens.
  const initial = (() => ({
    endpoint: server.endpoint ?? '',
    port: String(server.port),
    subnet: `${server.address}/${server.subnet.split('/')[1] ?? '24'}`,
  }))();
  let endpoint = $state(initial.endpoint);
  let port = $state(initial.port);
  let subnet = $state(initial.subnet);
  let errors = $state<Record<string, string>>({});
  let failure = $state<string | null>(null);
  let busy = $state(false);

  async function save(e: SubmitEvent) {
    e.preventDefault();
    errors = {};
    failure = null;
    const n = Number(port);
    if (!/^\d+$/.test(port.trim()) || n < 1 || n > 65535) {
      errors = { port: t('vpn.error.port') };
      return;
    }
    busy = true;
    const r = await write(() =>
      backend.vpn.setServer({
        enabled: server.enabled,
        endpoint: endpoint.trim(),
        port: n,
        ...(subnet.trim() !== initial.subnet ? { subnet: subnet.trim() } : {}),
      }),
    );
    busy = false;
    if (r.ok) return onclose();
    errors = r.fields;
    if (!Object.keys(r.fields).some((k) => ['endpoint', 'port', 'subnet'].includes(k))) failure = r.message;
  }
</script>

<Modal open title={t('vpn.settings.title')} onClose={onclose} {busy} width={520}>
  <form id="vpn-server-form" class="form" onsubmit={save} novalidate>
    <TextField
      label={t('vpn.settings.endpoint')}
      bind:value={endpoint}
      hint={server.wan_address
        ? t('vpn.settings.endpointHint', { ip: server.wan_address })
        : t('vpn.settings.endpointHintNone')}
      error={errors.endpoint}
      placeholder="orbo-home.duckdns.org"
      autocomplete="off"
      spellcheck="false"
      mono
    />
    <TextField
      label={t('vpn.settings.port')}
      bind:value={port}
      hint={t('vpn.settings.portHint')}
      error={errors.port}
      inputmode="numeric"
      autocomplete="off"
      mono
    />
    <TextField
      label={t('vpn.settings.subnet')}
      bind:value={subnet}
      hint={t(locked ? 'vpn.settings.subnetLocked' : 'vpn.settings.subnetHint')}
      error={errors.subnet}
      readonly={locked}
      autocomplete="off"
      spellcheck="false"
      mono
    />
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </form>
  {#snippet footer()}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant="primary" type="submit" form="vpn-server-form" disabled={busy}>{t('vpn.save')}</Button>
  {/snippet}
</Modal>

<style>
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
</style>
