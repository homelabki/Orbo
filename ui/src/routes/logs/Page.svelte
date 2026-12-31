<!--
  @component
  Logs & events (#62): the event timeline from `orbo.events` (Internet, devices, security, system),
  grouped by day with filters, and the live system log from logd (`log read`) with text, level and
  service filters, pause and download; and the change history (#399, Changes.svelte). The log keeps at most 10 000 lines and renders only the rows
  on screen, so it stays smooth.
-->
<script lang="ts">
  import { clockTime } from '$lib/apply/format';
  import { onDestroy, tick } from 'svelte';
  import { backend, type ApiError } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Select from '$lib/components/Select.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { route } from '$lib/router.svelte';
  import { eventText, ifaceName, quietEvent } from '$lib/uplinks';
  import Segmented from '$lib/components/Segmented.svelte';
  import Changes from './Changes.svelte'; // change history (#399)
  import {
    asText,
    badgeOf,
    byDay,
    CHIPS,
    daysAgo,
    filterLines,
    iconOf,
    kindOf,
    matches,
    merge,
    services,
    stamp,
    toneOf,
    windowOf,
    type Chip,
    type LevelFilter,
    type LogLine,
  } from './model';

  const ROW = 20;
  const POLL_MS = 3000;

  type View = 'events' | 'changes' | 'log';
  // change history (#399): `#/logs?view=changes` opens the history.
  let view = $state<View>('events');
  $effect(() => {
    if (route.query.get('view') === 'changes') view = 'changes';
  });
  let chip = $state<Chip>('all');

  const events = resource(
    () => backend.events.list({ since: Math.floor(Date.now() / 1000) - 7 * 86_400, limit: 500 }),
    { poll: 30_000 },
  );
  const wan = resource(() => backend.wan.status(), { poll: 60_000, connection: null });
  // Outside dual WAN, an unused uplink going down is not news (#217): older events are hidden here.
  const all = $derived((events.data?.events ?? []).filter((e) => !quietEvent(e, wan.data)));
  const shown = $derived(all.filter((e) => matches(e, chip)));
  const days = $derived(byDay(shown));
  const today = $derived(all.filter((e) => daysAgo(byDay([e])[0]!.start, Date.now()) === 0));
  const headline = $derived.by(() => {
    const n = today.length;
    const bad = today.filter(
      (e) => e.type === 'wan-failover' || (e.type === 'interface' && e.severity === 'warning'),
    );
    const first = bad.at(-1);
    if (!n) return t('logs.head.none');
    const count = n === 1 ? t('logs.head.one') : t('logs.head.many', { count: n });
    return first
      ? t('logs.head.issue', {
          count,
          iface: ifaceName(String(first.params.iface ?? first.iface ?? ''), wan.data),
          time: clock(first.ts * 1000),
        })
      : t('logs.head.calm', { count });
  });

  const clock = (ms: number) => clockTime(ms / 1000);
  function dayLabel(start: number): string {
    const date = new Date(start).toLocaleDateString([], { weekday: 'short', day: 'numeric', month: 'short' });
    const ago = daysAgo(start, Date.now());
    return ago === 0 ? t('logs.day.today', { date }) : ago === 1 ? t('logs.day.yesterday', { date }) : date;
  }

  /* ── system log ────────────────────────────────────────────────────── */

  let lines = $state.raw<LogLine[]>([]);
  let logError = $state.raw<ApiError | null>(null);
  let logLoaded = $state(false);
  let paused = $state(false);
  let text = $state('');
  let level = $state<LevelFilter>('all');
  let service = $state('all');
  let timer: ReturnType<typeof setTimeout> | undefined;
  let destroyed = false;

  async function poll() {
    clearTimeout(timer);
    let r = await backend.logs.read(lines.length ? 300 : undefined);
    // More than 300 new lines since the last poll (a burst, or the tab was hidden): read them all.
    const last = lines.at(-1)?.id;
    if (r.ok && last !== undefined && r.data.length && r.data[0]!.id > last + 1)
      r = await backend.logs.read();
    if (destroyed) return;
    if (r.ok) {
      const stick = atBottom();
      lines = merge(lines, r.data);
      logError = null;
      if (stick) void tick().then(toBottom);
    } else logError = r.error;
    logLoaded = true;
    if (!paused && view === 'log') timer = setTimeout(poll, POLL_MS);
  }

  $effect(() => {
    if (view === 'log' && !paused) void poll();
    return () => clearTimeout(timer);
  });
  onDestroy(() => {
    destroyed = true;
    clearTimeout(timer);
  });

  const filtered = $derived(filterLines(lines, text, level, service));
  const serviceOptions = $derived([
    { value: 'all', label: t('logs.log.allServices') },
    ...services(lines).map((s) => ({ value: s, label: s })),
  ]);

  let box: HTMLDivElement | undefined = $state();
  let scrollTop = $state(0);
  // The log box has a fixed CSS height.
  const boxHeight = 440;
  const win = $derived(windowOf(filtered.length, scrollTop, boxHeight, ROW));

  function atBottom() {
    return !box || box.scrollTop + box.clientHeight >= box.scrollHeight - ROW * 2;
  }
  function toBottom() {
    if (box) box.scrollTop = box.scrollHeight;
  }
  $effect(() => {
    void filtered.length;
    void tick().then(() => {
      if (box && atBottom()) toBottom();
    });
  });

  function download() {
    const blob = new Blob([asText(filtered)], { type: 'text/plain' });
    const a = document.createElement('a');
    a.href = URL.createObjectURL(blob);
    a.download = `system-log-${new Date().toISOString().slice(0, 10)}.txt`;
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 1000);
  }

  const levelClass = (l: LogLine) => (l.level <= 3 ? 'err' : l.level === 4 ? 'warn' : '');
</script>

<div class="head">
  <h2 class="title">
    {view === 'changes' ? t('history.head') : events.data ? headline : t('logs.title')}
  </h2>
  <Segmented
    plain
    label={t('logs.view')}
    options={[
      { value: 'events', label: t('logs.view.events') },
      { value: 'changes', label: t('logs.view.changes') },
      { value: 'log', label: t('logs.view.log') },
    ]}
    bind:value={view}
  />
</div>

{#if view === 'events'}
  {#if events.status === 'loading' && !events.data}
    <LoadingSkeleton shape="card" what={t('logs.events.what')} />
  {:else if !events.data && events.error}
    <ErrorBanner
      error={events.error}
      what={t('logs.events.what')}
      reassure
      at={events.failedAt}
      retrying={events.refreshing}
      onRetry={events.reload}
    />
  {:else if events.data}
    <div class="grid">
      <div class="w8">
        <Card title={t('logs.events.title')} meta={t('logs.events.meta')}>
          <div class="chips" role="group" aria-label={t('logs.events.filter')}>
            {#each CHIPS as c (c)}
              <button
                type="button"
                class={['chip', chip === c && 'on']}
                aria-pressed={chip === c}
                onclick={() => (chip = c)}
              >
                {t(`logs.chip.${c}`)}
              </button>
            {/each}
          </div>
          {#if !days.length}
            <p class="muted small">{t('logs.events.empty')}</p>
          {/if}
          {#each days as d (d.start)}
            <section class="day" aria-label={dayLabel(d.start)}>
              <h3 class="overline">{dayLabel(d.start)}</h3>
              <ol class="events">
                {#each d.events as e (e.id)}
                  <li data-kind={kindOf(e)}>
                    <span class="time num muted">{clock(e.ts * 1000)}</span>
                    <span class={['ico', toneOf(e)]}><Icon name={iconOf(e)} size={16} /></span>
                    <span class="text">{eventText(e, wan.data)}</span>
                    <Badge tone={toneOf(e)}>{t(badgeOf(e))}</Badge>
                  </li>
                {/each}
              </ol>
            </section>
          {/each}
          {#if events.data.more}
            <p class="muted tiny">{t('logs.events.more')}</p>
          {/if}
        </Card>
      </div>
      <div class="w4">
        <Card title={t('logs.keep.title')}>
          <p class="small">{t('logs.keep.text')}</p>
          <p class="muted small">{t('logs.keep.where')}</p>
          <Button variant="secondary" onclick={() => (view = 'log')}>{t('logs.keep.open')}</Button>
          <details>
            <summary>{t('logs.advanced')}</summary>
            <pre class="mono">{t('logs.advancedText')}</pre>
          </details>
        </Card>
      </div>
    </div>
  {/if}
{:else if view === 'changes'}
  <Changes />
{:else}
  <Card title={t('logs.log.title')} meta={t(paused ? 'logs.log.metaPaused' : 'logs.log.meta')}>
    <div class="tools">
      <TextField
        class="grow"
        label={t('logs.log.filter')}
        icon="search"
        placeholder={t('logs.log.filterHint')}
        bind:value={text}
      />
      <Select
        class="pick"
        label={t('logs.log.level')}
        options={[
          { value: 'all', label: t('logs.level.all') },
          { value: 'info', label: t('logs.level.info') },
          { value: 'warn', label: t('logs.level.warn') },
          { value: 'err', label: t('logs.level.err') },
        ]}
        bind:value={level}
      />
      <Select class="pick" label={t('logs.log.service')} options={serviceOptions} bind:value={service} />
      <Button icon={paused ? 'refresh' : 'pause'} onclick={() => (paused = !paused)}>
        {t(paused ? 'logs.log.resume' : 'logs.log.pause')}
      </Button>
      <Button icon="arrow-down" onclick={download} disabled={!filtered.length}>
        {t('logs.log.download')}
      </Button>
    </div>
    {#if logError}
      <ErrorBanner error={logError} what={t('logs.log.what')} onRetry={poll} />
    {/if}
    {#if !logLoaded}
      <LoadingSkeleton shape="card" what={t('logs.log.what')} />
    {:else}
      <!-- A scrollable region must be reachable with the keyboard (axe: scrollable-region-focusable). -->
      <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
      <div
        class="log mono"
        role="log"
        aria-label={t('logs.log.label', { count: filtered.length })}
        tabindex="0"
        bind:this={box}
        onscroll={() => (scrollTop = box?.scrollTop ?? 0)}
      >
        <div class="spacer" style:height="{filtered.length * ROW}px">
          {#each filtered.slice(win.from, win.to) as l, i (l.id)}
            <div class={['line', levelClass(l)]} style:top="{(win.from + i) * ROW}px">
              <span class="muted">{stamp(l.time)}</span>
              <strong>{l.tag}</strong>
              {l.msg}
            </div>
          {/each}
        </div>
      </div>
      <p class="muted tiny">
        {t('logs.log.count', {
          shown: filtered.length.toLocaleString(),
          total: lines.length.toLocaleString(),
        })}
      </p>
    {/if}
  </Card>
{/if}

<style>
  .head {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 12px 16px;
  }
  .title {
    margin: 0;
    flex: 1 1 420px;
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
  .grid > * {
    grid-column: span 12;
    min-width: 0;
  }
  @container page (min-width: 1000px) {
    .w8 {
      grid-column: span 8;
    }
    .w4 {
      grid-column: span 4;
    }
  }
  .chips {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }
  .chip {
    min-height: 32px;
    padding: 0 14px;
    border-radius: var(--radius-pill);
    font: inherit;
    font-size: 13px;
    font-weight: 500;
    cursor: pointer;
    border: 1px solid var(--border-strong);
    background: var(--surface);
    color: var(--ink);
  }
  .chip.on {
    border-color: var(--accent);
    background: var(--accent-tint);
    color: var(--accent-ink);
    font-weight: 600;
  }
  .chip:focus-visible {
    outline: 2px solid var(--focus, var(--accent));
    outline-offset: 2px;
  }
  @media (pointer: coarse) {
    .chip {
      min-height: 44px;
    }
  }
  .overline {
    margin: 6px 0 2px;
    font-size: 12px;
    letter-spacing: 0.04em;
    font-weight: 600;
    text-transform: uppercase;
    color: var(--ink-muted);
  }
  .events {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .events li {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 7px 0;
    border-bottom: 1px solid var(--border);
  }
  .time {
    width: 44px;
    flex-shrink: 0;
    font-size: 13px;
  }
  .ico {
    width: 30px;
    height: 30px;
    flex-shrink: 0;
    border-radius: 99px;
    display: flex;
    align-items: center;
    justify-content: center;
    background: var(--surface-sunken);
    color: var(--ink-muted);
  }
  .ico.success {
    background: var(--success-tint);
    color: var(--success);
  }
  .ico.warning {
    background: var(--warning-tint);
    color: var(--warning);
  }
  .ico.danger {
    background: var(--danger-tint);
    color: var(--danger);
  }
  .ico.info {
    background: var(--accent-tint);
    color: var(--accent-ink);
  }
  .text {
    flex: 1;
    min-width: 0;
    font-size: 14px;
    line-height: 20px;
    overflow-wrap: anywhere;
  }
  .tools {
    display: flex;
    flex-wrap: wrap;
    align-items: flex-end;
    gap: 10px;
  }
  .tools :global(.grow) {
    flex: 1 1 260px;
  }
  .tools :global(.pick) {
    flex: 0 1 170px;
  }
  .tools :global(.label) {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
    white-space: nowrap;
  }
  .log {
    position: relative;
    height: 440px;
    overflow: auto;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    font-size: 12px;
    line-height: 20px;
  }
  .log:focus-visible {
    outline: 2px solid var(--accent);
    outline-offset: 2px;
  }
  .spacer {
    position: relative;
    min-width: max-content;
  }
  .line {
    position: absolute;
    left: 0;
    right: 0;
    height: 20px;
    padding: 0 12px;
    white-space: pre;
  }
  .line strong {
    font-weight: 600;
  }
  .line.warn {
    background: var(--warning-tint);
  }
  .line.warn strong {
    color: var(--warning);
  }
  .line.err {
    background: var(--danger-tint);
  }
  .line.err strong {
    color: var(--danger);
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  p {
    margin: 0;
  }
  .small {
    font-size: 13px;
    line-height: 18px;
  }
  .tiny {
    font-size: 12px;
    line-height: 17px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .mono {
    font-family: var(--font-mono);
  }
  details summary {
    cursor: pointer;
    font-size: 13px;
    font-weight: 500;
    min-height: 44px;
    display: flex;
    align-items: center;
  }
  pre.mono {
    margin: 8px 0 0;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-size: 12px;
    line-height: 18px;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }
</style>
