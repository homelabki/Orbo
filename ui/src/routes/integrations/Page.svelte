<!--
  @component
  Settings › Integrations (#258): Home Assistant over MQTT discovery (`orbo.homeassistant`). The router
  publishes to the user's broker (cron once or twice a minute, at once on Internet up/down and new
  devices); Home Assistant finds the router and its entities by itself. Commands (Wi-Fi, guest Wi-Fi,
  pause, restart) are opt-in and go through safe apply. The MQTT client is an optional package
  (`mqtt`, or `mqtt_tls` for TLS), installed here with the storage check (#210). The password and CA
  are write-only. A second card explains the alternative: Home Assistant's own OpenWrt (ubus)
  integration with a dedicated read-only account (#257).
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, type ApiError, type HomeAssistantStatus } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Segmented from '$lib/components/Segmented.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { href } from '$lib/router.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import { features } from '$lib/states/features.svelte';
  import InstallCard from '$lib/states/InstallCard.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { describeError } from '$lib/states/describe';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import { clientNeeded, formErrors, formFrom, haState, portFor, toInput, type HaForm } from './model';

  const st = resource(() => backend.homeassistant.status(), { poll: 30_000 });

  let form = $state<HaForm | null>(null);
  let dirty = $state(false);
  let showAdvanced = $state(false);

  // The form follows the router until it is edited.
  $effect(() => {
    const s = st.data;
    untrack(() => {
      if (s && (!form || !dirty)) form = formFrom(s);
    });
  });

  // An install (InstallCard) refreshes the feature list; read the client again then.
  let seenList: unknown;
  $effect(() => {
    void features.ensure();
    const l = features.list;
    untrack(() => {
      if (seenList && l !== seenList) void st.reload();
      seenList = l;
    });
  });

  const errors = $derived(form ? formErrors(form) : {});
  const valid = $derived(Object.keys(errors).length === 0);
  const need = $derived(form && st.data ? clientNeeded(form.tls, st.data.client) : null);
  const ha = $derived(st.data ? haState(st.data) : null);
  // Right after turning it on the first publish is a few seconds away: look again sooner than the poll.
  $effect(() => {
    if (ha?.kind !== 'waiting') return;
    const id = setTimeout(() => void st.reload(), 4000);
    return () => clearTimeout(id);
  });

  function edit(patch: Partial<HaForm>) {
    if (!form) return;
    form = { ...form, ...patch };
    dirty = true;
  }

  function setTls(on: boolean) {
    if (form) edit({ tls: on, port: portFor(on, form.port) });
  }

  const fieldError = (k: string) => (errors[k] ? t(`integrations.ha.error.${errors[k]}`) : undefined);

  function failText(e: ApiError): string {
    const f = Object.entries(e.fields ?? {})[0];
    if (f) return t(`integrations.ha.error.${f[1]}`);
    return describeError(e).reason;
  }

  /* ── test, save, forget ────────────────────────────────────────────── */

  let testing = $state(false);
  let tested = $state<{ ok: boolean; text: string } | null>(null);

  async function test() {
    if (!form || !valid) return;
    testing = true;
    tested = null;
    const r = await backend.homeassistant.test(toInput(form));
    testing = false;
    if (!r.ok) {
      tested = { ok: false, text: failText(r.error) };
      return;
    }
    tested = r.data.ok
      ? { ok: true, text: t('integrations.ha.test.ok') }
      : {
          ok: false,
          text: `${t(`integrations.ha.fail.${r.data.error ?? 'unknown'}`)}${r.data.message ? ` (${r.data.message})` : ''}`,
        };
  }

  let saving = $state(false);
  let saveError = $state<string | null>(null);

  async function save(patch?: Partial<HaForm>) {
    if (!form) return;
    const f = { ...form, ...(patch ?? {}) };
    if (Object.keys(formErrors(f)).length) return;
    saving = true;
    saveError = null;
    const r = await backend.homeassistant.configure(toInput(f));
    saving = false;
    if (r.ok) {
      st.data = r.data as HomeAssistantStatus;
      dirty = false;
      form = formFrom(r.data);
      toast({
        tone: 'success',
        title: t(r.data.settings.enabled ? 'integrations.ha.saved' : 'integrations.ha.savedOff'),
      });
    } else {
      saveError = failText(r.error);
    }
  }

  let forgetOpen = $state(false);
  let forgetting = $state(false);

  async function forget() {
    forgetting = true;
    const r = await backend.homeassistant.configure({ enabled: false, forget: true });
    forgetting = false;
    forgetOpen = false;
    if (r.ok) {
      st.data = r.data;
      dirty = false;
      form = formFrom(r.data);
      toast({ tone: 'success', title: t('integrations.ha.forgotten') });
    } else toast({ tone: 'danger', title: t('integrations.ha.saveFailed'), body: failText(r.error) });
  }

  const intervalOptions = [
    { value: '60' as const, label: t('integrations.ha.interval.60') },
    { value: '30' as const, label: t('integrations.ha.interval.30') },
  ];
  const trackerOptions = (['named', 'all', 'none'] as const).map((v) => ({
    value: v,
    label: t(`integrations.ha.trackers.${v}`),
  }));
  const time = (s: number) =>
    new Date(s * 1000).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
</script>

<h2 class="title">{t('integrations.title')}</h2>

{#if st.status === 'loading' && !st.data}
  <LoadingSkeleton shape="card" what={t('integrations.what')} />
{:else if !st.data || !form}
  {#if st.error}
    <ErrorBanner
      error={st.error}
      what={t('integrations.what')}
      reassure
      at={st.failedAt}
      retrying={st.refreshing}
      onRetry={st.reload}
    />
  {/if}
{:else}
  <div class="stack" id="home-assistant">
    <Card title={t('integrations.ha.title')}>
      {#snippet action()}
        {#if ha?.kind === 'ok'}
          <Badge tone="success">{t('integrations.ha.badge.ok')}</Badge>
        {:else if ha?.kind === 'error'}
          <Badge tone="danger">{t('integrations.ha.badge.error')}</Badge>
        {:else if ha?.kind === 'waiting'}
          <Badge tone="info">{t('integrations.ha.badge.waiting')}</Badge>
        {:else}
          <Badge tone="neutral">{t('integrations.ha.badge.off')}</Badge>
        {/if}
      {/snippet}
      <p class="muted intro">{t('integrations.ha.intro')}</p>

      {#if ha?.kind === 'ok'}
        <p class="small" data-testid="ha-state">
          {t('integrations.ha.state.ok', { time: time(ha.at) })}
          {#if st.data.settings.commands}
            · {t(
              st.data.listening ? 'integrations.ha.state.listening' : 'integrations.ha.state.notListening',
            )}
          {/if}
        </p>
      {:else if ha?.kind === 'error'}
        <Banner tone="danger" title={t('integrations.ha.ha.error', { time: time(ha.at) })}>
          {t(`integrations.ha.fail.${ha.error}`)}{ha.message ? ` (${ha.message})` : ''}
        </Banner>
      {:else if ha?.kind === 'waiting'}
        <p class="small muted" data-testid="ha-state">{t('integrations.ha.state.waiting')}</p>
      {/if}

      {#if !st.data.client}
        <InstallCard
          feature={form.tls ? 'mqtt_tls' : 'mqtt'}
          learnMore="https://mosquitto.org/man/mosquitto_pub-1.html"
        />
      {:else}
        <form
          class="form"
          novalidate
          onsubmit={(e) => {
            e.preventDefault();
            void save();
          }}
        >
          <Toggle
            label={t('integrations.ha.enabled')}
            description={t('integrations.ha.enabledText')}
            checked={form.enabled}
            onchange={(e) => edit({ enabled: e.currentTarget.checked })}
          />
          <div class="row2">
            <TextField
              label={t('integrations.ha.host')}
              value={form.host}
              placeholder="homeassistant.lan"
              autocomplete="off"
              spellcheck={false}
              error={fieldError('host')}
              hint={t('integrations.ha.hostHint')}
              oninput={(e) => edit({ host: e.currentTarget.value })}
            />
            <TextField
              label={t('integrations.ha.port')}
              value={form.port}
              inputmode="numeric"
              error={fieldError('port')}
              oninput={(e) => edit({ port: e.currentTarget.value })}
            />
          </div>
          <div class="row2">
            <TextField
              label={t('integrations.ha.username')}
              value={form.username}
              autocomplete="off"
              spellcheck={false}
              error={fieldError('username')}
              oninput={(e) => edit({ username: e.currentTarget.value })}
            />
            <TextField
              label={t('integrations.ha.password')}
              type="password"
              value={form.password}
              autocomplete="new-password"
              placeholder={st.data.password_set ? t('integrations.ha.passwordKept') : ''}
              error={fieldError('password')}
              oninput={(e) => edit({ password: e.currentTarget.value })}
            />
          </div>
          <Toggle
            label={t('integrations.ha.tls')}
            description={t('integrations.ha.tlsText')}
            checked={form.tls}
            onchange={(e) => setTls(e.currentTarget.checked)}
          />
          {#if form.tls}
            {#if need === 'mqtt_tls'}
              <InstallCard feature="mqtt_tls" learnMore={null} />
            {/if}
            <Toggle
              label={t('integrations.ha.checkName')}
              description={t('integrations.ha.checkNameText')}
              checked={form.checkName}
              onchange={(e) => edit({ checkName: e.currentTarget.checked })}
            />
            <label class="field">
              <span class="label">{t('integrations.ha.ca')}</span>
              <textarea
                rows="4"
                spellcheck="false"
                placeholder={st.data.ca_set ? t('integrations.ha.caKept') : '-----BEGIN CERTIFICATE-----'}
                value={form.ca}
                aria-invalid={errors.ca ? 'true' : undefined}
                oninput={(e) => edit({ ca: e.currentTarget.value, caTouched: true })}></textarea>
              <span class="small muted">{fieldError('ca') ?? t('integrations.ha.caHint')}</span>
              {#if st.data.ca_set}
                <span>
                  <Button
                    size="sm"
                    variant="ghost"
                    type="button"
                    onclick={() => edit({ ca: '', caTouched: true })}
                  >
                    {t('integrations.ha.caRemove')}
                  </Button>
                </span>
              {/if}
            </label>
          {/if}

          <Select
            label={t('integrations.ha.trackers')}
            options={trackerOptions}
            value={form.trackers}
            hint={t('integrations.ha.trackersHint')}
            onchange={(e) => edit({ trackers: e.currentTarget.value as HaForm['trackers'] })}
          />
          <div class="field">
            <span class="label">{t('integrations.ha.interval')}</span>
            <Segmented
              label={t('integrations.ha.interval')}
              options={intervalOptions}
              value={String(form.interval) as '30' | '60'}
              onchange={(v) => edit({ interval: v === '30' ? 30 : 60 })}
            />
          </div>
          <Toggle
            label={t('integrations.ha.commands')}
            description={t('integrations.ha.commandsText')}
            checked={form.commands}
            onchange={(e) => edit({ commands: e.currentTarget.checked })}
          />

          <div>
            <Button size="sm" variant="ghost" type="button" onclick={() => (showAdvanced = !showAdvanced)}>
              {t(showAdvanced ? 'integrations.ha.lessOptions' : 'integrations.ha.moreOptions')}
            </Button>
          </div>
          {#if showAdvanced}
            <TextField
              label={t('integrations.ha.prefix')}
              value={form.prefix}
              hint={t('integrations.ha.prefixHint')}
              error={fieldError('prefix')}
              oninput={(e) => edit({ prefix: e.currentTarget.value })}
            />
            {#if st.data.topics}
              <p class="small muted mono" data-testid="ha-topics">
                {st.data.topics.discovery}<br />{st.data.topics.state}
              </p>
            {/if}
          {/if}

          {#if tested}
            <p class={tested.ok ? 'small ok' : 'small error'} role="status" data-testid="ha-test">
              {tested.text}
            </p>
          {/if}
          {#if saveError}<p class="small error" role="alert">{saveError}</p>{/if}

          <div class="actions">
            {#if st.data.settings.node_id && (st.data.settings.enabled || st.data.last)}
              <Button variant="danger-quiet" type="button" onclick={() => (forgetOpen = true)}>
                {t('integrations.ha.forget')}
              </Button>
            {/if}
            <span class="spacer"></span>
            <Button
              type="button"
              disabled={testing || !valid || !form.host.trim() || !!need}
              onclick={() => void test()}
            >
              {testing ? t('integrations.ha.testing') : t('integrations.ha.test')}
            </Button>
            <Button
              variant="primary"
              type="submit"
              disabled={saving || !valid || !dirty || (form.enabled && !!need)}
            >
              {t('integrations.ha.save')}
            </Button>
          </div>
        </form>
      {/if}
    </Card>

    <Card title={t('integrations.ubus.title')}>
      <p class="muted intro">{t('integrations.ubus.text')}</p>
      <ol class="steps small">
        <li>
          {t('integrations.ubus.step1')}
          <a href={href('settings')}>{t('integrations.ubus.accounts')}</a>
        </li>
        <li>{t('integrations.ubus.step2')}</li>
        <li>{t('integrations.ubus.step3')}</li>
      </ol>
      <pre class="mono small code">device_tracker:
  - platform: ubus
    host: {location.hostname}:8888
    username: homeassistant
    password: !secret orbo_password</pre>
    </Card>
  </div>
{/if}

<Modal
  open={forgetOpen}
  title={t('integrations.ha.forgetTitle')}
  description={t('integrations.ha.forgetText')}
  tone="danger"
  onClose={() => (forgetOpen = false)}
  busy={forgetting}
>
  {#snippet footer()}
    <Button variant="ghost" onclick={() => (forgetOpen = false)}>{t('settings.cancel')}</Button>
    <Button variant="danger" disabled={forgetting} onclick={() => void forget()}>
      {t('integrations.ha.forget')}
    </Button>
  {/snippet}
</Modal>

<style>
  .title {
    margin: 0 0 16px;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .stack {
    display: flex;
    flex-direction: column;
    gap: 16px;
    max-width: 760px;
  }
  .intro {
    margin: 0 0 12px;
  }
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
    margin-top: 8px;
  }
  .row2 {
    display: grid;
    grid-template-columns: minmax(0, 2fr) minmax(0, 1fr);
    gap: 12px;
  }
  @media (max-width: 560px) {
    .row2 {
      grid-template-columns: minmax(0, 1fr);
    }
  }
  .field {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .label {
    font-size: 13px;
    font-weight: 600;
  }
  textarea {
    font-family: var(--font-mono);
    font-size: 12px;
    line-height: 18px;
    padding: 10px 12px;
    color: var(--ink);
    background: var(--surface);
    border: 1px solid var(--border-strong);
    border-radius: var(--radius-md);
    resize: vertical;
  }
  textarea:focus-visible {
    outline: 2px solid var(--focus-ring);
    outline-offset: 1px;
  }
  textarea[aria-invalid='true'] {
    border-color: var(--danger);
  }
  .actions {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
  }
  .spacer {
    flex: 1;
  }
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
    line-height: 18px;
    margin: 0;
  }
  .mono {
    font-family: var(--font-mono);
  }
  .ok {
    color: var(--success);
  }
  .error {
    color: var(--danger);
  }
  .steps {
    margin: 0 0 12px;
    padding-left: 20px;
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  .code {
    margin: 0;
    padding: 10px 12px;
    background: var(--surface-sunken, var(--surface));
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    overflow-x: auto;
  }
</style>
