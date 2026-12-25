<!--
  @component
  The days of the week as pills, for a weekly schedule (parental controls #57, Wi-Fi #360).
-->
<script lang="ts">
  import type { ParentalDay } from '$api';
  import { t } from '$i18n';
  import { DAYS, WEEK } from './model';

  interface Props {
    days: ParentalDay[];
    disabled?: boolean;
    error?: string;
  }

  let { days = $bindable(), disabled = false, error }: Props = $props();

  function toggle(d: ParentalDay, on: boolean) {
    days = on ? DAYS.filter((x) => x === d || days.includes(x)) : days.filter((x) => x !== d);
  }
</script>

<fieldset class="days">
  <legend>{t('parental.schedule.days')}</legend>
  <div class="pills">
    {#each WEEK as d (d)}
      <label class="pill">
        <input
          type="checkbox"
          checked={days.includes(d)}
          {disabled}
          onchange={(e) => toggle(d, (e.currentTarget as HTMLInputElement).checked)}
        />
        <span aria-hidden="true">{t(`parental.day.${d}`)}</span>
        <span class="sr-only">{t(`parental.day.long.${d}`)}</span>
      </label>
    {/each}
  </div>
  {#if error}<p class="error" role="alert">{error}</p>{/if}
</fieldset>

<style>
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
