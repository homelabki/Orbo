<!--
  @component
  "Add a device to <VPN>": pick a home device (from the DHCP leases) to route through a VPN client,
  with its kill switch on by default.
-->
<script lang="ts">
  import { backend, type VpnClient, type VpnClientDevice } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import type { Written } from './stage';

  interface Props {
    client: VpnClient;
    /** MACs that already use a VPN client (one client per device). */
    taken: string[];
    names: Record<string, string>;
    onsave: (devices: VpnClientDevice[]) => Promise<Written<unknown>>;
    onclose: () => void;
  }

  let { client, taken, names, onsave, onclose }: Props = $props();

  const leases = resource(() => backend.hosts.leases(), { connection: null });
  const choices = $derived(
    (leases.data?.dhcp_leases ?? [])
      .filter((l) => l.macaddr && l.ipaddr && !taken.includes(l.macaddr.toUpperCase()))
      .map((l) => ({
        mac: l.macaddr!.toUpperCase(),
        ip: l.ipaddr!,
        name: names[l.macaddr!.toUpperCase()] ?? l.hostname ?? l.macaddr!.toUpperCase(),
      }))
      .sort((a, b) => a.name.localeCompare(b.name)),
  );

  let selected = $state<string | null>(null);
  let kill = $state(true);
  let busy = $state(false);
  let failure = $state<string | null>(null);
  const uid = $props.id();

  async function save(e: SubmitEvent) {
    e.preventDefault();
    const d = choices.find((c) => c.mac === selected);
    if (!d) {
      failure = t('vpn.pick.none');
      return;
    }
    busy = true;
    failure = null;
    const r = await onsave([...client.devices, { mac: d.mac, ip: d.ip, kill_switch: kill }]);
    busy = false;
    if (r.ok) onclose();
    else failure = r.message;
  }
</script>

<Modal open title={t('vpn.client.add', { name: client.name })} onClose={onclose} {busy} width={520}>
  <form id="vpn-pick-form" class="form" onsubmit={save} novalidate>
    {#if leases.status === 'loading'}
      <LoadingSkeleton shape="list" count={3} what={t('vpn.pick.what')} />
    {:else if !choices.length}
      <p class="muted">{t('vpn.pick.empty')}</p>
    {:else}
      <fieldset class="list">
        <legend class="label">{t('vpn.pick.legend')}</legend>
        {#each choices as c (c.mac)}
          <label class="choice" for="{uid}-{c.mac}">
            <input id="{uid}-{c.mac}" type="radio" name="device" value={c.mac} bind:group={selected} />
            <span class="who">
              <strong>{c.name}</strong>
              <span class="mono muted">{c.ip} · {c.mac}</span>
            </span>
          </label>
        {/each}
      </fieldset>
    {/if}
    <Toggle
      label={t('vpn.kill.label')}
      description={t('vpn.kill.text', { vpn: client.name })}
      bind:checked={kill}
    />
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </form>
  {#snippet footer()}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant="primary" type="submit" form="vpn-pick-form" disabled={busy || !choices.length}>
      {t('vpn.pick.submit')}
    </Button>
  {/snippet}
</Modal>

<style>
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .list {
    margin: 0;
    padding: 0;
    border: 0;
    display: flex;
    flex-direction: column;
    max-height: 320px;
    overflow-y: auto;
  }
  .label {
    font-size: 13px;
    font-weight: 600;
    margin-bottom: 6px;
  }
  .choice {
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: 44px;
    padding: 6px 10px;
    border-radius: var(--radius-md);
    cursor: pointer;
  }
  .choice:hover,
  .choice:has(input:checked) {
    background: var(--surface-sunken);
  }
  .choice input {
    width: 18px;
    height: 18px;
    accent-color: var(--accent);
    flex-shrink: 0;
  }
  .who {
    display: flex;
    flex-direction: column;
    min-width: 0;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .mono {
    font-family: var(--font-mono);
    font-size: 12px;
    overflow-wrap: anywhere;
  }
</style>
