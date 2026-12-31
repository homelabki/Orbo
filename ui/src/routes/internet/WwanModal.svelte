<!--
  @component
  "Join a Wi-Fi network": scan for upstream Wi-Fi (`orbo.wan wwanScan`), pick one, type its password, and
  stage it as an uplink (the last backup when dual WAN is set up), or as a repeater (#182): the Wi-Fi is the
  only uplink and the Internet port becomes a LAN port (`ports.setRoles`, in the same safe-apply session).
-->
<script lang="ts">
  import { backend, type WifiBand, type WwanScanResult } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import {
    build,
    hasWired,
    withUplink,
    wwanErrors,
    wwanOps,
    type Configs,
    type DualSettings,
    type WwanSettings,
  } from './ops';
  import { rememberJoin } from './portal';
  import SecretField from './SecretField.svelte';
  import { fieldError, stage, stageRepeaterPorts } from './stage';

  interface Props {
    cfg: Configs;
    dual: DualSettings | null;
    onclose: () => void;
    /** bridge mode (#232): the repeater is staged, continue with the switch to bridge mode. */
    onbridge?: () => void;
    /** router mode (#290): the use picked in the mode selector. */
    initialUse?: 'repeater' | 'bridge';
  }

  let { cfg, dual, onclose, onbridge, initialUse }: Props = $props();

  const scan = resource(() => backend.wan.wwanScan(), { connection: null });
  let picked = $state<string | null>(null);
  let key = $state('');
  let name = $state('');
  let errors = $state<Record<string, string>>({});
  let failure = $state<string | null>(null);
  let busy = $state(false);
  // Backup next to a wired uplink, or repeater: Wi-Fi only, every Ethernet port LAN.
  const wired = $derived(hasWired(cfg));
  // bridge mode (#232): or bridge, a repeater that relays the Wi-Fi to the LAN ports (relayd).
  // svelte-ignore state_referenced_locally
  let use = $state<'backup' | 'repeater' | 'bridge'>(initialUse ?? (hasWired(cfg) ? 'backup' : 'repeater'));
  const uses = $derived(
    wired ? (['backup', 'repeater', 'bridge'] as const) : (['repeater', 'bridge'] as const),
  );

  const supported = (n: WwanScanResult) => ['sae-mixed', 'sae', 'psk2', 'none'].includes(n.encryption);
  const rowId = (n: WwanScanResult) => n.ssid ?? n.bssid;
  const networks = $derived(scan.data ?? []);
  const choice = $derived(networks.find((n) => rowId(n) === picked));
  const signal = (q: number) =>
    t(q >= 60 ? 'internet.wwan.strong' : q >= 35 ? 'internet.wwan.fair' : 'internet.wwan.weak');
  const bands = (n: WwanScanResult) =>
    n.bands.map((b) => ({ '2g': '2.4', '5g': '5', '6g': '6' })[b]).join(' + ') + ' GHz';
  // wwan band (#286): a network heard on several bands is joined on the band the user picks.
  let bandPick = $state<string | null>(null);
  const GHZ: Record<WifiBand, string> = { '2g': '2.4', '5g': '5', '6g': '6' };
  const joinRadio = $derived(
    bandPick && choice?.seen?.some((x) => x.radio === bandPick) ? bandPick : choice?.radio,
  );

  async function save(e: SubmitEvent) {
    e.preventDefault();
    if (!choice) {
      errors = { ssid: 'pick' };
      return;
    }
    const w: WwanSettings = {
      radio: joinRadio ?? choice.radio,
      ssid: choice.ssid ?? '',
      encryption: choice.encryption as WwanSettings['encryption'],
      key: choice.encryption === 'none' ? undefined : key,
      name: name.trim(),
    };
    if (!choice.ssid) w.bssid = choice.bssid;
    errors = wwanErrors(w);
    if (Object.keys(errors).length) return;
    const ssid = w.ssid || w.bssid || '';
    busy = true;
    if (wired && use !== 'backup') {
      // The Wi-Fi uplink first (setRoles accepts no Internet port once it is staged), then the ports.
      failure = await stage(
        build(cfg, (o) => wwanOps(o, w, null)),
        t('internet.label.repeater', { ssid }),
      );
      if (!failure) failure = await stageRepeaterPorts();
    } else {
      const ops = build(cfg, (o) => wwanOps(o, w, withUplink(cfg, dual, 'wwan')));
      failure = await stage(ops, t('internet.label.wwan', { ssid }));
    }
    busy = false;
    if (!failure) {
      rememberJoin(ssid);
      if (use === 'bridge' && onbridge) onbridge();
      else onclose();
    }
  }
</script>

<Modal
  open
  title={t('internet.add.wwan')}
  description={t('internet.wwan.lead')}
  onClose={onclose}
  {busy}
  width={560}
>
  <form id="wwan-form" class="form" onsubmit={save} novalidate>
    <fieldset>
      <legend class="legend">
        <span>{t('internet.wwan.networks')}</span>
        <Button
          size="sm"
          variant="ghost"
          icon="refresh"
          onclick={() => scan.reload()}
          disabled={scan.refreshing}
        >
          {t('internet.wwan.rescan')}
        </Button>
      </legend>
      {#if scan.status === 'loading' || (scan.refreshing && !networks.length)}
        <div class="list" aria-busy="true">
          <Skeleton height="56px" lines={3} announce />
        </div>
      {:else if scan.status === 'error' && scan.error}
        <ErrorBanner error={scan.error} what={t('internet.wwan.what')} onRetry={scan.reload} />
      {:else if !networks.length}
        <p class="muted">{t('internet.wwan.none')}</p>
      {:else}
        <div class="list">
          {#each networks as n (rowId(n))}
            {const ok = $derived(supported(n))}
            <label class={['net', !ok && 'off', picked === rowId(n) && 'on']}>
              <input type="radio" name="wwan" value={rowId(n)} bind:group={picked} disabled={!ok} />
              <span class="text">
                <strong>{n.ssid ?? t('internet.wwan.hidden', { bssid: n.bssid })}</strong>
                <span class="muted small">
                  {ok
                    ? `${t(`internet.wwan.enc.${n.encryption}`)} · ${bands(n)}`
                    : t('internet.wwan.unsupported')}
                </span>
              </span>
              <Badge tone={n.quality >= 60 ? 'success' : n.quality >= 35 ? 'neutral' : 'warning'}>
                {signal(n.quality)}
              </Badge>
            </label>
          {/each}
        </div>
      {/if}
      {#if errors.ssid}<span class="error" role="alert">{t('internet.wwan.pick')}</span>{/if}
    </fieldset>

    {#if choice}
      {#if choice.encryption !== 'none'}
        <SecretField
          label={t('internet.wwan.key', { ssid: choice.ssid ?? choice.bssid })}
          bind:value={key}
          error={fieldError(errors.key)}
        />
      {:else}
        <Banner tone="warning" flat>{t('internet.wwan.open')}</Banner>
      {/if}
      {#if choice.seen && choice.seen.length > 1}
        <!-- wwan band (#286) -->
        <fieldset>
          <legend class="legend">{t('internet.wwanEdit.band')}</legend>
          <div class="list">
            {#each choice.seen as s (s.radio)}
              <label class={['net', joinRadio === s.radio && 'on']}>
                <input
                  type="radio"
                  name="wwan-band"
                  value={s.radio}
                  checked={joinRadio === s.radio}
                  onchange={() => (bandPick = s.radio)}
                />
                <span class="text">
                  <strong>{t('internet.wwanEdit.ghz', { n: GHZ[s.band] })}</strong>
                  <span class="muted small">
                    {t('internet.wwanEdit.seen', { dbm: s.signal, channel: s.channel })}
                  </span>
                </span>
                <Badge tone={s.quality >= 60 ? 'success' : s.quality >= 35 ? 'neutral' : 'warning'}>
                  {signal(s.quality)}
                </Badge>
              </label>
            {/each}
          </div>
        </fieldset>
      {/if}
      <TextField
        label={t('internet.form.name')}
        bind:value={name}
        hint={t('internet.form.nameHint')}
        error={fieldError(errors.name)}
        maxlength={32}
        placeholder={t('internet.uplink.wwan')}
      />
      <fieldset>
        <legend class="legend">{t('internet.wwan.use')}</legend>
        <div class="list">
          {#each uses as u (u)}
            <label class={['net', use === u && 'on']}>
              <input type="radio" name="wwan-use" value={u} bind:group={use} />
              <span class="text">
                <strong>{t(`internet.wwan.use.${u}`)}</strong>
                <span class="muted small">
                  {t(
                    u === 'backup'
                      ? 'internet.wwan.backup'
                      : u === 'repeater'
                        ? wired
                          ? 'internet.wwan.use.repeaterHint'
                          : 'internet.wwan.repeaterOnly'
                        : 'internet.wwan.use.bridgeHint',
                  )}
                </span>
              </span>
            </label>
          {/each}
        </div>
      </fieldset>
      {#if wired && use === 'repeater'}
        <Banner tone="info" flat>{t('internet.wwan.repeaterNote')}</Banner>
      {:else if use === 'bridge'}
        <Banner tone="info" flat>{t('internet.wwan.bridgeNote')}</Banner>
      {/if}
    {/if}
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </form>
  {#snippet footer()}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant="primary" type="submit" form="wwan-form" disabled={busy}>{t('internet.stage')}</Button>
  {/snippet}
</Modal>

<style>
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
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
    display: flex;
    align-items: center;
    justify-content: space-between;
    width: 100%;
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
  .net.off {
    cursor: not-allowed;
    color: var(--ink-muted);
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
  .error {
    color: var(--danger);
    font-size: 12px;
  }
</style>
