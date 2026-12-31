<!--
  @component
  VPN clients (#53): provider connections imported from a WireGuard file, each with its on/off switch,
  and the home devices that use it, with a kill switch per device. The page stages every change.
-->
<script lang="ts">
  import type { VpnClient, VpnClientDevice } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Switch from '$lib/components/Switch.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { clientState } from './format';
  import MoreMenu from './MoreMenu.svelte';

  interface Props {
    clients: VpnClient[];
    /** MAC (upper case) → display name. */
    names: Record<string, string>;
    busy: boolean;
    /** Bumped after every write: switches show the router's value again. */
    revision: number;
    onimport: () => void;
    ontoggle: (c: VpnClient, on: boolean) => void;
    ondevices: (c: VpnClient, devices: VpnClientDevice[]) => void;
    onadd: (c: VpnClient) => void;
    onclient: (c: VpnClient, action: 'rename' | 'remove') => void;
  }

  let { clients, names, busy, revision, onimport, ontoggle, ondevices, onadd, onclient }: Props = $props();

  const nameOf = (mac: string) => names[mac] ?? mac;
  const meta = $derived(
    clients.length === 1
      ? t('vpn.client.meta', { name: clients[0]!.name })
      : clients.length
        ? t('vpn.client.metaMany', { n: clients.length })
        : undefined,
  );

  // Switch values that follow the router (also after a refused change).
  let on = $state<Record<string, boolean>>({});
  let kill = $state<Record<string, boolean>>({});
  $effect(() => {
    void revision;
    on = Object.fromEntries(clients.map((c) => [c.id, c.enabled]));
    kill = Object.fromEntries(
      clients.flatMap((c) => c.devices.map((d) => [`${c.id}/${d.mac}`, d.kill_switch] as const)),
    );
  });

  function setKill(c: VpnClient, mac: string, value: boolean) {
    ondevices(
      c,
      c.devices.map((d) => (d.mac === mac ? { ...d, kill_switch: value } : d)),
    );
  }
</script>

<Card title={t('vpn.client.title')} {meta} class="clients">
  {#snippet action()}
    <Button size="sm" icon="arrow-up" onclick={onimport}>{t('vpn.client.import')}</Button>
  {/snippet}
  {#if !clients.length}
    <EmptyState icon="vpn" title={t('vpn.client.none')} body={t('vpn.client.noneText')} />
  {/if}
  {#each clients as c (c.id)}
    {const st = $derived(clientState(c))}
    <div class="client" id="client-{c.id}">
      <div class="head">
        <span class="icon" aria-hidden="true"><Icon name="vpn" size={18} /></span>
        <span class="who">
          <strong>{c.name}</strong>
          <span class="muted small">
            {t('vpn.client.kind')}
            {#if c.endpoint}· {t('vpn.client.server')} <span class="mono">{c.endpoint}</span>{/if}
          </span>
        </span>
        <Badge tone={st.tone}>{t(st.key)}</Badge>
        <!-- A 44 px hit area on touch screens around the switch. -->
        <label class="hit">
          <Switch
            aria-label={c.name}
            bind:checked={() => on[c.id] ?? c.enabled, (v) => (on[c.id] = v)}
            disabled={busy}
            onchange={(e) => ontoggle(c, e.currentTarget.checked)}
          />
        </label>
        <MoreMenu
          label={t('vpn.client.more', { name: c.name })}
          items={[
            { label: t('vpn.peer.rename'), onselect: () => onclient(c, 'rename') },
            { label: t('vpn.peer.remove'), danger: true, onselect: () => onclient(c, 'remove') },
          ]}
        />
      </div>
      <h3 class="sub">{t('vpn.client.devices')}</h3>
      {#if c.devices.length}
        <ul class="devices" aria-label={t('vpn.client.devicesOf', { name: c.name })}>
          {#each c.devices as d (d.mac)}
            {const dn = $derived(nameOf(d.mac))}
            <li class="device">
              <span class="dev">
                <strong>{dn}</strong>
                <span class="mono muted">{d.ip}</span>
              </span>
              <Toggle
                class="kill"
                label={t('vpn.kill.label')}
                description={t('vpn.kill.text', { vpn: c.name })}
                bind:checked={
                  () => kill[`${c.id}/${d.mac}`] ?? d.kill_switch, (v) => (kill[`${c.id}/${d.mac}`] = v)
                }
                disabled={busy}
                onchange={(e) => setKill(c, d.mac, e.currentTarget.checked)}
              />
              <Button
                size="sm"
                variant="ghost"
                disabled={busy}
                aria-label={t('vpn.client.removeDevice', { device: dn, vpn: c.name })}
                onclick={() =>
                  ondevices(
                    c,
                    c.devices.filter((x) => x.mac !== d.mac),
                  )}
              >
                {t('vpn.peer.remove')}
              </Button>
            </li>
          {/each}
        </ul>
      {:else}
        <p class="none">{t('vpn.client.noDevices')}</p>
      {/if}
      <div class="row">
        <Button size="sm" icon="plus" disabled={busy} onclick={() => onadd(c)}>
          {t('vpn.client.add', { name: c.name })}
        </Button>
        <span class="muted small">{t('vpn.client.others')}</span>
      </div>
    </div>
  {/each}
</Card>

<style>
  .client {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  .client + .client {
    padding-top: 16px;
    border-top: 1px solid var(--border);
  }
  .head {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px 12px;
    padding: 12px 14px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .icon {
    width: 36px;
    height: 36px;
    border-radius: 10px;
    background: var(--surface-sunken);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .who {
    flex: 1 1 160px;
    min-width: 0;
    display: flex;
    flex-direction: column;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 12px;
  }
  .mono {
    font-family: var(--font-mono);
    font-size: 12px;
    overflow-wrap: anywhere;
  }
  .sub {
    margin: 4px 0 0;
    font-size: 14px;
    font-weight: 600;
  }
  .devices {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .device {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px 16px;
    padding: 10px 14px;
    border-bottom: 1px solid var(--border);
  }
  .device:last-child {
    border-bottom: 0;
  }
  .dev {
    display: flex;
    flex-direction: column;
    width: 200px;
    flex-shrink: 0;
  }
  .device :global(.kill) {
    flex: 1 1 260px;
    min-width: 0;
  }
  .none {
    margin: 0;
    padding: 12px 14px;
    border: 1px dashed var(--border-strong);
    border-radius: var(--radius-md);
    color: var(--ink-muted);
    font-size: 13px;
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 12px;
  }
  .hit {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    cursor: pointer;
  }
  @media (pointer: coarse) {
    .hit {
      min-width: var(--touch-target);
      min-height: var(--touch-target);
    }
  }
  @media (max-width: 640px) {
    .head {
      flex-wrap: nowrap;
      align-items: flex-start;
      gap: 8px;
    }
    .who {
      flex: 1 1 0;
    }
    .dev {
      width: auto;
      flex: 1 1 100%;
    }
  }
</style>
