<!--
  @component
  wwan band (#286): Wi-Fi uplink › Edit. Opens on the network the router is set to join now (`wireless.wwan`):
  its name, security, password and band, with the live link from `orbo.wan wwanInfo`, all editable in place.
  The band picks the radio (`wireless.wwan.device`); picking another one scans only that radio for the same
  network and says what moves with it (the access points on that radio follow the box's channel; in bridge
  mode the box sees a new device). "Choose another network" opens the scan (`onscan`).
-->
<script lang="ts">
  import { backend, type WifiBand, type WwanScanResult, type WwanSeen } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import {
    build,
    isBridge,
    radiosOf,
    readWwan,
    withUplink,
    wwanEditOps,
    wwanErrors,
    type Configs,
    type DualSettings,
    type WwanSettings,
  } from './ops';
  import { rememberJoin } from './portal';
  import SecretField from './SecretField.svelte';
  import { fieldError, stage } from './stage';

  interface Props {
    cfg: Configs;
    dual: DualSettings | null;
    onclose: () => void;
    /** "Choose another network": the scan dialog. */
    onscan: () => void;
  }

  let { cfg, dual, onclose, onscan }: Props = $props();

  const uid = $props.id();
  const link = resource(() => backend.wan.wwanInfo(), { connection: null });
  // svelte-ignore state_referenced_locally
  const cur = readWwan(cfg) ?? { radio: '', ssid: '', encryption: 'psk2' as const, name: '' };
  let ssid = $state(cur.ssid);
  let encryption = $state<WwanSettings['encryption']>(cur.encryption);
  let key = $state(cur.key ?? '');
  let name = $state(cur.name);
  let radio = $state(cur.radio);
  let errors = $state<Record<string, string>>({});
  let failure = $state<string | null>(null);
  let busy = $state(false);

  const BAND: Record<WifiBand, string> = { '2g': '2.4', '5g': '5', '6g': '6' };
  const ghz = (b: WifiBand | undefined) => (b ? t('internet.wwanEdit.ghz', { n: BAND[b] }) : '');
  const radios = $derived(link.data?.radios ?? radiosOf(cfg).map((r) => ({ ...r, ap: [] as string[] })));
  const target = $derived(radios.find((r) => r.radio === radio));
  const moved = $derived(radio !== cur.radio);
  const signal = (q: number) =>
    t(q >= 60 ? 'internet.wwan.strong' : q >= 35 ? 'internet.wwan.fair' : 'internet.wwan.weak');
  const tone = (q: number) => (q >= 60 ? 'success' : q >= 35 ? 'neutral' : 'warning');

  /** Scan of one radio, when another band is picked: null while it runs, 'failed' when it did. */
  let scans = $state<Record<string, WwanScanResult[] | null | 'failed'>>({});
  async function check(r: string) {
    if (r === cur.radio || scans[r] !== undefined) return;
    scans[r] = null;
    const res = await backend.wan.wwanScan(r);
    scans[r] = res.ok ? res.data : 'failed';
  }
  /** The network as heard on the picked radio, from that radio's scan. */
  const heard = $derived.by((): WwanSeen | 'scanning' | 'failed' | 'missing' | undefined => {
    if (!moved || !target) return undefined;
    const s = scans[radio];
    if (s === undefined || s === null) return 'scanning';
    if (s === 'failed') return 'failed';
    const n = s.find((x) => x.ssid === ssid);
    if (!n || !n.bands.includes(target.band)) return 'missing';
    return (
      n.seen?.find((x) => x.radio === radio) ?? {
        band: target.band,
        radio,
        bssid: n.bssid,
        channel: n.channel,
        signal: n.signal,
        quality: n.quality,
      }
    );
  });
  const seen = $derived(typeof heard === 'object' ? heard : undefined);

  async function save(e: SubmitEvent) {
    e.preventDefault();
    const w: WwanSettings = {
      radio,
      ssid: ssid.trim(),
      ...(cur.bssid ? { bssid: cur.bssid } : {}),
      encryption,
      key: encryption === 'none' ? undefined : key,
      name: name.trim(),
    };
    errors = wwanErrors(w);
    if (new TextEncoder().encode(w.ssid).length > 32) errors.ssid = 'too-long';
    if (Object.keys(errors).length) return;
    busy = true;
    const ops = build(cfg, (o) => wwanEditOps(o, cfg, w, withUplink(cfg, dual, 'wwan'), link.data?.macaddr));
    failure = await stage(ops, t('internet.label.wwan', { ssid: w.ssid }));
    busy = false;
    if (!failure) {
      if (ops.length) rememberJoin(w.ssid);
      onclose();
    }
  }
</script>

<Modal
  open
  title={t('internet.wwanEdit.title')}
  description={t('internet.wwanEdit.lead')}
  onClose={onclose}
  {busy}
  width={560}
>
  <form id="wwan-edit-form" class="form" onsubmit={save} novalidate>
    <div class="now" aria-live="polite">
      {#if link.status === 'loading'}
        <Skeleton height="20px" lines={1} announce />
      {:else if link.data?.connected}
        <span class="text">
          <strong>{t('internet.wwanEdit.connected', { ssid: link.data.ssid ?? cur.ssid })}</strong>
          <span class="muted small">
            {t('internet.wwanEdit.live', {
              band: ghz(link.data.band),
              channel: link.data.channel ?? '?',
              dbm: link.data.signal ?? '?',
            })}
          </span>
        </span>
        <Badge tone={tone(link.data.quality ?? 0)}>{signal(link.data.quality ?? 0)}</Badge>
      {:else}
        <span class="muted">{t('internet.wwanEdit.notConnected')}</span>
      {/if}
    </div>
    <div>
      <Button size="sm" icon="search" onclick={onscan} disabled={busy}>
        {t('internet.wwanEdit.other')}
      </Button>
    </div>

    <TextField
      label={t('internet.wwanEdit.ssid')}
      bind:value={ssid}
      error={fieldError(errors.ssid)}
      maxlength={32}
      autocomplete="off"
      spellcheck="false"
    />
    <Select
      label={t('internet.wwanEdit.security')}
      options={(['sae-mixed', 'sae', 'psk2', 'none'] as const).map((v) => ({
        value: v,
        label: t(`internet.wwan.enc.${v}`),
      }))}
      bind:value={encryption}
    />
    {#if encryption !== 'none'}
      <SecretField
        label={t('internet.wwan.key', { ssid: ssid || cur.ssid })}
        bind:value={key}
        error={fieldError(errors.key)}
      />
    {:else}
      <Banner tone="warning" flat>{t('internet.wwan.open')}</Banner>
    {/if}

    {#if radios.length > 1 || moved}
      <fieldset>
        <legend class="legend">{t('internet.wwanEdit.band')}</legend>
        <div class="list" role="radiogroup" aria-label={t('internet.wwanEdit.band')}>
          {#each radios as r (r.radio)}
            {const now = $derived(r.radio === cur.radio)}
            <label class={['net', radio === r.radio && 'on']}>
              <input
                type="radio"
                name="{uid}-band"
                value={r.radio}
                bind:group={radio}
                onchange={() => void check(r.radio)}
              />
              <span class="text">
                <strong>{ghz(r.band)}</strong>
                <span class="muted small">
                  {now
                    ? link.data?.connected && link.data.radio === r.radio
                      ? t('internet.wwanEdit.bandNow', { channel: link.data.channel ?? '?' })
                      : t('internet.wwanEdit.bandSet')
                    : t(`internet.wwanEdit.bandHint.${r.band}`)}
                </span>
              </span>
            </label>
          {/each}
        </div>
      </fieldset>
      {#if moved && target}
        {#if heard === 'scanning'}
          <p class="muted small" role="status">
            {t('internet.wwanEdit.scanning', { ssid, band: ghz(target.band) })}
          </p>
        {:else if heard === 'failed'}
          <Banner tone="warning" flat>{t('internet.wwanEdit.scanFailed', { band: ghz(target.band) })}</Banner>
        {:else if heard === 'missing'}
          <Banner tone="warning" flat>
            {t('internet.wwanEdit.missing', { ssid, band: ghz(target.band) })}
          </Banner>
        {:else if seen}
          <p class="muted small" role="status">
            {t('internet.wwanEdit.heard', {
              ssid,
              band: ghz(target.band),
              dbm: seen.signal,
              channel: seen.channel,
              level: signal(seen.quality),
            })}
          </p>
        {/if}
        {#if target.ap.length}
          <Banner tone="info" flat>
            {seen
              ? t('internet.wwanEdit.apFollow', {
                  aps: target.ap.join(', '),
                  band: ghz(target.band),
                  ssid,
                  channel: seen.channel,
                })
              : t('internet.wwanEdit.apFollowAny', {
                  aps: target.ap.join(', '),
                  band: ghz(target.band),
                  ssid,
                })}
          </Banner>
        {/if}
        {#if isBridge(cfg)}
          <Banner tone="info" flat>{t('internet.wwanEdit.bridge')}</Banner>
        {/if}
      {/if}
    {/if}

    <TextField
      label={t('internet.form.name')}
      bind:value={name}
      hint={t('internet.form.nameHint')}
      error={fieldError(errors.name)}
      maxlength={32}
      placeholder={t('internet.uplink.wwan')}
    />
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </form>
  {#snippet footer()}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant="primary" type="submit" form="wwan-edit-form" disabled={busy}>
      {t('internet.stage')}
    </Button>
  {/snippet}
</Modal>

<style>
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .now {
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: 44px;
    padding: 10px 12px;
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
  }
  fieldset {
    margin: 0;
    padding: 0;
    border: 0;
    display: flex;
    flex-direction: column;
    gap: 8px;
    min-width: 0;
  }
  .legend {
    padding: 0;
    font-size: 13px;
    font-weight: 600;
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
    min-height: 44px;
    padding: 10px 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    background: var(--surface);
    cursor: pointer;
  }
  .net:hover {
    background: var(--surface-sunken);
  }
  .net.on {
    border-color: var(--accent);
    box-shadow: 0 0 0 1px var(--accent);
  }
  .net input {
    width: 18px;
    height: 18px;
    margin: 0;
    accent-color: var(--accent);
    flex-shrink: 0;
  }
  .text {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    overflow-wrap: anywhere;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 12px;
  }
</style>
