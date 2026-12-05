<!--
  @component
  QoS / SQM (#60): the smart queue on the main line (sqm-scripts: on/off, shaped speeds, queue discipline,
  link layer), the bufferbloat grade with and without it, the speed test (#61) and the recent tests.
  Queue edits are staged into safe apply (pending banner, apply with rollback, Keep / Revert). Without
  sqm-scripts the queue card is the install card; the speed test still works.
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, ok, type SpeedtestResult, type UciConfig } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import Select from '$lib/components/Select.svelte';
  import Stat from '$lib/components/Stat.svelte';
  import TextField from '$lib/components/TextField.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import { describeError, formatSize } from '$lib/states/describe';
  import FeatureGate from '$lib/states/FeatureGate.svelte';
  import { features } from '$lib/states/features.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import { uplinkName } from '../internet/format';
  import {
    beforeAfter,
    daysAgo,
    gradeTone,
    LINK_LAYERS,
    mbit,
    opsFor,
    QDISCS,
    queueFor,
    queues,
    validate,
    type QueueForm,
  } from './model';

  const sqmCfg = resource(async () => {
    const r = await backend.uci.get('sqm');
    return !r.ok && r.error.kind === 'not-found' ? ok<UciConfig | undefined>(undefined) : r;
  });
  const orboCfg = resource(() => backend.uci.get('orbo'));
  const settings = resource(() => backend.speedtest.settings());
  const history = resource(() => backend.speedtest.history({ limit: 10 }), { poll: 60_000 });
  const test = resource(() => backend.speedtest.status());

  // Read the queue again after each safe-apply step.
  let seen: string | null = null;
  $effect(() => {
    const s = apply.status;
    const k = `${s?.state}:${s?.changes}:${s?.last?.outcome}@${s?.last?.at}`;
    untrack(() => {
      if (seen !== null && k !== seen) void sqmCfg.reload();
      seen = k;
    });
  });

  // Follow a running speed test every 1.5 s; reload the history when it ends.
  let wasRunning = false;
  $effect(() => {
    const running = test.data?.state === 'running';
    untrack(() => {
      if (wasRunning && !running) void history.reload();
      wasRunning = running;
    });
    if (!running) return;
    const id = setTimeout(() => void test.reload(), 1500);
    return () => clearTimeout(id);
  });

  const lines = $derived(settings.data?.lines ?? []);
  const main = $derived(lines.find((l) => l.primary) ?? lines[0]);
  const results = $derived(history.data ?? []);
  const lastMain = $derived(main ? results.find((r) => r.iface === main.iface) : results[0]);
  const queue = $derived(main ? queueFor(sqmCfg.data, main, lastMain) : null);
  const lineName = (iface: string) => uplinkName(iface, { orbo: orboCfg.data });

  let form = $state<QueueForm | null>(null);
  let formKey = '';
  $effect(() => {
    const q = queue;
    if (!q) return;
    const k = JSON.stringify(q.form) + q.section;
    untrack(() => {
      if (k !== formKey) {
        form = { ...q.form };
        formKey = k;
      }
    });
  });

  const errors = $derived(form ? validate(form) : {});
  const pending = $derived(queue && form ? opsFor(queue, form, sqmCfg.data) : []);
  let saving = $state(false);
  let saveError = $state<string | null>(null);

  async function save() {
    if (!queue || !form || Object.keys(errors).length || !pending.length) return;
    saving = true;
    const r = await apply.stage(pending, t('qos.label'));
    saving = false;
    if (r.ok) {
      saveError = null;
      toast({ tone: 'info', title: t('qos.staged'), body: t('qos.stagedBody') });
      void sqmCfg.reload();
    } else {
      const d = describeError(r.error);
      saveError = r.error.kind === 'conflict' ? t('apply.conflict.stage') : `${d.reason} ${d.fix}`;
    }
  }

  function toggle(on: boolean) {
    if (!form) return;
    form.enabled = on;
    if (!Object.keys(validate(form)).length) void save();
  }

  const otherQueue = $derived.by(() => {
    const other = lines.find((l) => l !== main);
    if (!other) return null;
    const s = queues(sqmCfg.data).find((q) => q.interface === other.device && q.enabled === '1');
    if (!s) return null;
    return {
      name: lineName(other.iface),
      down: Math.round(Number(s.download) / 1000),
      up: Math.round(Number(s.upload) / 1000),
    };
  });

  const ba = $derived(main ? beforeAfter(results, main.iface) : { with: undefined, without: undefined });
  const latest = $derived(ba.with ?? ba.without);
  const on = $derived(!!queue?.section && sqmCfg.data?.[queue.section]?.enabled === '1');
  const sqmMissing = $derived(features.get('sqm')?.installed === false);

  const when = (ts: number) => {
    const d = new Date(ts * 1000);
    const days = daysAgo(ts, Date.now());
    const time = d.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
    if (days === 0) return t('qos.when.today', { time });
    if (days === 1) return t('qos.when.yesterday', { time });
    return t('qos.when.date', { date: d.toLocaleDateString([], { day: 'numeric', month: 'short' }), time });
  };
  const ms = (v: number | undefined) => (v === undefined ? '–' : t('qos.ms', { n: Math.round(v) }));
  const speed = (bps: number) => t('qos.mbps', { n: mbit(bps) });

  // Gauge: a 270° arc, full at 1000 Mbit/s (or the line's speed when faster).
  const gauge = $derived.by(() => {
    const r = test.data?.state === 'running' ? test.data.live?.down_bps : lastMain?.down_bps;
    const v = r ?? 0;
    const max = Math.max(1000, Math.ceil(mbit(v) / 100) * 100);
    return { value: mbit(v), max, frac: Math.min(1, mbit(v) / max) };
  });
  const ARC = 2 * Math.PI * 90 * 0.75;

  let starting = $state(false);
  async function runTest() {
    starting = true;
    const r = await backend.speedtest.start(main ? { iface: main.iface } : undefined);
    starting = false;
    if (r.ok) test.data = r.data;
    else toast({ tone: 'danger', title: t('qos.test.failed'), body: describeError(r.error).reason });
  }
  async function cancelTest() {
    const r = await backend.speedtest.cancel();
    if (r.ok) test.data = r.data;
  }

  const dataSize = (b: number) => (b >= 1e9 ? t('qos.gb', { n: Math.round(b / 1e8) / 10 }) : formatSize(b));
  const noteFor = (r: SpeedtestResult) => t(r.sqm ? 'qos.tests.on' : 'qos.tests.off');
</script>

{#if settings.status === 'loading' && !settings.data}
  <LoadingSkeleton shape="grid" count={4} what={t('qos.what')} />
{:else if !settings.data}
  {#if settings.error}
    <ErrorBanner
      error={settings.error}
      what={t('qos.what')}
      reassure
      at={settings.failedAt}
      retrying={settings.refreshing}
      onRetry={settings.reload}
    />
  {/if}
{:else}
  <div class="head">
    <h2 class="title">{t(sqmMissing ? 'qos.head.missing' : on ? 'qos.head.on' : 'qos.head.off')}</h2>
    {#if latest?.grade}
      <Badge tone={gradeTone(latest.grade)}>{t('qos.head.grade', { grade: latest.grade })}</Badge>
    {/if}
  </div>

  <div class="grid">
    <div class="w7">
      <FeatureGate feature="sqm">
        <Card
          title={t('qos.queue.title')}
          meta={main ? t('qos.queue.meta', { line: lineName(main.iface) }) : undefined}
        >
          {#if sqmCfg.error && !sqmCfg.data}
            <ErrorBanner error={sqmCfg.error} what={t('qos.queue.what')} onRetry={sqmCfg.reload} />
          {:else if form && queue}
            <Toggle
              size="lg"
              label={t('qos.queue.toggle')}
              description={t('qos.queue.toggleText')}
              checked={form.enabled}
              disabled={saving}
              onchange={(e) => toggle((e.currentTarget as HTMLInputElement).checked)}
            />
            <div class="row">
              <div class="row-text">
                <strong>{t('qos.speeds.title')}</strong>
                <span class="muted small">{t('qos.speeds.text')}</span>
              </div>
              <div class="pair">
                <TextField
                  label={t('qos.speeds.down')}
                  bind:value={form.down}
                  suffix={t('qos.unit')}
                  inputmode="decimal"
                  hint={t('qos.speeds.hint')}
                  error={errors.down ? t(`qos.error.${errors.down}`) : undefined}
                />
                <TextField
                  label={t('qos.speeds.up')}
                  bind:value={form.up}
                  suffix={t('qos.unit')}
                  inputmode="decimal"
                  hint={t('qos.speeds.hint')}
                  error={errors.up ? t(`qos.error.${errors.up}`) : undefined}
                />
              </div>
            </div>
            <div class="row">
              <div class="row-text">
                <strong>{t('qos.qdisc.title')}</strong>
                <span class="muted small">{t('qos.qdisc.text')}</span>
              </div>
              <Select
                class="pick"
                label={t('qos.qdisc.title')}
                options={QDISCS.map((q) => ({ value: q, label: t(`qos.qdisc.${q}`) }))}
                bind:value={form.qdisc}
              />
            </div>
            <div class="row">
              <div class="row-text">
                <strong>{t('qos.link.title')}</strong>
                <span class="muted small">{t('qos.link.text')}</span>
              </div>
              <Select
                class="pick"
                label={t('qos.link.title')}
                options={LINK_LAYERS.map((l) => ({ value: l, label: t(`qos.link.${l}`) }))}
                bind:value={form.link}
              />
            </div>
            {#if otherQueue}
              <p class="info">
                <Icon name="info" size={18} />
                <span>{t('qos.queue.other', otherQueue)}</span>
              </p>
            {/if}
            {#if saveError}<p class="error" role="alert">{saveError}</p>{/if}
            <div class="actions">
              <Button
                variant="primary"
                disabled={saving || !pending.length || Object.keys(errors).length > 0}
                onclick={save}
              >
                {t('qos.save')}
              </Button>
              {#if pending.length}<span class="muted small">{t('qos.unsaved')}</span>{/if}
            </div>
            <details>
              <summary>{t('qos.advanced')}</summary>
              <pre class="mono">{`/etc/config/sqm › queue '${queue.section ?? `orbo_${queue.device}`}'\n` +
                  Object.entries((queue.section && sqmCfg.data?.[queue.section]) || {})
                    .filter(([k]) => !k.startsWith('.'))
                    .map(([k, v]) => `option ${k} '${v}'`)
                    .join('\n')}</pre>
            </details>
          {/if}
        </Card>
      </FeatureGate>
    </div>

    <div class="w5 stack">
      <Card title={t('qos.bloat.title')} meta={latest ? when(latest.ts) : undefined}>
        {#if latest?.grade}
          <div class="bloat">
            <span class={['grade', gradeTone(latest.grade)]}>{latest.grade}</span>
            <div class="bloat-text">
              <strong class="big num">{t('qos.bloat.extra', { n: Math.round(latest.bloat_ms ?? 0) })}</strong>
              <span class="muted small">{t('qos.bloat.under')}</span>
              <span class="small">{t(`qos.bloat.grade${latest.grade}`)}</span>
            </div>
          </div>
          <div class="compare">
            <div class="cmp">
              <span class="small">
                {t('qos.bloat.with')}
                <strong class="num">
                  {ba.with
                    ? t('qos.bloat.value', {
                        n: Math.round(ba.with.bloat_ms ?? 0),
                        grade: ba.with.grade ?? '–',
                      })
                    : '–'}
                </strong>
              </span>
              <Meter
                value={Math.min(100, ba.with?.bloat_ms ?? 0)}
                tone="success"
                label={t('qos.bloat.withLabel', { n: Math.round(ba.with?.bloat_ms ?? 0) })}
              />
            </div>
            <div class="cmp">
              <span class="small">
                {t('qos.bloat.without')}
                <strong class="num">
                  {ba.without
                    ? t('qos.bloat.value', {
                        n: Math.round(ba.without.bloat_ms ?? 0),
                        grade: ba.without.grade ?? '–',
                      })
                    : '–'}
                </strong>
              </span>
              <Meter
                value={Math.min(100, ba.without?.bloat_ms ?? 0)}
                tone="warning"
                label={t('qos.bloat.withoutLabel', { n: Math.round(ba.without?.bloat_ms ?? 0) })}
              />
            </div>
          </div>
          <p class="muted tiny">
            {ba.without
              ? t('qos.bloat.note', {
                  date: new Date(ba.without.ts * 1000).toLocaleDateString([], {
                    day: 'numeric',
                    month: 'short',
                  }),
                })
              : t('qos.bloat.noteNone')}
          </p>
        {:else}
          <p class="muted small">{t('qos.bloat.empty')}</p>
        {/if}
      </Card>

      <Card title={t('qos.prio.title')}>
        <div class="prio">
          <span class="prio-ico"><Icon name="clients" size={18} /></span>
          <div class="row-text">
            <strong>{t('qos.prio.fair')}</strong>
            <span class="muted small">{t('qos.prio.text')}</span>
          </div>
        </div>
      </Card>
    </div>

    <div class="w5">
      <Card
        title={t('qos.test.title')}
        meta={lastMain
          ? t('qos.test.meta', { when: when(lastMain.ts), line: lineName(lastMain.iface) })
          : undefined}
      >
        <div class="gauge" role="img" aria-label={t('qos.test.gauge', { n: gauge.value })}>
          <svg viewBox="0 0 220 220" aria-hidden="true">
            <circle
              class="track"
              cx="110"
              cy="110"
              r="90"
              stroke-dasharray="{ARC} 999"
              transform="rotate(135 110 110)"
            />
            <circle
              class="fill"
              cx="110"
              cy="110"
              r="90"
              stroke-dasharray="{ARC * gauge.frac} 999"
              transform="rotate(135 110 110)"
            />
          </svg>
          <div class="gauge-text">
            <strong class="num">{gauge.value}</strong>
            <span class="muted small">{t('qos.test.down')}</span>
          </div>
          <span class="g0 muted tiny">0</span>
          <span class="g1 muted tiny num">{gauge.max}</span>
        </div>
        {#if lastMain}
          <div class="stats">
            <Stat label={t('qos.test.download')} value={speed(lastMain.down_bps)} />
            <Stat label={t('qos.test.upload')} value={speed(lastMain.up_bps)} />
            <Stat label={t('qos.test.idle')} value={ms(lastMain.idle_ms)} sub={t('qos.test.idleSub')} />
            <Stat label={t('qos.test.loaded')} value={ms(lastMain.loaded_ms)} sub={t('qos.test.loadedSub')} />
          </div>
        {/if}
        {#if test.data?.state === 'running'}
          <div class="running" aria-live="polite">
            <Meter value={test.data.progress} label={t('qos.test.progress')} />
            <span class="small">{t(`qos.test.phase.${test.data.phase ?? 'starting'}`)}</span>
            <Button variant="secondary" size="sm" onclick={cancelTest}>{t('qos.test.cancel')}</Button>
          </div>
        {:else}
          <div class="actions">
            <Button variant="primary" icon="qos" disabled={starting} onclick={runTest}>
              {t('qos.test.run')}
            </Button>
            {#if test.data}
              <span class="muted small">
                {t('qos.test.uses', { server: test.data.server, size: dataSize(test.data.estimate.bytes) })}
              </span>
            {/if}
          </div>
          {#if test.data?.state === 'failed'}
            <p class="error" role="alert">{t('qos.test.failedRun')}</p>
          {/if}
        {/if}
      </Card>
    </div>

    <div class="w7">
      <Card title={t('qos.tests.title')} meta={t('qos.tests.meta')}>
        {#if results.length}
          <!-- Scrolls sideways when the columns do not fit: focusable so the keyboard can scroll it. -->
          <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
          <div class="table-wrap" tabindex="0" role="region" aria-label={t('qos.tests.title')}>
            <table class="tests">
              <thead>
                <tr>
                  <th scope="col">{t('qos.tests.when')}</th>
                  <th scope="col">{t('qos.tests.line')}</th>
                  <th scope="col" class="r">{t('qos.tests.down')}</th>
                  <th scope="col" class="r">{t('qos.tests.up')}</th>
                  <th scope="col" class="r">{t('qos.tests.idle')}</th>
                  <th scope="col" class="r">{t('qos.tests.loaded')}</th>
                  <th scope="col">{t('qos.tests.grade')}</th>
                </tr>
              </thead>
              <tbody>
                {#each results.slice(0, 5) as r (r.ts)}
                  <tr>
                    <td class="when">
                      <strong>{when(r.ts)}</strong><br /><span class="muted tiny">{noteFor(r)}</span>
                    </td>
                    <td>
                      <RoleTag role={r.iface === 'wan2' ? 'wan2' : 'wan'}>
                        {t(`role.${r.iface === 'wan2' ? 'wan2' : 'wan'}`)}
                      </RoleTag>
                      {lineName(r.iface)}
                    </td>
                    <td class="r num">{speed(r.down_bps)}</td>
                    <td class="r num">{speed(r.up_bps)}</td>
                    <td class="r num">{ms(r.idle_ms)}</td>
                    <td class="r num">{ms(r.loaded_ms)}</td>
                    <td>
                      {#if r.grade}<Badge tone={gradeTone(r.grade)}>{r.grade}</Badge>{/if}
                    </td>
                  </tr>
                {/each}
              </tbody>
            </table>
          </div>
          <p class="muted tiny">{t('qos.tests.note')}</p>
        {:else}
          <p class="muted small">{t('qos.tests.empty')}</p>
        {/if}
      </Card>
    </div>
  </div>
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
  .stack {
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
  @container page (min-width: 1000px) {
    .w7 {
      grid-column: span 7;
    }
    .w5 {
      grid-column: span 5;
    }
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    gap: 12px 24px;
    align-items: flex-start;
    padding: 14px 0;
    border-top: 1px solid var(--border);
  }
  .row-text {
    flex: 1 1 220px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .pair {
    flex: 1 1 300px;
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 10px;
  }
  .row :global(.pick) {
    flex: 1 1 260px;
  }
  .row :global(.pick .label) {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
    white-space: nowrap;
  }
  .info {
    display: flex;
    gap: 10px;
    align-items: flex-start;
    margin: 0;
    padding: 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-size: 13px;
    line-height: 18px;
    color: var(--ink);
  }
  .info :global(svg) {
    color: var(--accent-ink);
    flex-shrink: 0;
  }
  .error {
    margin: 0;
    color: var(--danger);
    font-size: 13px;
  }
  .actions {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 10px 14px;
  }
  .muted {
    color: var(--ink-muted);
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
  .bloat {
    display: flex;
    gap: 16px;
    align-items: center;
  }
  .grade {
    width: 72px;
    height: 72px;
    flex-shrink: 0;
    border-radius: var(--radius-lg);
    display: flex;
    align-items: center;
    justify-content: center;
    font-size: 40px;
    font-weight: 700;
    background: var(--surface-sunken);
    color: var(--ink);
  }
  .grade.success {
    background: var(--success-tint);
    color: var(--success);
  }
  .grade.warning {
    background: var(--warning-tint);
    color: var(--warning);
  }
  .grade.danger {
    background: var(--danger-tint);
    color: var(--danger);
  }
  .bloat-text {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  .big {
    font-size: 24px;
    line-height: 30px;
  }
  .compare {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .cmp {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .prio {
    display: flex;
    gap: 12px;
    align-items: flex-start;
  }
  .prio-ico {
    width: 36px;
    height: 36px;
    flex-shrink: 0;
    border-radius: var(--radius-md);
    background: var(--accent-tint);
    color: var(--accent-ink);
    display: flex;
    align-items: center;
    justify-content: center;
  }
  .gauge {
    position: relative;
    width: 220px;
    height: 200px;
    margin: 0 auto;
  }
  .gauge svg {
    width: 220px;
    height: 220px;
  }
  .gauge circle {
    fill: none;
    stroke-width: 16;
    stroke-linecap: round;
  }
  .track {
    stroke: var(--surface-sunken);
  }
  .fill {
    stroke: var(--accent);
  }
  .gauge-text {
    position: absolute;
    inset: 0 0 20px;
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
  }
  .gauge-text strong {
    font-size: 40px;
    line-height: 44px;
  }
  .g0,
  .g1 {
    position: absolute;
    bottom: 4px;
  }
  .g0 {
    left: 36px;
  }
  .g1 {
    right: 26px;
  }
  .stats {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 10px;
  }
  .running {
    display: flex;
    flex-direction: column;
    gap: 8px;
    align-items: flex-start;
  }
  .running :global(.meter) {
    width: 100%;
  }
  .table-wrap {
    overflow-x: auto;
  }
  .tests {
    width: 100%;
    border-collapse: collapse;
    font-size: 13px;
  }
  .tests th,
  .tests td {
    text-align: left;
    padding: 8px;
    border-bottom: 1px solid var(--border);
    white-space: nowrap;
  }
  .tests th {
    font-size: 12px;
    font-weight: 600;
    color: var(--ink-muted);
  }
  .tests .r {
    text-align: right;
  }
  .tests .when {
    white-space: normal;
    min-width: 120px;
  }
  details summary {
    cursor: pointer;
    font-size: 13px;
    font-weight: 500;
    min-height: 44px;
    display: flex;
    align-items: center;
  }
  .mono {
    margin: 8px 0 0;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-family: var(--font-mono);
    font-size: 12px;
    line-height: 18px;
    white-space: pre-wrap;
    overflow-wrap: anywhere;
  }
</style>
