<!--
  @component
  VPN (#52): the home WireGuard server, its devices with status and handshake, adding a device with a
  QR code and a downloadable config, full tunnel or home network only per device. Every change goes
  through `orbo.vpn`, which stages it into safe apply (pending banner, apply with rollback, Keep /
  Revert); the shell does the rest. Private keys stay on the router: a device's config comes back
  once from `addPeer` / `renewPeer` and lives only in this page's memory.
-->
<script lang="ts">
  import { onDestroy, untrack } from 'svelte';
  import { backend, type VpnAccess, type VpnPeer, type VpnPeerCreated } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import DeviceCard from './DeviceCard.svelte';
  import { headline, uciExcerpt } from './format';
  import PeerModal from './PeerModal.svelte';
  import ServerCard from './ServerCard.svelte';
  import ServerModal from './ServerModal.svelte';
  import { write, type Issued, type Written } from './stage';

  const vpn = resource(() => backend.vpn.status(), { poll: 5000 });

  // Read again after each safe-apply step (staged, applied, kept, reverted, rolled back).
  let seen: string | null = null;
  $effect(() => {
    const s = apply.status;
    const k = `${s?.state}:${s?.changes}:${s?.last?.outcome}@${s?.last?.at}`;
    untrack(() => {
      if (seen !== null && k !== seen) void vpn.reload();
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
  let dialog = $state<{ kind: 'settings' } | { kind: 'rename' | 'remove' | 'renew'; peer: VpnPeer } | null>(
    null,
  );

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
  {@const s = vpn.data}
  <div class="head">
    <h2 class="title">{headline(s)}</h2>
    <p class="lead">{t('vpn.lead')}</p>
  </div>

  {#if vpn.error}
    <ErrorBanner error={vpn.error} what={t('vpn.what')} onRetry={vpn.reload} retrying={vpn.refreshing} />
  {/if}

  <div class="grid">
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
  {:else if dialog && dialog.kind !== 'settings'}
    {@const d = dialog}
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
  @media (min-width: 1180px) {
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
