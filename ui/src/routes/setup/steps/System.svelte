<!--
  Step 7, system (#33, board W7): router name, time zone (searchable, detected from the browser when the
  router knows it), the opt-in daily update check (off by default, no telemetry) and the theme. The theme
  previews while this step is open; it is saved on the router (orbo.main.theme) when the setup is applied.
-->
<script lang="ts">
  import { onMount, tick, untrack } from 'svelte';
  import { backend, type TimeZone, type WizardPlan, type WizardSystem } from '$api';
  import { t } from '$i18n';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { applyTheme, getThemePreference } from '$lib/theme';
  import type { StepProps } from '../steps';
  import { HOSTNAME, issueMessage, systemIssues } from '../system/check';
  import ZonePicker from '../system/ZonePicker.svelte';
  import { browserZone, clockIn } from '../system/zones';

  let { draft, onChange, onValid, registerNext }: StepProps<WizardSystem> = $props();

  const THEMES = ['system', 'light', 'dark'] as const;
  const NTP = '0.openwrt.pool.ntp.org';

  // The draft only seeds the fields; from then on every edit is saved.
  // svelte-ignore state_referenced_locally
  let value: WizardSystem | undefined = $state(draft ? { ...draft } : undefined);
  let zones: TimeZone[] | undefined = $state();
  let base: WizardPlan | null = null;
  let server: { hostname?: string; zonename?: string } = $state({});
  let now = $state(Date.now());
  const detected = browserZone();
  const uid = $props.id();

  const known = $derived(!!zones && !!value && zones.some((z) => z.name === value!.zonename));
  const hostnameError = $derived.by(() => {
    if (!value) return undefined;
    if (server.hostname) return server.hostname;
    if (value.hostname === '') return t('setup.system.error.hostname.required');
    return HOSTNAME.test(value.hostname) ? undefined : t('setup.system.error.hostname.bad-value');
  });
  const tz = $derived(zones?.find((z) => z.name === value?.zonename)?.tz ?? 'UTC0');

  onMount(() => {
    void Promise.all([backend.wizard.timezones(), backend.wizard.defaults()]).then(([zr, dr]) => {
      zones = zr.ok ? zr.data : [];
      if (dr.ok) base = dr.data;
      if (!value) {
        const start: WizardSystem = dr.ok
          ? { ...dr.data.system }
          : { hostname: 'OpenWrt', zonename: 'UTC', update_check: false, theme: 'system' };
        if (detected && zones.some((z) => z.name === detected)) start.zonename = detected;
        value = start;
      }
    });
    const timer = setInterval(() => (now = Date.now()), 15_000);
    registerNext(next);
    return () => {
      clearInterval(timer);
      registerNext(null);
      applyTheme(getThemePreference());
    };
  });

  // untrack: saving the draft reads all of it (JSON), which must not make these effects depend on it.
  $effect(() => {
    const v = value && $state.snapshot(value);
    if (v) untrack(() => onChange(v));
  });
  $effect(() => {
    const ok = !!value && known && HOSTNAME.test(value.hostname);
    untrack(() => onValid(ok));
  });
  $effect(() => {
    if (value) applyTheme(value.theme);
  });

  function set<K extends keyof WizardSystem>(k: K, v: WizardSystem[K]) {
    if (!value) return;
    value[k] = v;
    if (k === 'hostname' || k === 'zonename') server = { ...server, [k]: undefined };
  }

  async function next(): Promise<boolean> {
    if (!value) return false;
    const issues = await systemIssues(base, $state.snapshot(value));
    if (!issues?.length) return true;
    const found: typeof server = {};
    for (const i of issues) {
      if (i.field === 'system.zonename') found.zonename ??= issueMessage(i);
      else found.hostname ??= issueMessage(i);
    }
    server = found;
    await tick();
    const field = found.hostname
      ? document.getElementById(`${uid}-host`)
      : document.querySelector<HTMLInputElement>(`#${CSS.escape(`${uid}-zone`)} input`);
    field?.focus();
    return false;
  }

  function onThemeKey(e: KeyboardEvent) {
    const i = THEMES.indexOf(value!.theme);
    const by =
      e.key === 'ArrowRight' || e.key === 'ArrowDown'
        ? 1
        : e.key === 'ArrowLeft' || e.key === 'ArrowUp'
          ? -1
          : 0;
    if (!by) return;
    e.preventDefault();
    const n = THEMES[(i + by + THEMES.length) % THEMES.length]!;
    set('theme', n);
    void tick().then(() => document.getElementById(`${uid}-theme-${n}`)?.focus());
  }
</script>

{#if !value || !zones}
  <Skeleton lines={5} announce />
{:else}
  <div class="system">
    <div class="grid">
      <Card title={t('setup.system.name.title')} class="name">
        <div class="stack">
          <TextField
            id="{uid}-host"
            label={t('setup.system.hostname.label')}
            mono
            autocomplete="off"
            autocapitalize="off"
            spellcheck="false"
            maxlength={63}
            value={value.hostname}
            oninput={(e) => set('hostname', e.currentTarget.value.trim())}
            hint={t('setup.system.hostname.hint')}
            error={hostnameError}
          />
          <div class="zone" id="{uid}-zone">
            <ZonePicker
              label={t('setup.system.zone.label')}
              {zones}
              value={value.zonename}
              onPick={(n) => set('zonename', n)}
              error={server.zonename ?? (known ? undefined : t('setup.system.error.zonename.not-found'))}
            />
            {#if detected && value.zonename === detected}
              <span class="detected"><Icon name="check" size={14} />{t('setup.system.zone.detected')}</span>
            {/if}
          </div>
          <div class="clock">
            <span class="clock-ico"><Icon name="logs" size={22} /></span>
            <span class="clock-text">
              <span class="muted small">{t('setup.system.clock.label')}</span>
              <strong class="num">{clockIn(value.zonename, now)}</strong>
            </span>
            <span class="muted small ntp">
              {t('setup.system.clock.ntp')}<br /><span class="mono">{NTP}</span>
            </span>
          </div>
        </div>
      </Card>

      <div class="side">
        <Card title={t('setup.system.updates.title')}>
          <Toggle
            label={t('setup.system.updates.label')}
            description={t('setup.system.updates.text')}
            checked={value.update_check}
            onchange={(e) => set('update_check', e.currentTarget.checked)}
          />
          <div class="privacy muted">
            <Icon name="firewall" size={16} />
            <span>{t('setup.system.updates.privacy')}</span>
          </div>
        </Card>

        <Card title={t('setup.system.theme.title')} meta={t('setup.system.theme.meta')}>
          <div class="theme-row">
            <span class="theme-text">
              <span id="{uid}-theme">{t('setup.system.theme.label')}</span>
              <span class="muted small">{t('setup.system.theme.text')}</span>
            </span>
            <div
              role="radiogroup"
              aria-labelledby="{uid}-theme"
              class="seg"
              tabindex="-1"
              onkeydown={onThemeKey}
            >
              {#each THEMES as th (th)}
                <button
                  type="button"
                  role="radio"
                  id="{uid}-theme-{th}"
                  aria-checked={value.theme === th}
                  tabindex={value.theme === th ? 0 : -1}
                  onclick={() => set('theme', th)}
                >
                  {t(`setup.system.theme.${th}`)}
                </button>
              {/each}
            </div>
          </div>
        </Card>
      </div>
    </div>

    <details class="adv" open>
      <summary>
        <Icon name="chevron-right" size={16} />{t('setup.system.advanced')}
        <span class="muted mono files">/etc/config/system · /etc/config/orbo</span>
      </summary>
      <div class="pres">
        <pre class="mono">system.@system[0].hostname='{value.hostname}'
system.@system[0].zonename='{value.zonename}'
system.@system[0].timezone='{tz}'
system.ntp.enabled='1'</pre>
        <pre class="mono">orbo.main.update_check='{value.update_check ? 1 : 0}'
orbo.main.update_url='https://downloads.openwrt.org'
orbo.main.theme='{value.theme}'</pre>
      </div>
    </details>
  </div>
{/if}

<style>
  .system {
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
  @container (max-width: 760px) {
    .grid {
      grid-template-columns: minmax(0, 1fr);
    }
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
    gap: 20px;
    padding-top: 4px;
  }
  .zone {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .detected {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    font-size: 12px;
    font-weight: 600;
    color: var(--success);
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 12px;
    line-height: 16px;
  }
  .mono {
    font-family: var(--font-mono);
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .clock {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 14px;
    padding: 14px 16px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
  }
  .clock-ico {
    width: 44px;
    height: 44px;
    flex-shrink: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    border-radius: 12px;
    background: var(--surface);
  }
  .clock-text {
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .clock-text strong {
    font-size: 17px;
    line-height: 24px;
  }
  .ntp {
    margin-left: auto;
    text-align: right;
  }
  .privacy {
    display: flex;
    align-items: center;
    gap: 8px;
    margin-top: 12px;
    padding-top: 12px;
    border-top: 1px solid var(--border);
    font-size: 13px;
  }
  .theme-row {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 12px;
  }
  .theme-text {
    flex: 1;
    min-width: 140px;
    display: flex;
    flex-direction: column;
    gap: 2px;
    font-size: 13px;
    line-height: 18px;
  }
  .seg {
    display: inline-flex;
    padding: 3px;
    gap: 2px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .seg button {
    height: 36px;
    padding: 0 16px;
    border: 0;
    border-radius: calc(var(--radius-md) - 2px);
    background: transparent;
    font: inherit;
    font-size: 13px;
    font-weight: 600;
    color: var(--ink-muted);
    cursor: pointer;
  }
  .seg button[aria-checked='true'] {
    background: var(--surface);
    color: var(--ink);
    box-shadow: var(--shadow-1);
  }
  .seg button:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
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
    overflow-wrap: anywhere;
  }
  .pres {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 16px;
    padding: 0 16px 16px;
  }
  @container (max-width: 760px) {
    .pres {
      grid-template-columns: minmax(0, 1fr);
    }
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
  @media (pointer: coarse) {
    .seg button {
      height: 44px;
      min-width: 44px;
    }
    .adv summary {
      min-height: 44px;
    }
  }
</style>
