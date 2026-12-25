<!--
  @component
  One Wi-Fi network: on/off, the network it joins, its bands, security, devices, a QR code to join, Share
  (big QR code and password) and Edit. On phones the password shows with a Show button (M-WiFi).
-->
<script lang="ts">
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import Switch from '$lib/components/Switch.svelte';
  import { bandLabel, netName, roleOf, securityLabel } from './format';
  import type { WifiNet } from './model';
  import Qr from './Qr.svelte';

  interface Props {
    net: WifiNet;
    devices: number;
    busy?: boolean;
    /** Off by schedule (#360): the text of its chip. */
    offText?: string;
    ontoggle: (on: boolean) => unknown;
    onshare: () => void;
    onedit: () => void;
  }

  let { net: n, devices, busy = false, offText, ontoggle, onshare, onedit }: Props = $props();
  let show = $state(false);
  /** Redraws the switch from `net.enabled` after a toggle (staged, refused or asked first). */
  let tick = $state(0);
  const role = $derived(roleOf(n.network));
</script>

<div class="wrap" id="wifi-{n.ifaces[0]?.section}">
  <Card title={n.ssid} as="article" class={n.enabled ? '' : 'off'}>
    {#snippet action()}
      {#key `${n.enabled}:${tick}`}
        <Switch
          checked={n.enabled}
          disabled={busy}
          aria-label={t('wifi.net.on', { ssid: n.ssid })}
          onchange={async (e: Event) => {
            await ontoggle((e.currentTarget as HTMLInputElement).checked);
            tick++;
          }}
        />
      {/key}
    {/snippet}
    <div class="line">
      <RoleTag {role}>{t(`setup.ports.tag.${role}`)}</RoleTag>
      <span class="muted small">{t('wifi.net.joins', { name: netName(n.network) })}</span>
    </div>
    <div class="line">
      {#each n.bands as b (b)}<span class="chip">{bandLabel(b)}</span>{/each}
      {#if n.roaming}<span class="chip">{t('wifi.net.roamingChip')}</span>{/if}
      {#if !n.enabled}<span class="chip off-chip">{offText ?? t('wifi.net.offChip')}</span>{/if}
    </div>
    <div class={['body', !n.enabled && 'dim']}>
      <dl class="facts">
        <div>
          <dt>{t('wifi.net.security')}</dt>
          <dd>{securityLabel(n.encryption)}</dd>
        </div>
        <div>
          <dt>{t('wifi.net.devices')}</dt>
          <dd class="num">{devices}</dd>
        </div>
        <div>
          <dt>{t('wifi.net.hidden')}</dt>
          <dd>{t(n.hidden ? 'wifi.yes' : 'wifi.no')}</dd>
        </div>
      </dl>
      <div class="qr">
        <Qr
          ssid={n.ssid}
          encryption={n.encryption}
          password={n.key_}
          hidden={n.hidden}
          label={t('wifi.net.qr', { ssid: n.ssid })}
          size={112}
        />
      </div>
    </div>
    {#if n.encryption !== 'none'}
      <div class="pw">
        <span class="muted small">{t('wifi.net.password')}</span>
        <code class="mono">{show ? n.key_ : '••••••••••••'}</code>
        <Button size="sm" variant="ghost" onclick={() => (show = !show)} aria-pressed={show}>
          {t(show ? 'wifi.hide' : 'wifi.show')}
        </Button>
      </div>
    {/if}
    <div class="foot">
      <Button icon="qr" onclick={onshare} aria-label={t('wifi.net.share', { ssid: n.ssid })}>
        {t('wifi.share')}
      </Button>
      <Button
        variant="ghost"
        icon="settings"
        onclick={onedit}
        aria-label={t('wifi.net.edit', { ssid: n.ssid })}
      >
        {t('wifi.edit')}
      </Button>
    </div>
  </Card>
</div>

<style>
  .wrap {
    display: flex;
    flex-direction: column;
    min-width: 0;
    scroll-margin-top: 80px;
  }
  .wrap > :global(*) {
    flex: 1;
  }
  .line {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 6px 8px;
  }
  .chip {
    display: inline-flex;
    align-items: center;
    height: 22px;
    padding: 0 8px;
    border: 1px solid var(--border);
    border-radius: var(--radius-pill);
    font-size: 12px;
    font-weight: 600;
    white-space: nowrap;
    font-variant-numeric: tabular-nums;
  }
  .off-chip {
    color: var(--ink-muted);
  }
  .body {
    display: flex;
    gap: 16px;
    align-items: flex-start;
  }
  .facts {
    flex: 1;
    min-width: 0;
    margin: 0;
    display: flex;
    flex-direction: column;
    gap: 8px;
    font-size: 13px;
  }
  .facts div {
    display: flex;
    justify-content: space-between;
    gap: 8px;
  }
  dt {
    color: var(--ink-muted);
  }
  dd {
    margin: 0;
    font-weight: 600;
    text-align: right;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .pw {
    display: none;
    align-items: center;
    gap: 8px;
  }
  .pw code {
    flex: 1;
    min-width: 0;
    overflow-wrap: anywhere;
    font-family: var(--font-mono);
    font-size: 13px;
  }
  .foot {
    display: flex;
    gap: 8px;
    padding-top: 12px;
    border-top: 1px solid var(--border);
    margin-top: auto;
  }
  .foot > :global(:last-child) {
    margin-left: auto;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
  }
  .body.dim {
    opacity: 0.6;
  }
  @media (max-width: 639.98px) {
    .qr {
      display: none;
    }
    .pw {
      display: flex;
    }
  }
</style>
