<!--
  @component
  Notifications (#253): where the router sends alerts (ntfy, Telegram, e-mail through msmtp, the
  optional feature `email`), which events, quiet hours and the hourly limit, "Send a test" per
  channel (`orbo.notify`). Saved at once (not network-affecting). Secrets (ntfy topic and token,
  Telegram token, e-mail password) are never read back: their fields start empty and say "Saved".
  The browser never contacts these services; the router does, only for channels set up here.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, type ApiError, type NotifyChannelId, type NotifySettings } from '$api';
  import { lang, t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import FeatureGate from '$lib/states/FeatureGate.svelte';
  import { describeError } from '$lib/states/describe';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import WeeklyCard from './WeeklyCard.svelte';
  import {
    EVENTS,
    RATE_CHOICES,
    STORAGE_CHOICES,
    changesOf,
    fieldError,
    formOf,
    hasChanges,
    outcomeText,
    secretSet,
    testOutcome,
    type NotifyForm,
    type SecretKey,
  } from './model';

  const settings = resource(() => backend.notify.get());

  let form = $state<NotifyForm | null>(null);
  let seen: NotifySettings | null = null;
  $effect(() => {
    const s = settings.data;
    untrack(() => {
      if (s && s !== seen && (!form || !dirty)) form = formOf(s);
      seen = s ?? null;
    });
  });

  const changes = $derived(settings.data && form ? changesOf(settings.data, form, lang()) : {});
  const dirty = $derived(hasChanges(changes));
  let saving = $state(false);
  let saveError = $state<ApiError | null>(null);
  let testing = $state<NotifyChannelId | null>(null);

  async function save(quiet = false): Promise<boolean> {
    if (!form || !settings.data) return false;
    if (!dirty) return true;
    saving = true;
    const r = await backend.notify.set(changes);
    saving = false;
    if (!r.ok) {
      saveError = r.error;
      toast({
        tone: 'danger',
        title: t('notify.saveFailed'),
        body: r.error.kind === 'invalid' ? t('notify.saveFailedFields') : describeError(r.error).reason,
      });
      return false;
    }
    saveError = null;
    settings.data = r.data;
    form = formOf(r.data);
    if (!quiet) toast({ tone: 'success', title: t('notify.saved') });
    return true;
  }

  function discard() {
    if (settings.data) form = formOf(settings.data);
    saveError = null;
  }

  async function sendTest(ch: NotifyChannelId) {
    testing = ch;
    if (!(await save(true))) {
      testing = null;
      return;
    }
    const r = await backend.notify.test(ch);
    testing = null;
    void settings.reload();
    if (r.ok) {
      toast({ tone: 'success', title: t('notify.test.sent'), body: t(`notify.test.sentBody.${ch}`) });
      return;
    }
    const why = testOutcome(r.error);
    toast({
      tone: 'danger',
      title: t('notify.test.failed'),
      body:
        why === 'setup'
          ? t('notify.test.setup')
          : why === 'package'
            ? t('notify.email.missing')
            : why
              ? outcomeText(why, ch)
              : describeError(r.error).reason,
    });
  }

  function clearSecret(key: SecretKey) {
    if (form) form.clear = { ...form.clear, [key]: true };
  }

  const err = (path: string) => fieldError(saveError, path);
  const secretHint = (key: SecretKey) =>
    settings.data && form && secretSet(settings.data, form, key) ? t('notify.secret.saved') : undefined;

  const rateOptions = RATE_CHOICES.map((n) => ({
    value: String(n),
    label: t(n === 1 ? 'notify.rate.one' : 'notify.rate.n', { n }),
  }));
  const storageOptions = STORAGE_CHOICES.map((n) => ({ value: String(n), label: `${n} %` }));
  const securityOptions = [
    { value: 'starttls', label: t('notify.email.starttls') },
    { value: 'tls', label: t('notify.email.tls') },
    { value: 'none', label: t('notify.email.none') },
  ];

  const last = $derived(settings.data?.last);
  const lastAt = $derived(
    last ? new Date(last.at * 1000).toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' }) : '',
  );
  const anyChannel = $derived(!!form && (form.ntfy.enabled || form.telegram.enabled || form.email.enabled));
</script>

<h2 class="title">{t('notify.head')}</h2>

{#if settings.status === 'loading' && !settings.data}
  <LoadingSkeleton shape="grid" count={3} what={t('notify.what')} />
{:else if !settings.data || !form}
  {#if settings.error}
    <ErrorBanner
      error={settings.error}
      what={t('notify.what')}
      at={settings.failedAt}
      retrying={settings.refreshing}
      onRetry={settings.reload}
    />
  {/if}
{:else}
  {const s = $derived(settings.data)}
  <div class="grid">
    <div class="col">
      <Card title={t('notify.main.title')}>
        <Toggle
          size="lg"
          label={t('notify.main.label')}
          description={t('notify.main.text')}
          bind:checked={form.enabled}
        />
        {#if form.enabled && !anyChannel}
          <p class="note warn">{t('notify.main.noChannel')}</p>
        {/if}
        <p class="muted small" data-testid="notify-status">
          {#if s.queued}
            {t(s.queued === 1 ? 'notify.queued.one' : 'notify.queued.n', { n: s.queued })}
          {:else if last}
            {t(
              last.test ? 'notify.last.test' : last.ok === false ? 'notify.last.failed' : 'notify.last.sent',
              {
                date: lastAt,
              },
            )}
          {:else}
            {t('notify.last.never')}
          {/if}
        </p>
        <p class="note">{t('notify.privacy')}</p>
      </Card>

      <Card title={t('notify.ntfy.title')}>
        <p class="muted small">{t('notify.ntfy.text')}</p>
        <Toggle label={t('notify.ntfy.use')} bind:checked={form.ntfy.enabled} />
        <TextField
          label={t('notify.ntfy.topic')}
          mono
          autocomplete="off"
          spellcheck={false}
          bind:value={form.ntfy.topic}
          placeholder={secretHint('ntfy.topic') ?? 'orbo-…'}
          hint={secretHint('ntfy.topic') ? t('notify.secret.replace') : t('notify.ntfy.topicHint')}
          error={err('channels.ntfy.topic')}
        />
        <TextField
          label={t('notify.ntfy.server')}
          mono
          bind:value={form.ntfy.server}
          hint={t('notify.ntfy.serverHint')}
          error={err('channels.ntfy.server')}
        />
        <div class="secret">
          <TextField
            label={t('notify.ntfy.token')}
            type="password"
            mono
            autocomplete="off"
            bind:value={form.ntfy.token}
            placeholder={secretHint('ntfy.token')}
            hint={t('notify.ntfy.tokenHint')}
            error={err('channels.ntfy.token')}
          />
          {#if secretSet(s, form, 'ntfy.token')}
            <Button variant="ghost" size="sm" onclick={() => clearSecret('ntfy.token')}>
              {t('notify.secret.remove')}
            </Button>
          {/if}
        </div>
        {@render testRow('ntfy', s.channels.ntfy.ready || !!form.ntfy.topic)}
      </Card>

      <Card title={t('notify.telegram.title')}>
        <p class="muted small">{t('notify.telegram.text')}</p>
        <Toggle label={t('notify.telegram.use')} bind:checked={form.telegram.enabled} />
        <TextField
          label={t('notify.telegram.token')}
          type="password"
          mono
          autocomplete="off"
          bind:value={form.telegram.token}
          placeholder={secretHint('telegram.token') ?? '123456789:AA…'}
          hint={secretHint('telegram.token') ? t('notify.secret.replace') : t('notify.telegram.tokenHint')}
          error={err('channels.telegram.token')}
        />
        <TextField
          label={t('notify.telegram.chat')}
          mono
          bind:value={form.telegram.chat_id}
          hint={t('notify.telegram.chatHint')}
          error={err('channels.telegram.chat_id')}
        />
        {@render testRow(
          'telegram',
          s.channels.telegram.ready || (!!form.telegram.token && !!form.telegram.chat_id),
        )}
      </Card>

      <Card title={t('notify.email.title')}>
        <FeatureGate feature="email" learnMore="https://marlam.de/msmtp/">
          <p class="muted small">{t('notify.email.text')}</p>
          <Toggle label={t('notify.email.use')} bind:checked={form.email.enabled} />
          <div class="pair">
            <TextField
              label={t('notify.email.host')}
              mono
              bind:value={form.email.host}
              placeholder="smtp.example.com"
              error={err('channels.email.host')}
            />
            <TextField
              class="port"
              label={t('notify.email.port')}
              inputmode="numeric"
              bind:value={form.email.port}
              error={err('channels.email.port')}
            />
          </div>
          <Select
            label={t('notify.email.security')}
            options={securityOptions}
            bind:value={form.email.security}
          />
          <TextField
            label={t('notify.email.user')}
            autocomplete="off"
            bind:value={form.email.user}
            hint={t('notify.email.userHint')}
            error={err('channels.email.user')}
          />
          <div class="secret">
            <TextField
              label={t('notify.email.password')}
              type="password"
              autocomplete="new-password"
              bind:value={form.email.password}
              placeholder={secretHint('email.password')}
              hint={t('notify.email.passwordHint')}
              error={err('channels.email.password')}
            />
            {#if secretSet(s, form, 'email.password')}
              <Button variant="ghost" size="sm" onclick={() => clearSecret('email.password')}>
                {t('notify.secret.remove')}
              </Button>
            {/if}
          </div>
          <TextField
            label={t('notify.email.from')}
            type="email"
            bind:value={form.email.from}
            error={err('channels.email.from')}
          />
          <TextField
            label={t('notify.email.to')}
            bind:value={form.email.to}
            hint={t('notify.email.toHint')}
            error={err('channels.email.to') ?? err('channels.email.enabled')}
          />
          {@render testRow(
            'email',
            s.channels.email.ready || (!!form.email.host && !!form.email.from && !!form.email.to),
          )}
        </FeatureGate>
      </Card>
    </div>

    <div class="col">
      <Card title={t('notify.events.title')}>
        {#each EVENTS as e (e)}
          <div class="row">
            <Toggle
              label={t(`notify.event.${e}`)}
              description={t(`notify.event.${e}.text`)}
              bind:checked={form.events[e]}
            />
          </div>
          {#if e === 'storage' && form.events.storage}
            <div class="row sub">
              <Select
                label={t('notify.storage.label')}
                options={storageOptions}
                bind:value={form.storage_pct}
                error={err('storage_pct')}
              />
            </div>
          {/if}
        {/each}
      </Card>

      <WeeklyCard
        bind:weekly={form.weekly}
        quiet={form.quiet}
        updates={form.events.update}
        settings={s}
        {err}
        busy={saving || testing !== null}
        save={() => save(true)}
        onSent={() => void settings.reload()}
      />

      <Card title={t('notify.quiet.title')}>
        <Toggle
          label={t('notify.quiet.label')}
          description={t('notify.quiet.text')}
          bind:checked={form.quiet.enabled}
        />
        {#if form.quiet.enabled}
          <div class="pair">
            <TextField
              label={t('notify.quiet.start')}
              type="time"
              bind:value={form.quiet.start}
              error={err('quiet.start')}
            />
            <TextField
              label={t('notify.quiet.end')}
              type="time"
              bind:value={form.quiet.end}
              error={err('quiet.end')}
            />
          </div>
        {/if}
        <Select
          label={t('notify.rate.label')}
          hint={t('notify.rate.text')}
          options={rateOptions}
          bind:value={form.rate_limit}
          error={err('rate_limit')}
        />
      </Card>
    </div>
  </div>

  <div class="bar">
    <Button variant="ghost" disabled={!dirty || saving} onclick={discard}>{t('notify.discard')}</Button>
    <Button variant="primary" disabled={!dirty || saving} onclick={() => void save()}>
      {t('notify.save')}
    </Button>
  </div>
{/if}

{#snippet testRow(ch: NotifyChannelId, can: boolean)}
  {const o = $derived(last?.channels?.[ch])}
  <div class="testrow">
    <Button icon="bell" disabled={!can || testing !== null || saving} onclick={() => void sendTest(ch)}>
      {testing === ch ? t('notify.test.sending') : t('notify.test.button')}
    </Button>
    {#if o}
      <Badge tone={o === 'ok' ? 'success' : 'danger'} dot>{outcomeText(o, ch)}</Badge>
    {/if}
  </div>
{/snippet}

<style>
  .title {
    margin: 0;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(12, minmax(0, 1fr));
    gap: 16px;
    align-items: start;
  }
  .col {
    grid-column: span 12;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
  @container page (min-width: 1000px) {
    .col {
      grid-column: span 6;
    }
  }
  .col :global(.card > *:not(:first-child)) {
    margin-top: 12px;
  }
  .row {
    padding: 8px 0;
    border-bottom: 1px solid var(--border);
  }
  .row.sub {
    padding-left: 24px;
  }
  .row:last-of-type {
    border-bottom: 0;
  }
  .pair {
    display: grid;
    grid-template-columns: minmax(0, 1fr) 120px;
    gap: 12px;
  }
  .secret {
    display: flex;
    align-items: flex-end;
    gap: 8px;
  }
  .secret > :global(:first-child) {
    flex: 1;
    min-width: 0;
  }
  .testrow {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 10px;
  }
  .note {
    margin: 0;
    padding: 12px;
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
    font-size: 13px;
    line-height: 18px;
  }
  .note.warn {
    background: var(--warning-tint);
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  .bar {
    position: sticky;
    bottom: 0;
    display: flex;
    justify-content: flex-end;
    gap: 10px;
    padding: 12px 0;
    background: var(--bg);
  }
</style>
