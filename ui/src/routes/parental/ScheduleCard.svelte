<!--
  @component
  A group's weekly schedule (#57): the week as a timeline (offline blocks, "Now" on today's row) and the
  schedules with an on/off switch and Edit. The router enforces them with cron even with no browser open.
-->
<script lang="ts">
  import { backend, type ParentalStatus } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Switch from '$lib/components/Switch.svelte';
  import {
    blocks,
    DAYS,
    hhmm,
    local,
    scheduleWhen,
    timelineText,
    WEEK,
    type Group,
    type Schedule,
  } from './model';
  import { stage } from './stage';

  interface Props {
    group: Group;
    schedules: Schedule[];
    status: ParentalStatus | undefined;
    zone?: string;
    onadd: () => void;
    onedit: (s: Schedule) => void;
  }

  let { group, schedules, status, zone, onadd, onedit }: Props = $props();

  let busy = $state(false);
  let failure = $state<string | null>(null);

  const days = $derived(blocks(schedules));
  const now = $derived(status ? local(status.now, zone) : null);
  const pct = (m: number) => `${((m / 1440) * 100).toFixed(3)}%`;
  const hours = Array.from({ length: 24 }, (_, i) => i);
  const summary = $derived(
    schedules
      .filter((s) => s.enabled)
      .map((s) => `${s.name} ${scheduleWhen(s).replace(' · ', ' ')}`)
      .join(' · '),
  );
  const aria = $derived(
    timelineText(days) +
      (now
        ? ` ${t('parental.timeline.now', { day: t(`parental.day.long.${DAYS[now.day]}`), time: hhmm(now.minute) })}`
        : ''),
  );

  async function toggle(s: Schedule, enabled: boolean) {
    busy = true;
    const f = await stage(() =>
      backend.parental.setSchedule({
        id: s.id,
        group: s.group,
        name: s.name,
        days: s.days,
        start: s.start,
        stop: s.stop,
        enabled,
      }),
    );
    busy = false;
    failure = f?.message ?? null;
  }
</script>

{#snippet add()}
  <Button size="sm" icon="plus" onclick={onadd}>{t('parental.schedule.add')}</Button>
{/snippet}

<div id="schedule-{group.id}" class="wrap">
  <Card title={t('parental.schedule.title')} meta={group.name} action={add}>
    <div class="legend small">
      <span class="key"><span class="sw off"></span>{t('parental.timeline.offline')}</span>
      <span class="key"><span class="sw"></span>{t('parental.timeline.online')}</span>
      {#if summary}<span class="muted">{summary}</span>{/if}
    </div>

    <div class="timeline" role="img" aria-label={aria}>
      <div class="row">
        <span class="day"></span>
        <div class="hours" aria-hidden="true">
          {#each hours as h (h)}
            <span class={['hour muted num', h % 6 !== 0 && 'sparse']}>
              {h % 3 === 0 ? String(h).padStart(2, '0') : ''}
            </span>
          {/each}
        </div>
      </div>
      {#each WEEK as d (d)}
        {const i = $derived(DAYS.indexOf(d))}
        {const today = $derived(now?.day === i)}
        <div class="row">
          <span class={['day', today && 'today']}>{t(`parental.day.${d}`)}</span>
          <div class="bar">
            <div class="grid" aria-hidden="true">
              {#each hours as h (h)}<span class={[h > 0 && 'line']}></span>{/each}
            </div>
            {#each days[i] ?? [] as b (b.from)}
              <span
                class={['block', b.end && 'end']}
                style:left={pct(b.from)}
                style:width={pct(b.to - b.from)}
              >
                {b.label}
              </span>
            {/each}
            {#if today && now}
              <span class="now-line" style:left={pct(now.minute)}></span>
              <span class={['now-tag', now.minute > 1080 && 'flip']} style:left={pct(now.minute)}>
                {t('parental.timeline.nowTag', { time: hhmm(now.minute) })}
              </span>
            {/if}
          </div>
        </div>
      {/each}
    </div>

    {#if schedules.length}
      <ul class="list" aria-label={t('parental.schedule.list', { name: group.name })}>
        {#each schedules as s (s.id)}
          <li class="item">
            <span class="text">
              <strong>{s.name}</strong>
              <span class="muted tiny num">{scheduleWhen(s)}</span>
            </span>
            <Switch
              checked={s.enabled}
              disabled={busy}
              aria-label={t(s.enabled ? 'parental.schedule.onAria' : 'parental.schedule.offAria', {
                name: s.name,
              })}
              onchange={(e) => toggle(s, (e.currentTarget as HTMLInputElement).checked)}
            />
            <Button
              size="sm"
              variant="ghost"
              aria-label={t('parental.schedule.editAria', { name: s.name })}
              onclick={() => onedit(s)}
            >
              {t('parental.group.edit')}
            </Button>
          </li>
        {/each}
      </ul>
    {:else}
      <p class="muted small">{t('parental.schedule.empty')}</p>
    {/if}

    {#if failure}
      <Banner tone="danger" title={t('parental.saveFailed')} flat>{failure}</Banner>
    {/if}
  </Card>
</div>

<style>
  .wrap {
    display: flex;
    flex-direction: column;
  }
  .wrap > :global(*) {
    flex: 1;
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
  }
  .tiny {
    font-size: 12px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .legend {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 20px;
  }
  .key {
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }
  .sw {
    width: 14px;
    height: 14px;
    border-radius: 4px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
  }
  .sw.off {
    background: var(--accent);
    border-color: var(--accent);
  }
  .timeline {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .row {
    display: flex;
    align-items: center;
    gap: 10px;
  }
  .day {
    width: 44px;
    flex-shrink: 0;
    font-size: 13px;
    font-weight: 500;
  }
  .day.today {
    font-weight: 700;
  }
  .hours {
    flex: 1;
    display: grid;
    grid-template-columns: repeat(24, minmax(0, 1fr));
  }
  .hour {
    font-size: 11px;
    white-space: nowrap;
  }
  .bar {
    flex: 1;
    position: relative;
    height: 30px;
    border-radius: 6px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
  }
  .grid {
    position: absolute;
    inset: 0;
    display: grid;
    grid-template-columns: repeat(24, minmax(0, 1fr));
  }
  .grid .line {
    border-left: 1px solid var(--border);
  }
  .block {
    position: absolute;
    top: 2px;
    bottom: 2px;
    border-radius: 4px;
    background: var(--accent);
    color: var(--on-accent);
    font-size: 11px;
    font-weight: 600;
    display: flex;
    align-items: center;
    padding: 0 6px;
    overflow: hidden;
    white-space: nowrap;
    box-sizing: border-box;
  }
  .block.end {
    justify-content: flex-end;
  }
  .now-line {
    position: absolute;
    top: -6px;
    bottom: -6px;
    width: 2px;
    margin-left: -1px;
    background: var(--ink);
    border-radius: 2px;
  }
  .now-tag {
    position: absolute;
    top: 50%;
    transform: translate(6px, -50%);
    padding: 1px 6px;
    border-radius: var(--radius-sm);
    background: var(--ink);
    color: var(--surface);
    font-size: 11px;
    font-weight: 600;
    white-space: nowrap;
  }
  .now-tag.flip {
    transform: translate(calc(-100% - 6px), -50%);
  }
  .list {
    list-style: none;
    margin: 0;
    padding: 0;
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 280px), 1fr));
    gap: 12px;
  }
  .item {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 10px 14px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    min-width: 0;
  }
  .text {
    display: flex;
    flex-direction: column;
    flex: 1;
    min-width: 0;
    overflow-wrap: anywhere;
  }
  @media (max-width: 640px) {
    .hour.sparse {
      visibility: hidden;
    }
    .block {
      font-size: 0;
      padding: 0;
    }
    .day {
      width: 32px;
    }
  }
</style>
