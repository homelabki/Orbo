<!--
  Pick an upstream Wi-Fi to use as the uplink (`wan.wwanScan`, W4 "Join a Wi-Fi network"; W4b reuses it as
  the "Backup over Wi-Fi" in dual mode, #27): networks in range with their signal, then the password.
  Enterprise and WEP networks are listed but cannot be joined. "Other network" joins a hidden one by name.
  A network heard on several bands offers "Connect on" (the radio of that band); a radio whose driver cannot
  also serve an access point (`ap_sta: false`) says so, as the Wi-Fi step turns that band off.
-->
<script lang="ts">
  import { onMount, type Snippet } from 'svelte';
  import {
    backend,
    type WifiBand,
    type WifiEncryption,
    type WizardStatus,
    type WizardWwan,
    type WwanScanResult,
  } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import Select from '$lib/components/Select.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import TextField from '$lib/components/TextField.svelte';

  interface Props {
    value: WizardWwan | undefined;
    /** Dual mode (#27): "Backup over Wi-Fi", joined only when every wired uplink is down. */
    backup?: boolean;
    err: (field: string) => string | undefined;
    fieldId: (field: string) => string;
    onChange: (w: WizardWwan) => void;
    /** Under the password (the "Use as third backup" switch). */
    footer?: Snippet;
  }

  let { value, backup = false, err, fieldId, onChange, footer }: Props = $props();

  const uid = $props.id();
  let results: WwanScanResult[] | undefined = $state();
  let failed = $state(false);
  let scanning = $state(false);
  let radios: WizardStatus['radios'] = $state([]);
  /** "Other network" is picked: the name is typed in (hidden network). */
  let other = $state(false);
  $effect.pre(() => {
    if (value?.hidden) other = true;
  });

  const ENCRYPTIONS: WifiEncryption[] = ['psk2', 'sae-mixed', 'sae', 'none'];
  /** A hidden network is joined on the 2.4 GHz radio (the longest reach), else the first one. */
  const hiddenRadio = $derived(
    radios.find((r) => r.band === '2g')?.radio ??
      radios[0]?.radio ??
      results?.find((n) => n.bands.includes('2g'))?.radio ??
      results?.[0]?.radio ??
      'radio0',
  );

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
  onMount(() => {
    void scan();
    void backend.wizard.status().then((r) => {
      if (r.ok) radios = r.data.radios;
    });
  });

  function pick(n: WwanScanResult) {
    if (!joinable(n) || !n.ssid) return;
    other = false;
    const same = value?.ssid === n.ssid && !value.hidden;
    onChange({
      radio: n.radio,
      ssid: n.ssid,
      hidden: false,
      encryption: n.encryption as WizardWwan['encryption'],
      ...(same && value?.key ? { key: value.key } : {}),
      backup,
    });
  }

  function pickOther() {
    other = true;
    if (value?.hidden) return;
    onChange({ radio: hiddenRadio, ssid: '', hidden: true, encryption: 'psk2', backup });
  }
  const hiddenValue = $derived(value?.hidden ? value : undefined);

  /** The radio serving each band (the first one, as the router picks for its access points). */
  const radioOf = (b: WifiBand) => radios.find((r) => r.band === b);
  const BANDS: WifiBand[] = ['2g', '5g', '6g'];
  /** Bands the picked network can be joined on: those it was heard on (any band for a hidden one). */
  const joinBands = $derived.by(() => {
    if (!value) return [];
    const row = value.hidden ? undefined : results?.find((n) => n.ssid === value.ssid);
    const heard = value.hidden ? BANDS : (row?.bands ?? []);
    return BANDS.filter((b) => heard.includes(b) && radioOf(b));
  });
  const joinBand = $derived(radios.find((r) => r.radio === value?.radio)?.band);
  const noAp = $derived(radios.find((r) => r.radio === value?.radio)?.ap_sta === false);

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
      {#if backup}
        <div class="row">
          <h2 class="text-heading" id="{uid}-h">{t('setup.internet.wwan.backupTitle')}</h2>
          <Badge tone="neutral" dot={false}>{t('setup.internet.wwan.optional')}</Badge>
        </div>
        <p class="muted">{t('setup.internet.wwan.backupLead')}</p>
      {:else}
        <h2 class="text-heading" id="{uid}-h">{t('setup.internet.wwan.title')}</h2>
        <p class="muted">{t('setup.internet.wwan.lead')}</p>
        <p class="muted">{t('setup.internet.wwan.portal')}</p>
      {/if}
    </div>
    <Button variant="ghost" size="sm" icon="refresh" disabled={scanning} onclick={() => void scan()}>
      {t('setup.internet.wwan.rescan')}
    </Button>
  </div>
  {#if failed}
    <p class="error">{t('setup.internet.wwan.failed')}</p>
  {:else if !results}
    <Skeleton lines={3} announce />
  {:else}
    {#if !results.length}<p class="muted">{t('setup.internet.wwan.none')}</p>{/if}
    <div
      class="list"
      role="radiogroup"
      aria-label={t('setup.internet.wwan.list')}
      id={other ? undefined : fieldId('internet.wwan.ssid')}
    >
      {#each results as n (n.bssid)}
        {const on = $derived(!other && !!n.ssid && value?.ssid === n.ssid)}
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
      <label class={['net', other && 'on']}>
        <input type="radio" name="{uid}-wwan" checked={other} onchange={pickOther} />
        <span class="name">
          <strong>{t('setup.internet.wwan.other')}</strong>
          <span class="muted small">{t('setup.internet.wwan.otherText')}</span>
        </span>
      </label>
    </div>
  {/if}
  {#if err('internet.wwan.ssid') && !value?.ssid && !other}<p class="error">
      {err('internet.wwan.ssid')}
    </p>{/if}
  {#if other && hiddenValue}
    <div class="hidden">
      <TextField
        label={t('setup.internet.wwan.ssid')}
        id={fieldId('internet.wwan.ssid')}
        autocomplete="off"
        spellcheck="false"
        maxlength={32}
        value={hiddenValue.ssid}
        error={err('internet.wwan.ssid')}
        oninput={(e) => onChange({ ...hiddenValue, ssid: e.currentTarget.value })}
      />
      <Select
        label={t('setup.internet.wwan.security')}
        id={fieldId('internet.wwan.encryption')}
        options={ENCRYPTIONS.map((v) => ({ value: v, label: t(`setup.internet.wwan.enc.${v}`) }))}
        value={hiddenValue.encryption}
        onchange={(e) => onChange({ ...hiddenValue, encryption: e.currentTarget.value as WifiEncryption })}
      />
    </div>
    {#if hiddenValue.encryption !== 'none'}
      <TextField
        label={t('setup.internet.wwan.hiddenKey')}
        id={fieldId('internet.wwan.key')}
        type="password"
        autocomplete="off"
        value={hiddenValue.key ?? ''}
        hint={t('setup.internet.wwan.keyHint')}
        error={err('internet.wwan.key')}
        oninput={(e) => onChange({ ...hiddenValue, key: e.currentTarget.value })}
      />
    {/if}
  {:else if value?.ssid && value.encryption !== 'none'}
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
  {#if value && joinBands.length > 1}
    <Select
      label={t('setup.internet.wwan.band')}
      id={fieldId('internet.wwan.radio')}
      options={joinBands.map((b) => ({ value: b, label: t(`setup.wifi.band.${b}`) }))}
      value={joinBand ?? ''}
      hint={t('setup.internet.wwan.bandHint')}
      error={err('internet.wwan.radio')}
      onchange={(e) => {
        const r = radioOf(e.currentTarget.value as WifiBand);
        if (r && value) onChange({ ...value, radio: r.radio });
      }}
    />
  {/if}
  {#if value?.ssid && noAp && joinBand}
    <p class="muted" role="note">
      {t('setup.internet.wwan.noAp', { band: t(`setup.wifi.band.${joinBand}`) })}
    </p>
  {/if}
  {@render footer?.()}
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
  .row {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px;
  }
  .hidden {
    display: grid;
    grid-template-columns: minmax(0, 2fr) minmax(0, 1fr);
    gap: 12px;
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
    .hidden {
      grid-template-columns: minmax(0, 1fr);
    }
    .sig {
      width: 64px;
    }
  }
</style>
