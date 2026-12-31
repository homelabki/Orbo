<!--
  @component
  VPN (#52): the home WireGuard server, its devices with status and handshake, adding a device with a
  QR code and a downloadable config, full tunnel or home network only per device. VPN clients (#53):
  WireGuard client import, which home devices use it, a kill switch per device, OpenVPN install card. Every change goes
  through `orbo.vpn`, which stages it into safe apply (pending banner, apply with rollback, Keep /
  Revert); the shell does the rest. Private keys stay on the router: a device's config comes back
  once from `addPeer` / `renewPeer` and lives only in this page's memory.
-->
<script lang="ts">
  import { onDestroy, untrack } from 'svelte';
  import {
    backend,
    type VpnAccess,
    type VpnClient,
    type VpnClientDevice,
    type VpnPeer,
    type VpnPeerCreated,
  } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import { features } from '$lib/states/features.svelte'; // router packages (#403)
  import InstallCard from '$lib/states/InstallCard.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import ClientCard from './ClientCard.svelte';
  import DeviceCard from './DeviceCard.svelte';
  import DevicePicker from './DevicePicker.svelte';
  import { deviceNames, headline, uciExcerpt } from './format';
  import ImportModal from './ImportModal.svelte';
  import OpenVpnCard from './OpenVpnCard.svelte';
  import PeerModal from './PeerModal.svelte';
  import ServerCard from './ServerCard.svelte';
  import ServerModal from './ServerModal.svelte';
  import { write, type Issued, type Written } from './stage';

  const vpn = resource(() => backend.vpn.status(), { poll: 5000 });
  // vpn clients (#53): device names for "Which devices use it" (static leases, then host hints).
  const hints = resource(() => backend.hosts.hints(), { connection: null });
  const dhcp = resource(() => backend.uci.get('dhcp'), { connection: null });
  const names = $derived(deviceNames(dhcp.data, hints.data));

  $effect(() => void features.ensure()); // router packages (#403)

  // Read again after each safe-apply step (staged, applied, kept, reverted, rolled back).
  let seen: string | null = null;
  $effect(() => {
    const k = apply.step;
    untrack(() => {
      if (seen !== null && k !== seen) {
        void vpn.reload();
        void dhcp.reload();
      }
      seen = k;
    });
  });

  // Relative times ("1 min ago") move on between polls.
  let now = $state(Date.now());
  const tick = setInterval(() => (now = Date.now()), 15_000);
  $effect(() => {
    void vpn.data; // and with every status read, so "3 days ago" never shows a reply as from the future
    now = Date.now();
  });
  onDestroy(() => clearInterval(tick));

  let issued = $state.raw<Issued | null>(null);
  let busy = $state(false);
  let revision = $state(0);
  type Dialog =
    | { kind: 'settings' }
    | { kind: 'rename' | 'remove' | 'renew'; peer: VpnPeer }
    | { kind: 'import' }
    | { kind: 'pick'; client: VpnClient }
    | { kind: 'client-rename' | 'client-remove'; client: VpnClient };
  let dialog = $state<Dialog | null>(null);

  async function run<T>(call: () => Promise<Written<T>>, failTitle: string): Promise<Written<T>> {
    busy = true;
    const r = await call();
    busy = false;
    revision++;
    void vpn.reload();
    if (!r.ok && failTitle) toast({ tone: 'danger', title: failTitle, body: r.message });
    return r;
  }

  const created = (d: VpnPeerCreated) => d.status;

  function toggleServer(on: boolean) {
    void run(() => write(() => backend.vpn.setServer({ enabled: on })), t('vpn.saveFailed'));
  }

  function setAccess(p: VpnPeer, access: VpnAccess) {
    void run(() => write(() => backend.vpn.updatePeer({ id: p.id, access })), t('vpn.saveFailed'));
  }

  async function addDevice(name: string, access: VpnAccess) {
    const r = await run(() => write(() => backend.vpn.addPeer({ name, access }), created), '');
    if (r.ok) issued = { peer: r.data.peer, config: r.data.config, renewed: false };
    return r;
  }

  function onpeer(p: VpnPeer, action: 'renew' | 'rename' | 'toggle' | 'remove') {
    if (action === 'toggle')
      void run(
        () => write(() => backend.vpn.updatePeer({ id: p.id, enabled: !p.enabled })),
        t('vpn.saveFailed'),
      );
    else dialog = { kind: action, peer: p };
  }

  async function confirmPeer(kind: 'rename' | 'remove' | 'renew', p: VpnPeer, name?: string) {
    if (kind === 'rename') return run(() => write(() => backend.vpn.updatePeer({ id: p.id, name })), '');
    if (kind === 'remove') {
      const r = await run(() => write(() => backend.vpn.removePeer(p.id)), '');
      if (r.ok && issued?.peer.id === p.id) issued = null;
      return r;
    }
    const r = await run(() => write(() => backend.vpn.renewPeer(p.id), created), '');
    if (r.ok) {
      issued = { peer: r.data.peer, config: r.data.config, renewed: true };
      reveal();
    }
    return r;
  }

  /* vpn clients (#53) */
  function toggleClient(c: VpnClient, enabled: boolean) {
    void run(() => write(() => backend.vpn.updateClient({ id: c.id, enabled })), t('vpn.saveFailed'));
  }

  const setDevices = (c: VpnClient, devices: VpnClientDevice[]) =>
    run(
      () =>
        write(() =>
          backend.vpn.updateClient({
            id: c.id,
            devices: devices.map((d) => ({ mac: d.mac, ip: d.ip, kill_switch: d.kill_switch })),
          }),
        ),
      '',
    );

  async function changeDevices(c: VpnClient, devices: VpnClientDevice[]) {
    const r = await setDevices(c, devices);
    if (!r.ok) toast({ tone: 'danger', title: t('vpn.saveFailed'), body: r.message });
  }

  function confirmClient(kind: 'client-rename' | 'client-remove', c: VpnClient, name?: string) {
    return kind === 'client-rename'
      ? run(() => write(() => backend.vpn.updateClient({ id: c.id, name })), '')
      : run(() => write(() => backend.vpn.removeClient(c.id)), '');
  }

  /** "Add a device" in the card header: bring the form (or the new device) into view. */
  function reveal() {
    queueMicrotask(() => {
      const card = document.getElementById('vpn-device');
      card?.scrollIntoView?.({ block: 'nearest' });
      const focus = card?.querySelector<HTMLElement>('#vpn-add-name, button');
      focus?.focus({ preventScroll: true });
    });
  }

  const advanced = $derived(vpn.data ? uciExcerpt(vpn.data) : '');
</script>

{#if vpn.status === 'loading' && !vpn.data}
  <LoadingSkeleton shape="grid" count={2} what={t('vpn.what')} />
{:else if !vpn.data}
  {#if vpn.error}
    <ErrorBanner
      error={vpn.error}
      what={t('vpn.what')}
      reassure
      at={vpn.failedAt}
      retrying={vpn.refreshing}
      onRetry={vpn.reload}
    />
  {/if}
{:else}
  {const s = $derived(vpn.data)}
  <div class="head">
    <h2 class="title">{headline(s)}</h2>
    <p class="lead">{t('vpn.lead')}</p>
  </div>

  {#if vpn.error}
    <ErrorBanner error={vpn.error} what={t('vpn.what')} onRetry={vpn.reload} retrying={vpn.refreshing} />
  {/if}

  <div class="grid">
    <!-- router packages (#403): wireguard-tools is optional; what is configured stays in sight -->
    {#if features.get('wireguard')?.installed === false}
      <div class="all"><InstallCard feature="wireguard" /></div>
    {/if}
    {#if features.get('wireguard')?.installed !== false || s.server || s.clients.length}
      <div class="wide">
        <ServerCard
          status={s}
          {now}
          {busy}
          {revision}
          ontoggle={toggleServer}
          onsettings={() => (dialog = { kind: 'settings' })}
          onadd={() => {
            issued = null;
            reveal();
          }}
          onaccess={setAccess}
          {onpeer}
        />
      </div>
      <div class="narrow" id="vpn-device">
        <DeviceCard server={s.server} {issued} onadd={addDevice} ondone={() => (issued = null)} />
      </div>
      <div class="wide" id="vpn-clients">
        <ClientCard
          clients={s.clients}
          {names}
          {busy}
          {revision}
          onimport={() => (dialog = { kind: 'import' })}
          ontoggle={toggleClient}
          ondevices={changeDevices}
          onadd={(client) => (dialog = { kind: 'pick', client })}
          onclient={(client, a) =>
            (dialog = { kind: a === 'rename' ? 'client-rename' : 'client-remove', client })}
        />
      </div>
    {/if}
    <div class="narrow">
      <OpenVpnCard />
    </div>
  </div>

  {#if advanced}
    <details class="advanced">
      <summary>
        <strong>{t('vpn.advanced.title')}</strong>
        <span class="muted small">{t('vpn.advanced.text')}</span>
      </summary>
      <pre>{advanced}</pre>
    </details>
  {/if}

  {#if dialog?.kind === 'settings' && s.server}
    <ServerModal server={s.server} locked={s.peers.length > 0} onclose={() => (dialog = null)} />
  {:else if dialog?.kind === 'import'}
    <ImportModal onclose={() => (dialog = null)} />
  {:else if dialog?.kind === 'pick'}
    {const c = $derived(dialog.client)}
    <DevicePicker
      client={c}
      taken={s.clients.flatMap((x) => x.devices.map((d) => d.mac))}
      {names}
      onsave={(devices) => setDevices(c, devices)}
      onclose={() => (dialog = null)}
    />
  {:else if dialog?.kind === 'client-rename' || dialog?.kind === 'client-remove'}
    {const d = $derived(dialog)}
    <PeerModal
      kind={d.kind === 'client-rename' ? 'rename' : 'remove'}
      peer={d.client}
      client
      onconfirm={(name) => confirmClient(d.kind, d.client, name)}
      onclose={() => (dialog = null)}
    />
  {:else if dialog?.kind === 'rename' || dialog?.kind === 'remove' || dialog?.kind === 'renew'}
    {const d = $derived(dialog)}
    <PeerModal
      kind={d.kind}
      peer={d.peer}
      onconfirm={(name) => confirmPeer(d.kind, d.peer, name)}
      onclose={() => (dialog = null)}
    />
  {/if}
{/if}

<style>
  .head {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  .title {
    margin: 0;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .lead {
    margin: 0;
    font-size: 13px;
    color: var(--ink-muted);
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(12, minmax(0, 1fr));
    gap: 16px;
    align-items: start;
  }
  .grid > * {
    grid-column: span 12;
    min-width: 0;
    display: flex;
    flex-direction: column;
  }
  .grid > * > :global(*) {
    flex: 1;
  }
  @container page (min-width: 1000px) {
    .wide {
      grid-column: span 8;
    }
    .narrow {
      grid-column: span 4;
    }
  }
  .advanced {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
    padding: 14px 20px;
  }
  summary {
    cursor: pointer;
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 4px 10px;
    min-height: 24px;
  }
  pre {
    margin: 12px 0 0;
    padding: 12px 14px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-family: var(--font-mono);
    font-size: 12px;
    line-height: 18px;
    color: var(--ink);
    white-space: pre;
    overflow-x: auto;
    tab-size: 4;
  }
  @media (pointer: coarse) {
    summary {
      min-height: var(--touch-target);
    }
  }
</style>
