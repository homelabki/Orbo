<!--
  @component
  Add or edit a weekly schedule (#57): name, the days the offline time starts on, internet off from / back
  on at (router local time; a "back on" not after "off from" ends the next morning). Stages
  `orbo.parental setSchedule` (or `deleteSchedule`) into safe apply.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, type ParentalDay } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import { DAYS, minutesOf, WEEK, type Group, type Schedule } from './model';
  import { stage, type Failure } from './stage';

  interface Props {
    group: Group;
    /** Absent: a new schedule. */
    schedule?: Schedule;
    onclose: () => void;
  }

  let { group, schedule, onclose }: Props = $props();

  const init = untrack(() => schedule);
  let name = $state(init?.name ?? t('parental.schedule.defaultName'));
  let days = $state<ParentalDay[]>([...(init?.days ?? ['sun', 'mon', 'tue', 'wed', 'thu'])]);
  let start = $state(init?.start ?? '21:00');
  let stop = $state(init?.stop ?? '07:00');
  let busy = $state(false);
  let failure = $state<Failure | null>(null);
  let confirmDelete = $state(false);

  const overnight = $derived.by(() => {
    const a = minutesOf(start);
    const b = minutesOf(stop);
    return a !== null && b !== null && b <= a;
  });

  function toggle(d: ParentalDay, on: boolean) {
    days = on ? DAYS.filter((x) => x === d || days.includes(x)) : days.filter((x) => x !== d);
  }

  async function save() {
    busy = true;
    failure = await stage(() =>
      backend.parental.setSchedule({
        ...(schedule ? { id: schedule.id } : {}),
        group: group.id,
        name: name.trim(),
        days,
        start,
        stop,
        enabled: schedule?.enabled ?? true,
      }),
    );
    busy = false;
    if (!failure) onclose();
  }

  async function remove() {
    if (!schedule) return;
    if (!confirmDelete) {
      confirmDelete = true;
      return;
    }
    busy = true;
    failure = await stage(() => backend.parental.deleteSchedule(schedule.id));
    busy = false;
    if (!failure) onclose();
  }

  const f = $derived(failure?.fields ?? {});
  const dayError = $derived(
    f['schedule.days'] ?? Object.entries(f).find(([k]) => k.startsWith('schedule.days.'))?.[1],
  );
</script>

<Modal
  open
  title={schedule
    ? t('parental.schedule.editTitle', { name: schedule.name })
    : t('parental.schedule.addTitle', { name: group.name })}
  description={t('parental.schedule.dialogText')}
  onClose={onclose}
  {busy}
  width={520}
>
  <div class="fields">
    <TextField
      label={t('parental.schedule.name')}
      bind:value={name}
      maxlength={64}
      error={f['schedule.name']}
      disabled={busy}
    />
    <fieldset class="days">
      <legend>{t('parental.schedule.days')}</legend>
      <div class="pills">
        {#each WEEK as d (d)}
          <label class="pill">
            <input
              type="checkbox"
              checked={days.includes(d)}
              disabled={busy}
              onchange={(e) => toggle(d, (e.currentTarget as HTMLInputElement).checked)}
            />
            <span aria-hidden="true">{t(`parental.day.${d}`)}</span>
            <span class="sr-only">{t(`parental.day.long.${d}`)}</span>
          </label>
        {/each}
      </div>
      {#if dayError}<p class="error" role="alert">{dayError}</p>{/if}
    </fieldset>
    <div class="times">
      <TextField
        type="time"
        label={t('parental.schedule.start')}
        bind:value={start}
        error={f['schedule.start']}
        disabled={busy}
        required
      />
      <TextField
        type="time"
        label={t('parental.schedule.stop')}
        bind:value={stop}
        error={f['schedule.stop']}
        disabled={busy}
        required
      />
    </div>
    <p class="muted small">
      {overnight ? t('parental.schedule.overnight') : t('parental.schedule.sameDay')}
    </p>
  </div>

  {#if confirmDelete && schedule}
    <Banner tone="danger" flat>{t('parental.schedule.deleteConfirm', { name: schedule.name })}</Banner>
  {/if}
  {#if failure}
    <Banner tone="danger" title={t('parental.saveFailed')} flat>{failure.message}</Banner>
  {/if}

  {#snippet footer()}
    {#if schedule}
      <Button variant="danger-quiet" onclick={remove} disabled={busy} class="parental-delete">
        {confirmDelete ? t('parental.schedule.deleteYes') : t('parental.schedule.delete')}
      </Button>
    {/if}
    <Button onclick={onclose} disabled={busy}>{t('common.cancel')}</Button>
    <Button variant="primary" onclick={save} disabled={busy || !name.trim() || !days.length}>
      {schedule ? t('parental.save') : t('parental.schedule.create')}
    </Button>
  {/snippet}
</Modal>

<style>
  .fields {
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
  .days {
    border: 0;
    margin: 0;
    padding: 0;
    min-width: 0;
  }
  legend {
    font-size: 13px;
    font-weight: 600;
    margin-bottom: 8px;
    padding: 0;
  }
  .pills {
    display: flex;
    flex-wrap: wrap;
    gap: 6px;
  }
  .pill {
    position: relative;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    min-width: 48px;
    min-height: 40px;
    padding: 0 10px;
    border: 1px solid var(--border);
    border-radius: var(--radius-pill);
    font-size: 13px;
    font-weight: 600;
    cursor: pointer;
    background: var(--surface);
    color: var(--ink);
  }
  .pill input {
    position: absolute;
    inset: 0;
    opacity: 0;
    margin: 0;
    cursor: pointer;
  }
  .pill:has(input:checked) {
    background: var(--accent);
    border-color: var(--accent);
    color: var(--on-accent);
  }
  .pill:has(input:focus-visible) {
    outline: 2px solid var(--focus-ring);
    outline-offset: 2px;
  }
  .times {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 180px), 1fr));
    gap: 12px;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
  }
  .error {
    color: var(--danger);
    font-size: 13px;
    margin: 8px 0 0;
  }
  .sr-only {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip: rect(0 0 0 0);
    white-space: nowrap;
  }
  @media (pointer: coarse) {
    .pill {
      min-height: var(--touch-target);
    }
  }
</style>
