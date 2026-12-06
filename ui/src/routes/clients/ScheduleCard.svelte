<!--
  @component
  A device's parental schedule on its detail page (#39): the week of its group's offline blocks, or a link to
  Parental controls when it is in no group.
-->
<script lang="ts">
  import type { ParentalGroup } from '$api';
  import { t } from '$i18n';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import { href } from '$lib/router.svelte';
  import { WEEK, weekBlocks } from './detail';

  let { group }: { group: ParentalGroup | undefined } = $props();

  const blocks = $derived(group ? weekBlocks(group) : null);
  const scheduleText = $derived.by(() => {
    if (!group) return '';
    const on = group.schedules.filter((s) => s.enabled);
    if (!on.length) return t('clients.detail.schedule.none');
    return on
      .map((s) =>
        t('clients.detail.schedule.line', {
          name: s.name,
          start: s.start,
          stop: s.stop,
          days: s.days.map((d) => t(`clients.day.${d}`)).join(', '),
        }),
      )
      .join(' ');
  });

  const pct = (a: number, b: number) =>
    `left: ${((a / 24) * 100).toFixed(2)}%; width: ${(((b - a) / 24) * 100).toFixed(2)}%;`;
</script>

<Card
  title={t('clients.detail.schedule.title')}
  meta={group ? t('clients.detail.schedule.from', { group: group.name }) : undefined}
>
  {#if group && blocks}
    <p class="small m0">{scheduleText}</p>
    <div class="week" role="img" aria-label={t('clients.detail.schedule.aria', { text: scheduleText })}>
      {#each WEEK as d (d)}
        <div class="day">
          <span class="dname">{t(`clients.day.${d}`)}</span>
          <span class="track">
            {#each blocks[d] as b, i (i)}<span class="off" style={pct(b[0], b[1])}></span>{/each}
          </span>
        </div>
      {/each}
      <div class="day">
        <span class="dname"></span>
        <span class="ticks num muted">
          <span>00:00</span><span>06:00</span><span>12:00</span><span>18:00</span><span>24:00</span>
        </span>
      </div>
    </div>
    <div class="row tiny">
      <span class="sw offsw"></span><span>{t('clients.detail.schedule.offline')}</span>
      <span class="sw onsw"></span><span>{t('clients.detail.schedule.online')}</span>
      <a href={href('/parental')} class="push">{t('clients.detail.schedule.edit')}</a>
    </div>
  {:else}
    <p class="muted small m0">{t('clients.detail.schedule.noGroup')}</p>
    <div><Button href={href('/parental')}>{t('clients.detail.parental')}</Button></div>
  {/if}
</Card>

<style>
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
  }
  .tiny {
    font-size: 12px;
    line-height: 16px;
  }
  .m0 {
    margin: 0;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .row {
    display: flex;
    align-items: center;
    gap: 8px;
    flex-wrap: wrap;
  }
  .week {
    display: flex;
    flex-direction: column;
    gap: 5px;
  }
  .day {
    display: flex;
    align-items: center;
    gap: 10px;
  }
  .dname {
    width: 32px;
    font-size: 12px;
    font-weight: 600;
  }
  .track {
    position: relative;
    flex: 1;
    height: 18px;
    background: var(--surface-sunken);
    border-radius: 5px;
  }
  .off {
    position: absolute;
    top: 0;
    bottom: 0;
    background: var(--accent);
    border-radius: 4px;
  }
  .ticks {
    flex: 1;
    display: flex;
    justify-content: space-between;
    font-size: 11px;
  }
  .sw {
    width: 14px;
    height: 10px;
    border-radius: 3px;
  }
  .offsw {
    background: var(--accent);
  }
  .onsw {
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    margin-left: 8px;
  }
  .push {
    margin-left: auto;
    font-weight: 500;
  }
</style>
