<!--
  @component
  Confirmations for a device of the server or a VPN client (#53): rename, remove, or make a new QR
  code (a new key pair: Orbo never keeps a device's private key, so the old code cannot be shown again).
-->
<script lang="ts">
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import type { Written } from './stage';

  interface Props {
    kind: 'rename' | 'remove' | 'renew';
    /** The device's or the VPN client's name. */
    peer: { name: string };
    /** A VPN client rather than a server device (#53). */
    client?: boolean;
    /** Runs the change; the dialog closes when it is staged. */
    onconfirm: (name?: string) => Promise<Written<unknown>>;
    onclose: () => void;
  }

  let { kind, peer, client = false, onconfirm, onclose }: Props = $props();

  let name = $state((() => peer.name)());
  let error = $state<string | undefined>();
  let failure = $state<string | null>(null);
  let busy = $state(false);

  const text = $derived(
    kind === 'rename'
      ? { title: t('vpn.rename.title', { name: peer.name }), confirm: t('vpn.save') }
      : kind === 'remove'
        ? {
            title: t('vpn.remove.title', { name: peer.name }),
            body: t(client ? 'vpn.removeClient.text' : 'vpn.remove.text', { name: peer.name }),
            confirm: t('vpn.remove.confirm'),
          }
        : {
            title: t('vpn.renew.title', { name: peer.name }),
            body: t('vpn.renew.text', { name: peer.name }),
            confirm: t('vpn.renew.confirm'),
          },
  );

  async function submit(e: SubmitEvent) {
    e.preventDefault();
    error = undefined;
    failure = null;
    if (kind === 'rename' && !name.trim()) {
      error = t('vpn.error.required');
      return;
    }
    busy = true;
    const r = await onconfirm(kind === 'rename' ? name.trim() : undefined);
    busy = false;
    if (r.ok) return onclose();
    if (r.fields.name) error = r.fields.name;
    else failure = r.message;
  }
</script>

<Modal
  open
  title={text.title}
  description={text.body}
  tone={kind === 'remove' ? 'danger' : undefined}
  onClose={onclose}
  {busy}
  width={480}
>
  <form id="vpn-peer-form" class="form" onsubmit={submit} novalidate>
    {#if kind === 'rename'}
      <TextField label={t('vpn.rename.label')} bind:value={name} {error} maxlength={64} autocomplete="off" />
    {/if}
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </form>
  {#snippet footer()}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button
      variant={kind === 'remove' ? 'danger' : 'primary'}
      type="submit"
      form="vpn-peer-form"
      disabled={busy}
    >
      {text.confirm}
    </Button>
  {/snippet}
</Modal>

<style>
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
</style>
