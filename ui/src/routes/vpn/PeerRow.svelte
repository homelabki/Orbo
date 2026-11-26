<!--
  @component
  One device of the home VPN server: name and VPN address, status, last handshake, data, a new QR
  code, the more menu (rename, turn off/on, remove) and its allowed access.
-->
<script lang="ts">
  import type { VpnAccess, VpnPeer } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Segmented from '$lib/components/Segmented.svelte';
  import { ago, peerData } from './format';
  import MoreMenu from './MoreMenu.svelte';

  interface Props {
    peer: VpnPeer;
    now: number;
    onaccess: (a: VpnAccess) => void;
    onrenew: () => void;
    onrename: () => void;
    ontoggle: () => void;
    onremove: () => void;
  }

  let { peer, now, onaccess, onrenew, onrename, ontoggle, onremove }: Props = $props();

  const laptop = $derived(/laptop|macbook|notebook|computer|\bpc\b|desktop/i.test(peer.name));
  const state = $derived(
    !peer.enabled
      ? { tone: 'neutral' as const, key: 'vpn.peer.off' }
      : peer.connected
        ? { tone: 'success' as const, key: 'vpn.peer.connected' }
        : { tone: 'neutral' as const, key: 'vpn.peer.idle' },
  );
</script>

<li class="peer" id="peer-{peer.id}">
  <div class="top">
    <span class="icon" aria-hidden="true"><Icon name={laptop ? 'dashboard' : 'clients'} size={18} /></span>
    <span class="who">
      <strong>{peer.name}</strong>
      <span class="mono muted">{peer.address}</span>
    </span>
    <Badge tone={state.tone}>{t(state.key)}</Badge>
    <span class="facts">
      <span class="fact">
        {t('vpn.peer.handshake')}
        <strong class="num">{ago(peer.last_handshake, now)}</strong>
      </span>
      <span class="fact">
        {t('vpn.peer.data')}
        <strong class="num">{peerData(peer)}</strong>
      </span>
    </span>
    <span class="actions">
      <Button size="sm" icon="qr" onclick={onrenew} aria-label={t('vpn.peer.qrFor', { name: peer.name })}>
        {t('vpn.peer.qr')}
      </Button>
      <MoreMenu
        label={t('vpn.peer.more', { name: peer.name })}
        items={[
          { label: t('vpn.peer.rename'), onselect: onrename },
          { label: t(peer.enabled ? 'vpn.peer.turnOff' : 'vpn.peer.turnOn'), onselect: ontoggle },
          { label: t('vpn.peer.remove'), danger: true, onselect: onremove },
        ]}
      />
    </span>
  </div>
  <div class="access">
    <span class="access-label" aria-hidden="true">{t('vpn.peer.access')}</span>
    <Segmented
      size="sm"
      label={t('vpn.peer.accessFor', { name: peer.name })}
      value={peer.access}
      options={[
        { value: 'full', label: t('vpn.access.full') },
        { value: 'lan', label: t('vpn.access.lan') },
      ]}
      onchange={onaccess}
    />
  </div>
</li>

<style>
  .peer {
    display: flex;
    flex-direction: column;
    gap: 10px;
    padding: 12px 14px;
    border-bottom: 1px solid var(--border);
  }
  .peer:last-child {
    border-bottom: 0;
  }
  .top {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px 12px;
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
    display: flex;
    flex-direction: column;
    min-width: 150px;
  }
  .mono {
    font-family: var(--font-mono);
    font-size: 12px;
  }
  .muted {
    color: var(--ink-muted);
  }
  .fact {
    display: flex;
    flex-direction: column;
    font-size: 12px;
    color: var(--ink-muted);
  }
  .facts {
    display: flex;
    gap: 12px;
    margin-left: 12px;
  }
  .fact strong {
    color: var(--ink);
    font-size: 13px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .actions {
    margin-left: auto;
    display: flex;
    align-items: center;
    gap: 6px;
  }
  .access {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 6px 12px;
    padding-left: 48px;
  }
  .access-label {
    font-size: 12px;
    font-weight: 600;
    color: var(--ink-muted);
  }
  @media (max-width: 640px) {
    .who {
      flex: 1 1 0;
      min-width: 0;
    }
    .facts {
      order: 1;
      flex-basis: 100%;
      margin-left: 48px;
    }
    .actions {
      order: 2;
      margin-left: 48px;
    }
    .access {
      padding-left: 0;
    }
  }
</style>
