<!--
  Step 6, Wi-Fi (#32, board W6): the main network (name, password with show/hide and a generator,
  security, country, one name on all bands or a name per band, the bands among the detected radios) with
  a QR preview to join it, a one-click guest network and an optional smart-home network (2.4 GHz).
  Checked as you type (SSID ≤ 32 bytes of UTF-8, key 8–63 characters) and by the router on Next.
  "Broadcast a Wi-Fi network" off keeps the networks, disabled (a router used only wired, or as a Wi-Fi
  client). A band whose radio joins the upstream Wi-Fi (Internet step) and cannot also be an access point
  (`ap_sta: false` in the status) is left out of every network.
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte';
  import {
    backend,
    type WifiBand,
    type WifiEncryption,
    type WizardInternet,
    type WizardPlan,
    type WizardStatus,
    type WizardWifi,
    type WizardWifiNetwork,
  } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import QuickToggle from '$lib/components/QuickToggle.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import Select from '$lib/components/Select.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { wizard } from '../draft.svelte';
  import type { StepProps } from '../steps';
  import {
    issueMessage,
    keyError,
    ssidError,
    wifiErrors,
    wifiIssues,
    type NetworkId,
    type WifiErrors,
  } from '../wifi/check';
  import { countries } from '../wifi/countries';
  import { generatePassword, strength } from '../wifi/password';
  import { encodeQr, qrPath } from '$lib/qr';
  import { wifiPayload } from '../wifi/qr';

  let { draft, onChange, onValid, registerNext }: StepProps<WizardWifi> = $props();

  const BANDS: WifiBand[] = ['2g', '5g', '6g'];
  const SECURITY: WifiEncryption[] = ['sae-mixed', 'sae', 'psk2'];
  const uid = $props.id();

  // The draft only seeds the fields; from then on the fields are the truth and every edit is saved.
  // svelte-ignore state_referenced_locally
  const initial = draft ? ($state.snapshot(draft) as WizardWifi) : undefined;
  let loaded = $state(false);
  let radios: WifiBand[] = $state([]);
  let statusRadios: WizardStatus['radios'] = $state([]);
  let homeOn = $state(true);
  let country = $state('');
  let home: WizardWifiNetwork = $state(net('lan', 'Orbo-Home', ['2g']));
  let guest: WizardWifiNetwork = $state(net('guest', 'Orbo-Guest', ['2g']));
  let iot: WizardWifiNetwork = $state(net('iot', 'Orbo-IoT', ['2g'], 'psk2'));
  let guestOn = $state(false);
  let iotOn = $state(false);
  /** Networks the router has today: switching one off keeps it, disabled, instead of removing it. */
  let existed = $state({ guest: false, iot: false });
  let was: { ssid: string; key?: string } | undefined = $state();
  let split = $state(false);
  let showKey = $state(false);
  let showErrors = $state(false);
  let server: WifiErrors = $state({});
  let base: WizardPlan | null = null;

  /** The band whose radio is the upstream Wi-Fi and cannot also serve an access point, if any. */
  const blocked: WifiBand | undefined = $derived.by(() => {
    const inet = (wizard.sections.internet as WizardInternet | undefined) ?? base?.internet;
    const ww = inet && (inet.mode === 'wwan' || inet.wwan?.backup) ? inet.wwan : undefined;
    const r = ww && statusRadios.find((x) => x.radio === ww.radio);
    if (!r || r.ap_sta !== false) return undefined;
    return statusRadios.find((x) => x.band === r.band)?.radio === r.radio ? r.band : undefined;
  });
  /** Bands an access point can use. */
  const usable = $derived(radios.filter((b) => b !== blocked));
  /** A network's bands without the blocked one; a side network falls back to another band. */
  function served(n: WizardWifiNetwork, side: boolean): WizardWifiNetwork {
    if (!blocked || !n.bands.includes(blocked)) return n;
    let bands = n.bands.filter((b) => b !== blocked);
    if (side && !bands.length) bands = usable.filter((b) => b !== '6g').slice(0, 1);
    const band_ssids =
      n.band_ssids &&
      Object.fromEntries(Object.entries(n.band_ssids).filter(([b]) => bands.includes(b as WifiBand)));
    return { ...n, bands, ...(band_ssids ? { band_ssids } : {}) };
  }
  const value: WizardWifi = $derived(
    homeOn
      ? {
          country,
          networks: [
            served(home, false),
            ...(guestOn ? [served(guest, true)] : existed.guest ? [{ ...guest, enabled: false }] : []),
            ...(iotOn ? [served(iot, true)] : existed.iot ? [{ ...iot, enabled: false }] : []),
          ],
        }
      : {
          country,
          networks: [
            { ...home, enabled: false },
            ...(existed.guest ? [{ ...guest, enabled: false }] : []),
            ...(existed.iot ? [{ ...iot, enabled: false }] : []),
          ],
        },
  );
  const errors = $derived(loaded ? wifiErrors(value) : {});
  const valid = $derived(loaded && (!radios.length || !Object.keys(errors).length));
  const countryOptions = $derived(
    countries(country).map((c) => ({ value: c.code, label: `${c.name} (${c.code})` })),
  );
  const qr = $derived.by(() => {
    if (errors['lan.ssid'] || errors['lan.key']) return undefined;
    return qrPathOf(wifiPayload(home.ssid, home.encryption, home.key));
  });
  const rejoin = $derived(!!was && (was.ssid !== home.ssid || (was.key ?? '') !== (home.key ?? '')));

  function net(
    network: NetworkId,
    ssid: string,
    bands: WifiBand[],
    encryption: WifiEncryption = 'sae-mixed',
  ) {
    return { network, enabled: true, ssid, key: generatePassword(), encryption, bands } as WizardWifiNetwork;
  }
  function qrPathOf(payload: string): { size: number; path: string } {
    const code = encodeQr(payload)!;
    return { size: code.size + 8, path: qrPath(code) };
  }

  onMount(() => {
    void Promise.all([backend.wizard.status(), backend.wizard.defaults()]).then(([sr, dr]) => {
      if (dr.ok) base = dr.data;
      const now = dr.ok ? dr.data.wifi : undefined;
      if (sr.ok) statusRadios = sr.data.radios;
      radios = sr.ok
        ? BANDS.filter((b) => sr.data.radios.some((r) => r.band === b))
        : BANDS.filter((b) => now?.networks.some((n) => n.bands.includes(b)));
      const start = initial ?? now;
      const find = (w: WizardWifi | undefined, id: NetworkId) => w?.networks.find((n) => n.network === id);
      const nowHome = find(now, 'lan');
      if (nowHome) was = { ssid: nowHome.ssid, ...(nowHome.key ? { key: nowHome.key } : {}) };
      existed = { guest: !!find(now, 'guest'), iot: !!find(now, 'iot') };

      country = start?.country ?? 'US';
      const fit = (bands: WifiBand[]) => bands.filter((b) => radios.includes(b));
      const h = find(start, 'lan');
      home = h ? { ...h, bands: fit(h.bands) } : net('lan', 'Orbo-Home', [...radios]);
      homeOn = home.enabled !== false;
      home.enabled = true;
      split = !!home.band_ssids && Object.keys(home.band_ssids).length > 0;
      const g = find(start, 'guest');
      const noSix = radios.filter((b) => b !== '6g');
      guest = g
        ? { ...g, bands: fit(g.bands) }
        : net('guest', 'Orbo-Guest', noSix.length ? noSix : [...radios]);
      guestOn = !!g?.enabled;
      const i = find(start, 'iot');
      iot = i
        ? { ...i, bands: fit(i.bands) }
        : net('iot', 'Orbo-IoT', radios.includes('2g') ? ['2g'] : radios.slice(0, 1), 'psk2');
      iotOn = !!i?.enabled;
      loaded = true;
    });
    registerNext(next);
    return () => registerNext(null);
  });

  // untrack: saving the draft reads all of it (JSON), which must not make these effects depend on it.
  $effect(() => {
    if (!loaded || !radios.length) return;
    const v = $state.snapshot(value) as WizardWifi;
    untrack(() => onChange(v));
  });
  $effect(() => {
    const ok = valid;
    untrack(() => onValid(ok));
  });

  function edited(...keys: string[]) {
    const next = { ...server };
    for (const k of keys) delete next[k];
    server = next;
  }

  function defaultBandName(b: WifiBand): string {
    return `${home.ssid}-${t(`setup.wifi.band.${b}.short`)}`.slice(0, 32);
  }
  function setSplit(on: boolean) {
    split = on;
    if (on) home.band_ssids = Object.fromEntries(home.bands.slice(1).map((b) => [b, defaultBandName(b)]));
    else delete home.band_ssids;
    edited('lan.band_ssids');
  }
  function setHomeOn(on: boolean) {
    homeOn = on;
    // Kept (disabled) for later: the router still checks the name and password.
    if (!on && (ssidError(home.ssid) || keyError(home))) {
      home.ssid = was?.ssid ?? 'Orbo-Home';
      home.key = generatePassword();
    }
    if (!on) guestOn = iotOn = false;
    server = {};
  }
  function toggleBand(b: WifiBand) {
    if (b === blocked) return;
    const on = home.bands.includes(b);
    home.bands = BANDS.filter((x) => (x === b ? !on : home.bands.includes(x)));
    if (split) {
      const names = home.band_ssids ?? {};
      home.band_ssids = Object.fromEntries(
        home.bands
          .slice(1)
          .map((x) => [x, names[x] ?? (x === home.bands[0] ? home.ssid : defaultBandName(x))]),
      );
    }
    edited('lan.bands');
  }

  const fieldId = (key: string) => `${uid}-${key.replaceAll('.', '-')}`;
  function err(key: string): string | undefined {
    if (server[key]) return issueMessage(key, server[key]);
    if (!showErrors || !errors[key]) return undefined;
    return issueMessage(key, errors[key]);
  }

  async function next(): Promise<boolean> {
    if (!radios.length) return true;
    if (!homeOn) {
      const found = await wifiIssues(base, $state.snapshot(value) as WizardWifi);
      return !found || !Object.keys(found).length;
    }
    showErrors = true;
    if (Object.keys(errors).length) return focusFirst(Object.keys(errors));
    const found = await wifiIssues(base, $state.snapshot(value) as WizardWifi);
    if (!found || !Object.keys(found).length) return true;
    server = found;
    return focusFirst(Object.keys(found));
  }

  async function focusFirst(keys: string[]): Promise<false> {
    await tick();
    for (const k of keys) {
      const el =
        document.getElementById(fieldId(k)) ??
        document.getElementById(fieldId(k.replace(/\.(bands|band_ssids).*$/, '.ssid')));
      if (el) {
        el.focus();
        break;
      }
    }
    return false;
  }

  const wirelessLines = $derived.by(() => {
    const radio = (b: WifiBand) => `radio${BANDS.indexOf(b)}`;
    const lines = [`wireless.${radio(home.bands[0] ?? '2g')}.country='${country}'`];
    for (const b of home.bands) {
      lines.push(`wireless.home_${b}.ssid='${home.band_ssids?.[b] ?? home.ssid}'`);
      lines.push(`wireless.home_${b}.encryption='${b === '6g' ? 'sae' : home.encryption}'`);
    }
    return lines.join('\n');
  });
  const sideLines = $derived.by(() => {
    const lines: string[] = [];
    for (const [n, on] of [
      [guest, guestOn],
      [iot, iotOn],
    ] as const) {
      const id = n.network === 'guest' ? 'guest' : 'iot';
      if (!on && !existed[id]) continue;
      for (const b of n.bands) {
        lines.push(`wireless.${id}_${b}.ssid='${n.ssid}'`, `wireless.${id}_${b}.network='${id}'`);
        lines.push(on ? `wireless.${id}_${b}.isolate='1'` : `wireless.${id}_${b}.disabled='1'`);
      }
    }
    return lines.join('\n') || t('setup.wifi.advanced.none');
  });
</script>

{#snippet password(n: WizardWifiNetwork, key: string, label: string, meter: boolean)}
  <div class="key">
    <TextField
      id={fieldId(key)}
      {label}
      type={showKey ? 'text' : 'password'}
      mono
      autocomplete="new-password"
      autocapitalize="off"
      spellcheck="false"
      value={n.key ?? ''}
      oninput={(e) => {
        n.key = e.currentTarget.value;
        edited(key);
      }}
      strength={meter && n.key ? strength(n.key) : undefined}
      error={err(key)}
    >
      {#snippet end()}
        <button
          type="button"
          class="eye"
          aria-label={t('setup.wifi.key.show')}
          aria-pressed={showKey}
          onclick={() => (showKey = !showKey)}
        >
          <Icon name={showKey ? 'eye-off' : 'eye'} size={18} />
        </button>
      {/snippet}
    </TextField>
    <Button
      variant="ghost"
      size="sm"
      icon="refresh"
      class="gen"
      onclick={() => {
        n.key = generatePassword();
        edited(key);
      }}
    >
      {t('setup.wifi.key.generate')}
    </Button>
  </div>
{/snippet}

{#if !loaded}
  <Skeleton lines={6} announce />
{:else if !radios.length}
  <Banner tone="info" title={t('setup.wifi.none.title')}>{t('setup.wifi.none.text')}</Banner>
{:else}
  <div class="wifi" onfocusout={() => (showErrors = true)}>
    <div class="onoff">
      <Toggle
        label={t('setup.wifi.on.label')}
        description={!usable.length ? t('setup.wifi.on.blockedAll') : t('setup.wifi.on.text')}
        checked={homeOn && usable.length > 0}
        disabled={!usable.length}
        onchange={(e) => setHomeOn(e.currentTarget.checked)}
      />
    </div>
    {#if !homeOn || !usable.length}
      <Banner tone="info" title={t('setup.wifi.off.title')}>{t('setup.wifi.off.text')}</Banner>
    {:else}
      {#if blocked}
        <Banner tone="info" title={t('setup.wifi.wwan.title', { band: t(`setup.wifi.band.${blocked}`) })}>
          {t('setup.wifi.wwan.text', { band: t(`setup.wifi.band.${blocked}`) })}
        </Banner>
      {/if}
      {#if rejoin}
        <Banner tone="warning" title={t('setup.wifi.rejoin.title')}>
          {t('setup.wifi.rejoin.text', { ssid: was!.ssid })}
        </Banner>
      {/if}

      <div class="grid">
        <Card title={t('setup.wifi.main.title')} meta={t('setup.wifi.main.meta')}>
          <div class="stack">
            <div class="fields">
              <TextField
                id={fieldId('lan.ssid')}
                label={split
                  ? t('setup.wifi.ssid.band', { band: t(`setup.wifi.band.${home.bands[0] ?? '2g'}`) })
                  : t('setup.wifi.ssid.label')}
                icon="wifi"
                autocomplete="off"
                spellcheck="false"
                value={home.ssid}
                oninput={(e) => {
                  home.ssid = e.currentTarget.value;
                  edited('lan.ssid');
                }}
                hint={t('setup.wifi.ssid.hint')}
                error={err('lan.ssid')}
              />
              {@render password(home, 'lan.key', t('setup.wifi.key.label'), true)}
              <Select
                id={fieldId('lan.encryption')}
                label={t('setup.wifi.security.label')}
                options={[
                  ...SECURITY.map((s) => ({ value: s, label: t(`setup.wifi.security.${s}`) })),
                  ...(home.encryption === 'none'
                    ? [{ value: 'none', label: t('setup.wifi.security.none') }]
                    : []),
                ]}
                value={home.encryption}
                onchange={(e) => {
                  home.encryption = e.currentTarget.value as WifiEncryption;
                  edited('lan.encryption', 'lan.key');
                }}
                hint={t(`setup.wifi.security.${home.encryption}.hint`)}
                error={err('lan.encryption')}
              />
              <Select
                id={fieldId('country')}
                label={t('setup.wifi.country.label')}
                options={countryOptions}
                value={country}
                onchange={(e) => {
                  country = e.currentTarget.value;
                  edited('country');
                }}
                hint={t('setup.wifi.country.hint')}
                error={err('country')}
              />
            </div>

            <div class="bands">
              <Toggle
                label={t('setup.wifi.split.label', {
                  bands: radios.map((b) => t(`setup.wifi.band.${b}.num`)).join(', '),
                })}
                description={t('setup.wifi.split.text')}
                checked={!split}
                onchange={(e) => setSplit(!e.currentTarget.checked)}
              />
              <div role="group" aria-label={t('setup.wifi.bands.label', { ssid: home.ssid })} class="chips">
                {#each radios as b (b)}
                  <button
                    type="button"
                    class="chip"
                    aria-pressed={home.bands.includes(b) && b !== blocked}
                    disabled={b === blocked}
                    title={b === blocked ? t('setup.wifi.bands.wwan') : undefined}
                    onclick={() => toggleBand(b)}
                  >
                    {#if home.bands.includes(b) && b !== blocked}<Icon name="check" size={14} />{/if}
                    {t(`setup.wifi.band.${b}`)}
                    <span class="note">{t(`setup.wifi.band.${b}.note`)}</span>
                  </button>
                {/each}
              </div>
              {#if err('lan.bands')}
                <p class="error" role="alert">{err('lan.bands')}</p>
              {:else if home.bands.includes('6g') && home.encryption !== 'sae'}
                <p class="muted small">{t('setup.wifi.bands.sixWpa3')}</p>
              {/if}
              {#if split}
                <div class="fields">
                  {#each home.bands.slice(1) as b (b)}
                    <TextField
                      id={fieldId(`lan.band_ssids.${b}`)}
                      label={t('setup.wifi.ssid.band', { band: t(`setup.wifi.band.${b}`) })}
                      autocomplete="off"
                      spellcheck="false"
                      value={home.band_ssids?.[b] ?? ''}
                      oninput={(e) => {
                        home.band_ssids = { ...home.band_ssids, [b]: e.currentTarget.value };
                        edited(`lan.band_ssids.${b}`);
                      }}
                      error={err(`lan.band_ssids.${b}`)}
                    />
                  {/each}
                </div>
              {/if}
            </div>

            <div class="qr">
              <span class="qr-code">
                {#if qr}
                  <svg
                    viewBox="0 0 {qr.size} {qr.size}"
                    role="img"
                    aria-label={t('setup.wifi.qr.label', { ssid: home.ssid })}
                    shape-rendering="crispEdges"
                  >
                    <rect width={qr.size} height={qr.size} fill="#fff" />
                    <path d={qr.path} fill="#000" />
                  </svg>
                {:else}
                  <Icon name="qr" size={40} />
                {/if}
              </span>
              <span class="qr-text">
                <strong>{t('setup.wifi.qr.title')}</strong>
                <span class="muted small">
                  {qr ? t('setup.wifi.qr.text', { ssid: home.ssid }) : t('setup.wifi.qr.pending')}
                </span>
              </span>
            </div>
          </div>
        </Card>

        <div class="side">
          <div>
            <QuickToggle
              title={t('setup.wifi.guest.title')}
              subtitle={t('setup.wifi.guest.sub', {
                ssid: guest.ssid,
                bands: guest.bands.map((b) => t(`setup.wifi.band.${b}.num`)).join(' + '),
              })}
              icon="guest"
              tone="warning"
              checked={guestOn}
              onchange={(e) => {
                guestOn = e.currentTarget.checked;
                edited('guest.ssid', 'guest.key');
              }}
            />
            {#if guestOn}
              <div class="sub">
                <TextField
                  id={fieldId('guest.ssid')}
                  label={t('setup.wifi.guest.ssid')}
                  autocomplete="off"
                  spellcheck="false"
                  value={guest.ssid}
                  oninput={(e) => {
                    guest.ssid = e.currentTarget.value;
                    edited('guest.ssid');
                  }}
                  error={err('guest.ssid')}
                />
                {@render password(guest, 'guest.key', t('setup.wifi.guest.key'), false)}
                <div class="access">
                  <span class="muted">{t('setup.wifi.access')}</span>
                  <RoleTag role="guest" />
                  <span>{t('setup.wifi.guest.access')}</span>
                </div>
              </div>
            {/if}
          </div>

          <Card title={t('setup.wifi.iot.title')} meta={t('setup.wifi.iot.meta')}>
            {#snippet action()}
              <Button
                variant="secondary"
                size="sm"
                icon={iotOn ? 'close' : 'plus'}
                aria-pressed={iotOn}
                onclick={() => {
                  iotOn = !iotOn;
                  edited('iot.ssid', 'iot.key');
                }}
              >
                {iotOn ? t('setup.wifi.iot.remove') : t('setup.wifi.iot.add')}
              </Button>
            {/snippet}
            <div class="iot-row">
              <span class="ico iot"><Icon name="smart-home" size={22} /></span>
              <span class="iot-text">
                <strong>{iot.ssid || 'Orbo-IoT'}</strong>
                <span class="muted small">
                  {t('setup.wifi.iot.text', {
                    bands: iot.bands.map((b) => t(`setup.wifi.band.${b}.num`)).join(' + '),
                  })}
                </span>
              </span>
            </div>
            {#if iotOn}
              <div class="sub flat">
                <TextField
                  id={fieldId('iot.ssid')}
                  label={t('setup.wifi.iot.ssid')}
                  autocomplete="off"
                  spellcheck="false"
                  value={iot.ssid}
                  oninput={(e) => {
                    iot.ssid = e.currentTarget.value;
                    edited('iot.ssid');
                  }}
                  error={err('iot.ssid')}
                />
                {@render password(iot, 'iot.key', t('setup.wifi.iot.key'), false)}
              </div>
            {/if}
          </Card>
        </div>
      </div>

      <details class="adv">
        <summary>
          <Icon name="chevron-right" size={16} />{t('setup.wifi.advanced')}
          <span class="muted mono files">/etc/config/wireless</span>
        </summary>
        <div class="pres">
          <pre class="mono">{wirelessLines}</pre>
          <pre class="mono">{sideLines}</pre>
        </div>
      </details>
    {/if}
  </div>
{/if}

<style>
  .wifi {
    container-type: inline-size;
    display: flex;
    flex-direction: column;
    gap: 24px;
  }
  .grid {
    display: grid;
    grid-template-columns: minmax(0, 7fr) minmax(0, 5fr);
    gap: 16px;
    align-items: start;
  }
  .side {
    display: flex;
    flex-direction: column;
    gap: 16px;
    min-width: 0;
  }
  .stack {
    display: flex;
    flex-direction: column;
    gap: 16px;
    padding-top: 4px;
  }
  .fields {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 16px;
  }
  @container (max-width: 760px) {
    .grid {
      grid-template-columns: minmax(0, 1fr);
    }
  }
  @container (max-width: 460px) {
    .fields,
    .pres {
      grid-template-columns: minmax(0, 1fr);
    }
  }
  .key {
    display: flex;
    flex-direction: column;
    align-items: flex-start;
    gap: 4px;
    min-width: 0;
  }
  .key > :global(.field) {
    align-self: stretch;
  }
  .eye {
    width: 36px;
    height: 36px;
    margin-right: -6px;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
    border: 0;
    border-radius: var(--radius-md);
    background: transparent;
    color: var(--ink-muted);
    cursor: pointer;
  }
  .eye:hover {
    color: var(--ink);
    background: var(--surface-sunken);
  }
  .eye:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 1px;
  }
  .bands {
    display: flex;
    flex-direction: column;
    gap: 10px;
    padding-top: 8px;
    border-top: 1px solid var(--border);
  }
  .chips {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }
  .chip {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    height: 36px;
    padding: 0 14px;
    border-radius: var(--radius-pill);
    border: 1px solid var(--border-strong);
    background: var(--surface);
    font: inherit;
    font-size: 13px;
    font-weight: 600;
    color: var(--ink);
    cursor: pointer;
  }
  .chip[aria-pressed='true'] {
    border-color: var(--accent);
    background: var(--accent-tint);
    color: var(--accent-ink);
  }
  .chip:disabled {
    opacity: 0.5;
    cursor: not-allowed;
  }
  .chip:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  .note {
    font-weight: 400;
    color: var(--ink-muted);
  }
  .qr {
    display: flex;
    align-items: center;
    gap: 16px;
    padding: 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
  }
  .qr-code {
    width: 96px;
    height: 96px;
    flex-shrink: 0;
    box-sizing: border-box;
    border-radius: var(--radius-md);
    background: #fff;
    border: 1px solid var(--border);
    color: var(--ink-muted);
    display: flex;
    align-items: center;
    justify-content: center;
    overflow: hidden;
  }
  .qr-code svg {
    width: 100%;
    height: 100%;
    display: block;
  }
  .qr-text,
  .iot-text {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
    font-size: 14px;
  }
  .sub {
    display: flex;
    flex-direction: column;
    gap: 12px;
    margin-top: 8px;
    padding: 16px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
  }
  .sub.flat {
    margin-top: 16px;
    padding: 16px 0 0;
    border: 0;
    border-top: 1px solid var(--border);
    border-radius: 0;
  }
  .access {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 10px;
    font-size: 13px;
  }
  .iot-row {
    display: flex;
    align-items: center;
    gap: 12px;
  }
  .ico {
    width: 44px;
    height: 44px;
    border-radius: 12px;
    background: var(--surface-sunken);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .ico.iot {
    color: var(--role-iot);
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  .error {
    margin: 0;
    font-size: 12px;
    line-height: 16px;
    font-weight: 500;
    color: var(--danger);
  }
  p.small {
    margin: 0;
  }
  .mono {
    font-family: var(--font-mono);
  }
  .adv {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
  }
  .adv summary {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 10px;
    min-height: 44px;
    box-sizing: border-box;
    padding: 12px 16px;
    cursor: pointer;
    font-size: 13px;
    font-weight: 600;
    list-style: none;
  }
  .adv summary::-webkit-details-marker {
    display: none;
  }
  .adv[open] summary > :global(:first-child) {
    transform: rotate(90deg);
  }
  .adv summary:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
    border-radius: var(--radius-lg);
  }
  .files {
    font-weight: 400;
  }
  .pres {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 16px;
    padding: 0 16px 16px;
  }
  pre {
    margin: 0;
    padding: 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-size: 12px;
    line-height: 18px;
    color: var(--ink);
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }
  @media (max-width: 639.98px) {
    .chip,
    .eye {
      height: 44px;
    }
    .eye {
      width: 44px;
    }
    .key :global(.gen) {
      min-height: 44px;
    }
  }
</style>
