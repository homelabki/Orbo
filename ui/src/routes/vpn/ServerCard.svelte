<!--
  @component
  The home WireGuard server: the big on/off toggle, endpoint, VPN network and devices, and one row per
  device. Every change is staged into safe apply by the page.
-->
<script lang="ts">
  import type { VpnAccess, VpnPeer, VpnStatus } from '$api';
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { endpointOf } from './format';
  import PeerRow from './PeerRow.svelte';

  interface Props {
    status: VpnStatus;
    now: number;
    /** A write is in flight: the toggle waits for it. */
    busy: boolean;
    /** Bumped after every write: the toggle shows the router's value again (also after a failure). */
    revision: number;
    ontoggle: (on: boolean) => void;
    onsettings: () => void;
    onadd: () => void;
    onaccess: (p: VpnPeer, a: VpnAccess) => void;
    onpeer: (p: VpnPeer, action: 'renew' | 'rename' | 'toggle' | 'remove') => void;
  }

  let { status, now, busy, revision, ontoggle, onsettings, onadd, onaccess, onpeer }: Props = $props();

  const srv = $derived(status.server);
  const endpoint = $derived(endpointOf(status));
  let on = $state(false);
  $effect(() => {
    void revision;
    on = !!srv?.enabled;
  });
  const connected = $derived(status.peers.filter((p) => p.enabled && p.connected).length);
</script>

<Card title={t('vpn.server.title')} meta={srv?.interface ?? 'wg0'} class="server">
  {#snippet action()}
    <Button variant="primary" size="sm" icon="plus" onclick={onadd} disabled={!srv?.enabled}>
      {t('vpn.server.add')}
    </Button>
  {/snippet}
  <div id="vpn-server">
    <Toggle
      size="lg"
      label={t('vpn.server.toggle')}
      description={t(srv ? 'vpn.server.toggleText' : 'vpn.server.setupText')}
      bind:checked={on}
      disabled={busy}
      onchange={(e) => ontoggle(e.currentTarget.checked)}
    />
  </div>
  {#if srv}
    <div class="stats">
      <div class="stat">
        <span class="label">{t('vpn.stat.endpoint')}</span>
        <span class="mono value">{endpoint ?? t('vpn.stat.endpointNone')}</span>
        <span class="sub">{t(srv.endpoint ? 'vpn.stat.endpointDdns' : 'vpn.stat.endpointWan')}</span>
        <Button size="sm" variant="ghost" icon="settings" class="edit" onclick={onsettings}>
          {t('vpn.server.settings')}
        </Button>
      </div>
      <div class="stat">
        <span class="label">{t('vpn.stat.network')}</span>
        <span class="mono value">{srv.subnet}</span>
        <span class="sub">{t('vpn.stat.router', { ip: srv.address })}</span>
      </div>
      <div class="stat">
        <span class="label">{t('vpn.stat.devices')}</span>
        <span class="num value big">{status.peers.length}</span>
        <span class="sub">{t('vpn.stat.connected', { n: connected })}</span>
      </div>
    </div>
    {#if status.peers.length}
      <ul class="peers" aria-label={t('vpn.peers.label')}>
        {#each status.peers as p (p.id)}
          <PeerRow
            peer={p}
            {now}
            onaccess={(a) => onaccess(p, a)}
            onrenew={() => onpeer(p, 'renew')}
            onrename={() => onpeer(p, 'rename')}
            ontoggle={() => onpeer(p, 'toggle')}
            onremove={() => onpeer(p, 'remove')}
          />
        {/each}
      </ul>
    {:else}
      <p class="none">{t('vpn.peers.none')}</p>
    {/if}
  {/if}
</Card>

<style>
  .stats {
    display: grid;
    grid-template-columns: 2fr 1fr 1fr;
    gap: 8px;
  }
  .stat {
    display: flex;
    flex-direction: column;
    gap: 4px;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    min-width: 0;
  }
  .label,
  .sub {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
  .value {
    font-size: 13px;
    color: var(--ink);
    overflow-wrap: anywhere;
  }
  .big {
    font-size: 15px;
    font-weight: 600;
  }
  .mono {
    font-family: var(--font-mono);
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .stat :global(.edit) {
    align-self: flex-start;
    margin-left: -8px;
  }
  .peers {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .none {
    margin: 0;
    padding: 14px;
    border: 1px dashed var(--border-strong);
    border-radius: var(--radius-md);
    color: var(--ink-muted);
    font-size: 13px;
  }
  @media (max-width: 640px) {
    .stats {
      grid-template-columns: 1fr 1fr;
    }
    .stat:first-child {
      grid-column: span 2;
    }
  }
</style>
