<!--
  @component
  Speed tests at a chosen time (#397): when, on which lines, and the speed the provider promises for each.
  Says what the tests cost in data. Saved at once, not part of the pending changes.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, type SpeedSchedule } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { describeError } from '$lib/states/describe';
  import { dataSize } from '$lib/speedtest/run.svelte';
  import { DAYS } from '../parental/model';
  import { formOf, inputOf, monthly, type FormErrors } from './speedsched';

  interface Props {
    schedule: SpeedSchedule;
    name: (iface: string) => string;
    onclose: () => void;
    onsaved: (s: SpeedSchedule) => void;
  }

  let { schedule, name, onclose, onsaved }: Props = $props();

  let form = $state(untrack(() => formOf(schedule)));
  let errors = $state<FormErrors>({});
  let failure = $state<string | null>(null);
  let busy = $state(false);

  const lineOf = (iface: string) => schedule.lines.find((l) => l.iface === iface)!;

  async function save(e: SubmitEvent) {
    e.preventDefault();
    const r = inputOf(form);
    errors = 'errors' in r ? r.errors : {};
    if (!('input' in r)) return;
    busy = true;
    const res = await backend.speedtest.setSchedule(r.input);
    busy = false;
    if (res.ok) return onsaved(res.data);
    const d = describeError(res.error);
    failure = res.error.kind === 'conflict' ? t('internet.speedsched.keepFirst') : `${d.reason} ${d.fix}`;
  }
</script>

<Modal
  open
  title={t('internet.speedsched.title')}
  description={t('internet.speedsched.lead', { n: schedule.alert_after, pct: schedule.low_pct })}
  onClose={onclose}
  {busy}
  width={540}
>
  <form id="speedsched-form" class="form" onsubmit={save} novalidate>
    <Toggle
      label={t('internet.speedsched.on')}
      description={t('internet.speedsched.onText', { server: schedule.server })}
      bind:checked={form.enabled}
    />
    {#if form.enabled}
      <div class="cols">
        <Select
          label={t('internet.speedsched.frequency')}
          options={[
            { value: 'daily', label: t('internet.speedsched.everyDay') },
            { value: 'weekly', label: t('internet.speedsched.everyWeek') },
          ]}
          bind:value={form.frequency}
        />
        {#if form.frequency === 'weekly'}
          <Select
            label={t('internet.speedsched.day')}
            options={DAYS.map((d) => ({ value: d, label: t(`maint.day.${d}`) }))}
            bind:value={form.day}
          />
        {/if}
        <TextField
          type="time"
          label={t('internet.speedsched.time')}
          bind:value={form.time}
          error={errors.time ? t('internet.speedsched.badTime') : undefined}
          required
        />
      </div>
      <p class="muted">{t('internet.speedsched.quiet')}</p>
      {#each form.lines as l (l.iface)}
        {const s = $derived(lineOf(l.iface))}
        <fieldset>
          <legend class="sr-only">{name(l.iface)}</legend>
          <Toggle
            label={name(l.iface)}
            description={t('internet.speedsched.data', {
              size: dataSize(s.estimate),
              month: monthly(s, form.frequency),
            })}
            bind:checked={l.enabled}
          />
          {#if l.enabled}
            {#if !s.testable}
              <p class="muted">{t('internet.speedtest.needsMwan3')}</p>
            {/if}
            <div class="cols">
              <TextField
                label={t('internet.speedsched.down')}
                bind:value={l.down}
                suffix={t('internet.speedsched.mbps')}
                error={errors[`${l.iface}.down`] ? t('internet.speedsched.badSpeed') : undefined}
                inputmode="decimal"
                autocomplete="off"
              />
              <TextField
                label={t('internet.speedsched.up')}
                bind:value={l.up}
                suffix={t('internet.speedsched.mbps')}
                error={errors[`${l.iface}.up`] ? t('internet.speedsched.badSpeed') : undefined}
                inputmode="decimal"
                autocomplete="off"
              />
            </div>
            <p class="muted">{t('internet.speedsched.promise')}</p>
            {#if s.metered}
              <Banner tone="warning" flat>{t('internet.speedsched.metered')}</Banner>
              <Toggle label={t('internet.speedsched.allowMetered')} bind:checked={l.allow_metered} />
            {/if}
          {/if}
        </fieldset>
      {/each}
      {#if errors.lines}<Banner tone="danger" flat>{t('internet.speedsched.noLine')}</Banner>{/if}
    {/if}
    {#if failure}<Banner tone="danger" flat>{failure}</Banner>{/if}
  </form>
  {#snippet footer()}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant="primary" type="submit" form="speedsched-form" disabled={busy}>
      {t('internet.allowance.save')}
    </Button>
  {/snippet}
</Modal>

<style>
  .form {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .cols {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 150px), 1fr));
    gap: 12px;
    align-items: start;
  }
  fieldset {
    margin: 0;
    padding: 12px 0 0;
    border: none;
    border-top: 1px solid var(--border);
    display: flex;
    flex-direction: column;
    gap: 10px;
    min-width: 0;
  }
  .muted {
    margin: 0;
    font-size: 13px;
    line-height: 18px;
    color: var(--ink-muted);
  }
</style>
