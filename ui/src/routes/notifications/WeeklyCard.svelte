<!--
  @component
  Weekly summary (#398): on or off, the day and time, the message as the router would send it now
  (`weeklyPreview`) and "Send it now" through every way to send that is on (`weeklySend`).
-->
<script lang="ts">
  import {
    backend,
    type NotifyDay,
    type NotifySettings,
    type NotifyWeekly,
    type NotifyWeeklyMessage,
  } from '$api';
  import { lang, t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { describeError } from '$lib/states/describe';
  import { toast } from '$lib/toast.svelte';
  import { CHANNELS, WEEK, inQuiet, outcomeText, testOutcome } from './model';

  interface Props {
    weekly: NotifyWeekly;
    quiet: NotifySettings['quiet'];
    updates: boolean;
    settings: NotifySettings;
    err: (path: string) => string | undefined;
    busy: boolean;
    /** Saves the form first; false when it could not. */
    save: () => Promise<boolean>;
    onSent: () => void;
  }
  let { weekly = $bindable(), quiet, updates, settings, err, busy, save, onSent }: Props = $props();

  let message = $state<NotifyWeeklyMessage | null>(null);
  let working = $state<'preview' | 'send' | null>(null);

  // 7 January 2024 is a Sunday.
  const dayName = (d: NotifyDay) =>
    new Date(2024, 0, 7 + ((WEEK.indexOf(d) + 1) % 7)).toLocaleDateString(lang(), { weekday: 'long' });
  const dayOptions = $derived(WEEK.map((d) => ({ value: d, label: dayName(d) })));
  const ready = $derived(
    CHANNELS.filter((c) => {
      const ch = settings.channels[c];
      return ch.enabled && ch.ready && (!('installed' in ch) || ch.installed);
    }),
  );

  async function preview() {
    working = 'preview';
    // The language and the update check are part of the message: saved first, like a test.
    const r = (await save()) ? await backend.notify.weeklyPreview() : null;
    working = null;
    if (!r) return;
    if (r.ok) message = r.data;
    else
      toast({ tone: 'danger', title: t('notify.weekly.previewFailed'), body: describeError(r.error).reason });
  }

  async function send() {
    working = 'send';
    if (await save()) {
      for (const ch of ready) {
        const r = await backend.notify.weeklySend(ch);
        if (r.ok) {
          message = { title: r.data.title, body: r.data.body };
          toast({ tone: 'success', title: t('notify.weekly.sent'), body: t(`notify.test.sentBody.${ch}`) });
        } else {
          const why = testOutcome(r.error);
          toast({
            tone: 'danger',
            title: t('notify.weekly.sendFailed'),
            body:
              why && why !== 'setup' && why !== 'package'
                ? outcomeText(why, ch)
                : describeError(r.error).reason,
          });
        }
      }
      onSent();
    }
    working = null;
  }
</script>

<Card title={t('notify.weekly.title')}>
  <Toggle
    label={t('notify.weekly.label')}
    description={t('notify.weekly.text')}
    bind:checked={weekly.enabled}
  />
  {#if weekly.enabled}
    <div class="pair">
      <Select
        label={t('notify.weekly.day')}
        options={dayOptions}
        bind:value={weekly.day}
        error={err('weekly.day')}
      />
      <TextField
        label={t('notify.weekly.time')}
        type="time"
        bind:value={weekly.time}
        error={err('weekly.time')}
      />
    </div>
    {#if inQuiet(quiet, weekly.time)}
      <p class="small">{t('notify.weekly.quiet', { time: quiet.end })}</p>
    {/if}
    {#if !updates}
      <p class="small">{t('notify.weekly.noUpdates')}</p>
    {/if}
  {/if}
  <div class="actions">
    <Button disabled={busy || working !== null} onclick={() => void preview()}>
      {working === 'preview' ? t('notify.weekly.preparing') : t('notify.weekly.preview')}
    </Button>
    <Button
      variant="ghost"
      icon="bell"
      disabled={busy || working !== null || !ready.length}
      onclick={() => void send()}
    >
      {working === 'send' ? t('notify.test.sending') : t('notify.weekly.send')}
    </Button>
  </div>
  {#if message}
    <div class="message" role="region" aria-label={t('notify.weekly.message')} data-testid="weekly-message">
      <strong>{message.title}</strong>
      <p>{message.body}</p>
    </div>
  {/if}
</Card>

<style>
  .pair {
    display: grid;
    grid-template-columns: minmax(0, 1fr) 140px;
    gap: 12px;
  }
  .actions {
    display: flex;
    flex-wrap: wrap;
    gap: 10px;
  }
  .small {
    margin: 0;
    color: var(--ink-muted);
    font-size: 13px;
    line-height: 18px;
  }
  .message {
    padding: 12px;
    border-radius: var(--radius-md);
    background: var(--surface-sunken);
    font-size: 13px;
    line-height: 18px;
    overflow-wrap: anywhere;
  }
  .message p {
    margin: 8px 0 0;
    white-space: pre-wrap;
  }
</style>
