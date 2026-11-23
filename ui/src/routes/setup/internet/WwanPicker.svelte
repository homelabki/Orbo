<!--
  Pick an upstream Wi-Fi to use as the uplink (`wan.wwanScan`, W4 "Join a Wi-Fi network"; W4b reuses it as
  the "Backup over Wi-Fi" in dual mode, #27): networks in range with their signal, then the password.
  Enterprise and WEP networks are listed but cannot be joined.
-->
<script lang="ts">
  import { onMount } from 'svelte';
  import { backend, type WifiBand, type WizardWwan, type WwanScanResult } from '$api';
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import TextField from '$lib/components/TextField.svelte';

  interface Props {
    value: WizardWwan | undefined;
    /** Dual mode (#27): join only when every wired uplink is down. */
    backup?: boolean;
    err: (field: string) => string | undefined;
    fieldId: (field: string) => string;
    onChange: (w: WizardWwan) => void;
  }

  let { value, backup = false, err, fieldId, onChange }: Props = $props();

  const uid = $props.id();
  let results: WwanScanResult[] | undefined = $state();
  let failed = $state(false);
  let scanning = $state(false);

  const joinable = (n: WwanScanResult) => ['none', 'psk2', 'sae', 'sae-mixed'].includes(n.encryption);
  const BAND: Record<WifiBand, string> = { '2g': '2.4', '5g': '5', '6g': '6' };

  async function scan() {
    scanning = true;
    failed = false;
    const r = await backend.wan.wwanScan();
    scanning = false;
    if (r.ok) results = r.data;
    else failed = true;
  }
  onMount(() => void scan());

  function pick(n: WwanScanResult) {
    if (!joinable(n) || !n.ssid) return;
    const same = value?.ssid === n.ssid;
    onChange({
      radio: n.radio,
      ssid: n.ssid,
      hidden: false,
      encryption: n.encryption as WizardWwan['encryption'],
      ...(same && value?.key ? { key: value.key } : {}),
      backup,
    });
  }

  function sub(n: WwanScanResult): string {
    const sec = t(`setup.internet.wwan.enc.${n.encryption}`);
    const bands = t('setup.internet.wwan.bands', { bands: n.bands.map((b) => BAND[b]).join(' + ') });
    return joinable(n) ? `${sec} · ${bands}` : `${sec} · ${bands} · ${t('setup.internet.wwan.unsupported')}`;
  }
  const tone = (q: number) => (q >= 60 ? 'success' : q >= 35 ? 'warning' : 'danger');
  const level = (q: number) => t(`setup.internet.wwan.signal.${tone(q)}`);
</script>

<section class="wwan" aria-labelledby="{uid}-h">
  <div class="head">
    <div class="txt">
      <h2 class="text-heading" id="{uid}-h">{t('setup.internet.wwan.title')}</h2>
      <p class="muted">{t('setup.internet.wwan.lead')}</p>
    </div>
    <Button variant="ghost" size="sm" icon="refresh" disabled={scanning} onclick={() => void scan()}>
      {t('setup.internet.wwan.rescan')}
    </Button>
  </div>
  {#if failed}
    <p class="error">{t('setup.internet.wwan.failed')}</p>
  {:else if !results}
    <Skeleton lines={3} announce />
  {:else if !results.length}
    <p class="muted">{t('setup.internet.wwan.none')}</p>
  {:else}
    <div
      class="list"
      role="radiogroup"
      aria-label={t('setup.internet.wwan.list')}
      id={fieldId('internet.wwan.ssid')}
    >
      {#each results as n (n.bssid)}
        {@const on = !!n.ssid && value?.ssid === n.ssid}
        <label class={['net', on && 'on', !joinable(n) && 'off']}>
          <input
            type="radio"
            name="{uid}-wwan"
            checked={on}
            disabled={!joinable(n) || !n.ssid}
            onchange={() => pick(n)}
          />
          <span class="name">
            <strong>{n.ssid ?? t('setup.internet.wwan.hidden')}</strong>
            <span class="muted small">{sub(n)}</span>
          </span>
          <span class="sig">
            <span class="num small">{t('setup.internet.wwan.dbm', { n: n.signal })}</span>
            <Meter
              value={n.quality}
              tone={tone(n.quality)}
              label={t('setup.internet.wwan.meter', { ssid: n.ssid ?? '', level: level(n.quality) })}
            />
          </span>
        </label>
      {/each}
    </div>
  {/if}
  {#if err('internet.wwan.ssid') && !value?.ssid}<p class="error">{err('internet.wwan.ssid')}</p>{/if}
  {#if value?.ssid && value.encryption !== 'none'}
    <TextField
      label={t('setup.internet.wwan.key', { ssid: value.ssid })}
      id={fieldId('internet.wwan.key')}
      type="password"
      autocomplete="off"
      value={value.key ?? ''}
      hint={t('setup.internet.wwan.keyHint')}
      error={err('internet.wwan.key')}
      oninput={(e) => onChange({ ...value, key: e.currentTarget.value })}
    />
  {/if}
</section>

<style>
  .wwan {
    display: flex;
    flex-direction: column;
    gap: 12px;
    padding: 20px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
  }
  .head {
    display: flex;
    align-items: flex-start;
    gap: 12px;
  }
  .txt {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  h2,
  p {
    margin: 0;
  }
  .muted {
    color: var(--ink-muted);
    font-size: 13px;
    line-height: 18px;
  }
  .small {
    font-size: 12px;
    line-height: 16px;
  }
  .error {
    color: var(--danger);
    font-size: 12px;
    font-weight: 500;
  }
  .list {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .net {
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: 56px;
    box-sizing: border-box;
    padding: 8px 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    background: var(--surface);
    cursor: pointer;
  }
  .net.on {
    border: 2px solid var(--accent);
    background: var(--accent-tint);
    padding: 7px 11px;
  }
  .net.off {
    cursor: not-allowed;
    opacity: 0.7;
  }
  .net:has(:focus-visible) {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  .net input {
    margin: 0;
    accent-color: var(--accent);
  }
  .name {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    overflow-wrap: anywhere;
  }
  .name strong {
    font-size: 14px;
  }
  .sig {
    width: 96px;
    flex-shrink: 0;
    display: flex;
    flex-direction: column;
    gap: 4px;
    text-align: right;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  @media (max-width: 639.98px) {
    .sig {
      width: 64px;
    }
  }
</style>
