<!--
  @component
  Add a Wi-Fi network or change one: name, the network it joins (when adding), security, password, bands
  and hidden name. Changing the name or password of the network this browser may be on warns first.
-->
<script lang="ts">
  import type { WifiBand, WpadFeatures } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { stage } from '../internet/stage';
  import { generatePassword } from '../setup/wifi/password';
  import { bandLabel, netName, securityLabel } from './format';
  import {
    ENCRYPTIONS,
    netErrors,
    netOps,
    readRadios,
    removeNetOps,
    type Configs,
    type Encryption,
    type Errors,
    type WifiNet,
  } from './model';

  interface Props {
    cfg: Configs;
    /** The network to change; absent to add one. */
    net?: WifiNet;
    /** Local networks a new Wi-Fi network can join. */
    networks: string[];
    /** mesh (#250): what the wpad can do for fast roaming; absent while unknown. */
    wpad?: WpadFeatures;
    onclose: () => void;
  }

  let { cfg, net: n, networks, wpad, onclose }: Props = $props();

  // svelte-ignore state_referenced_locally
  let ssid = $state(n?.ssid ?? '');
  // svelte-ignore state_referenced_locally
  let network = $state(n?.network ?? (networks.includes('guest') ? 'guest' : (networks[0] ?? 'lan')));
  // svelte-ignore state_referenced_locally
  let encryption = $state<Encryption>(n?.encryption ?? 'sae-mixed');
  // svelte-ignore state_referenced_locally
  let key = $state(n?.key_ ?? generatePassword());
  // svelte-ignore state_referenced_locally
  let bands = $state<WifiBand[]>(n ? [...n.bands] : ['2g', '5g']);
  // svelte-ignore state_referenced_locally
  let hidden = $state(n?.hidden ?? false);
  // svelte-ignore state_referenced_locally
  let roaming = $state(n?.roaming ?? false);
  let show = $state(false);
  let errors = $state<Errors>({});
  let failure = $state<string | null>(null);
  let busy = $state(false);

  const uid = $props.id();
  // mesh (#250): 802.11r needs a password and a wpad built with it (every one but wpad-mini).
  // wi-fi passwords (#392): not where one leads elsewhere.
  const canRoam = $derived(encryption !== 'none' && wpad?.ft !== false && !n?.away);
  const radios = $derived(readRadios(cfg));
  const reconnect = $derived(
    !!n && n.network === 'lan' && n.enabled && (ssid !== n.ssid || (encryption !== 'none' && key !== n.key_)),
  );
  const err = (f: string) => {
    const e = errors[f];
    return e ? t(`wifi.error.${e.code}`, e.params) : undefined;
  };

  function toggleBand(b: WifiBand, on: boolean) {
    bands = on ? [...bands, b] : bands.filter((x) => x !== b);
  }

  async function save(e: SubmitEvent) {
    e.preventDefault();
    const v = { ssid, network, encryption, key: key.trim(), bands, hidden, roaming: roaming && canRoam };
    errors = netErrors(v, cfg, n);
    if (Object.keys(errors).length) return;
    busy = true;
    failure = await stage(
      netOps(cfg, v, n, wpad),
      t(n ? 'wifi.label.edit' : 'wifi.label.add', { ssid: v.ssid }),
    );
    busy = false;
    if (!failure) onclose();
  }

  async function remove() {
    if (!n) return;
    busy = true;
    failure = await stage(removeNetOps(cfg, n), t('wifi.label.remove', { ssid: n.ssid }));
    busy = false;
    if (!failure) onclose();
  }
</script>

<Modal
  open
  title={n ? t('wifi.form.editTitle', { ssid: n.ssid }) : t('wifi.form.addTitle')}
  description={t('wifi.form.lead')}
  onClose={onclose}
  {busy}
  width={520}
>
  <form id="wifi-form" class="form" onsubmit={save} novalidate>
    <TextField
      label={t('wifi.form.ssid')}
      bind:value={ssid}
      error={err('ssid')}
      autocomplete="off"
      spellcheck="false"
    />
    {#if !n}
      <Select
        label={t('wifi.form.network')}
        hint={t('wifi.form.networkHint')}
        options={networks.map((x) => ({ value: x, label: netName(x) }))}
        bind:value={network}
        error={err('network')}
      />
    {/if}
    <Select
      label={t('wifi.net.security')}
      options={ENCRYPTIONS.map((x) => ({
        value: x,
        label: securityLabel(x),
        disabled: !!n?.pskFile && x !== 'psk2',
      }))}
      bind:value={encryption}
      hint={n?.pskFile ? t('wifi.pw.lock.security') : t(`wifi.security.${encryption}.hint`)}
    />
    {#if encryption !== 'none'}
      <TextField
        label={t('wifi.net.password')}
        type={show ? 'text' : 'password'}
        bind:value={key}
        error={err('key')}
        hint={t('wifi.form.keyHint')}
        mono
        autocomplete="new-password"
        spellcheck="false"
      >
        {#snippet end()}
          <Button size="sm" variant="ghost" onclick={() => (show = !show)} aria-pressed={show}>
            {t(show ? 'wifi.hide' : 'wifi.show')}
          </Button>
        {/snippet}
      </TextField>
      <div>
        <Button size="sm" icon="refresh" onclick={() => ((key = generatePassword()), (show = true))}>
          {t('wifi.form.generate')}
        </Button>
      </div>
    {/if}
    <fieldset aria-describedby={errors.bands ? `${uid}-bands` : undefined}>
      <legend>{t('wifi.form.bands')}</legend>
      <div class="bands">
        {#each radios as r (r.section)}
          <label class="check">
            <input
              type="checkbox"
              checked={bands.includes(r.band)}
              disabled={n?.away && r.band !== '6g' && !n.bands.includes(r.band)}
              onchange={(e) => toggleBand(r.band, e.currentTarget.checked)}
            />
            <span>{bandLabel(r.band)}</span>
          </label>
        {/each}
      </div>
      {#if n?.away && radios.some((r) => r.band !== '6g' && !n.bands.includes(r.band))}
        <span class="hint">{t('wifi.pw.lock.bands')}</span>
      {/if}
      {#if errors.bands}<span class="error" id="{uid}-bands">{err('bands')}</span>{/if}
    </fieldset>
    <Toggle label={t('wifi.form.hidden')} description={t('wifi.form.hiddenText')} bind:checked={hidden} />
    <!-- mesh (#250): fast roaming 802.11r/k/v -->
    <Toggle
      label={t('wifi.form.roaming')}
      description={n?.away
        ? t('wifi.pw.lock.roaming')
        : encryption === 'none'
          ? t('wifi.form.roamingOpen')
          : wpad?.ft === false
            ? t('wifi.form.roamingNoFt', { package: wpad.package ?? 'wpad' })
            : wpad && !wpad.wnm
              ? t('wifi.form.roamingBasic', { package: wpad.package ?? 'wpad' })
              : t('wifi.form.roamingText')}
      disabled={!canRoam}
      bind:checked={roaming}
    />
    {#if reconnect}
      <Banner tone="warning" title={t('wifi.form.reconnect.title')}>{t('wifi.form.reconnect.body')}</Banner>
    {/if}
    {#if failure}<Banner tone="danger">{failure}</Banner>{/if}
  </form>
  {#snippet footer()}
    {#if n && n.network !== 'lan'}
      <Button variant="danger-quiet" onclick={remove} disabled={busy} class="left">
        {t('wifi.form.remove')}
      </Button>
    {/if}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button type="submit" form="wifi-form" variant="primary" disabled={busy}>
      {t(n ? 'wifi.form.save' : 'wifi.form.add')}
    </Button>
  {/snippet}
</Modal>

<style>
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  fieldset {
    border: 0;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  legend {
    font-weight: 600;
    font-size: 14px;
    padding: 0 0 6px;
  }
  .bands {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }
  .check {
    display: inline-flex;
    align-items: center;
    gap: 8px;
    min-height: 36px;
    padding: 0 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-pill);
    cursor: pointer;
    font-size: 13px;
  }
  .check:has(input:checked) {
    border-color: var(--accent);
    background: var(--accent-tint);
  }
  .check input {
    width: 16px;
    height: 16px;
    margin: 0;
    accent-color: var(--accent);
  }
  .check:has(input:focus-visible) {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  .hint {
    font-size: 12px;
    color: var(--ink-muted);
  }
  .error {
    font-size: 12px;
    color: var(--danger-ink, var(--danger));
  }
  :global(.left) {
    margin-right: auto;
  }
  @media (pointer: coarse) {
    .check {
      min-height: var(--touch-target);
    }
  }
</style>
