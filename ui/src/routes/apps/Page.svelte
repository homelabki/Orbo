<!--
  @component
  Apps (#78): which apps use the internet today and over the last 7 days, from netifyd through
  `orbo.apps`. The on/off switch is direct (not safe apply): netifyd only watches traffic, it changes
  nothing on the network. Everything stays on the router (Orbo's local-only netifyd.conf); if the conf on
  disk is not local-only, a warning offers to write it again. Without netifyd the install card shows.
-->
<script lang="ts">
  import { backend, type AppsStatus } from '$api';
  import { t } from '$i18n';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import EmptyState from '$lib/components/EmptyState.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import FeatureGate from '$lib/states/FeatureGate.svelte';
  import { describeError } from '$lib/states/describe';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import { appRows, bytes, dayLabel, dayTotals, deviceRows, headline, pct, total, weekTotals } from './model';

  const status = resource(() => backend.apps.status(), { poll: 60_000 });
  const clients = resource(() => backend.clients.list(), { poll: 120_000 });

  const s = $derived(status.data);
  const rows = $derived(s ? appRows(s.apps) : []);
  const week = $derived(s ? weekTotals(s.days) : []);
  const weekTop = $derived(Math.max(0, ...week.map(total)));
  const weekSum = $derived(s ? dayTotals(s.days).reduce((a, b) => a + b, 0) : 0);
  const todaySum = $derived(s ? s.apps.reduce((a, x) => a + total(x), 0) : 0);
  let open = $state<string | null>(null);
  let busy = $state(false);

  const time = (ts: number) =>
    new Date(ts * 1000).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });

  async function setEnabled(on: boolean, fix = false) {
    busy = true;
    const r = await backend.apps.setEnabled(on);
    busy = false;
    if (r.ok) {
      status.data = r.data;
      toast({
        tone: 'success',
        title: t(fix ? 'apps.localFixed' : on ? 'apps.onToast' : 'apps.offToast'),
      });
    } else {
      toast({ tone: 'danger', title: t('apps.failed'), body: describeError(r.error).reason });
      await status.reload();
    }
  }

  async function reset() {
    busy = true;
    const r = await backend.apps.reset();
    busy = false;
    if (r.ok) {
      status.data = r.data;
      open = null;
      toast({ tone: 'success', title: t('apps.resetToast') });
    } else toast({ tone: 'danger', title: t('apps.failed'), body: describeError(r.error).reason });
  }

  const devicesOf = (st: AppsStatus, id: string) => {
    const app = st.apps.find((a) => a.id === id);
    return app ? deviceRows(app, clients.data) : [];
  };
</script>

<FeatureGate feature="netifyd" learnMore="https://openwrt.org/packages/pkgdata/netifyd">
  {#if status.status === 'loading' && !s}
    <LoadingSkeleton shape="grid" count={3} what={t('apps.what')} />
  {:else if !s}
    {#if status.error}
      <ErrorBanner
        error={status.error}
        what={t('apps.what')}
        reassure
        at={status.failedAt}
        retrying={status.refreshing}
        onRetry={status.reload}
      />
    {/if}
  {:else}
    <div class="head">
      <h2 class="title">{s.enabled ? headline(s) : t('apps.headline.off')}</h2>
    </div>

    {#if status.error}
      <ErrorBanner
        error={status.error}
        what={t('apps.what')}
        at={status.failedAt}
        retrying={status.refreshing}
        onRetry={status.reload}
      />
    {/if}

    <div class="grid">
      <div class="w8">
        <Card
          title={t('apps.today.title')}
          meta={s.enabled && s.since ? t('apps.today.meta', { time: time(s.since) }) : undefined}
        >
          {#if !s.enabled}
            <EmptyState icon="apps" title={t('apps.off.title')} body={t('apps.off.body')} />
          {:else if rows.length === 0}
            <EmptyState icon="apps" title={t('apps.empty.title')} body={t('apps.empty.body')} />
          {:else}
            <p class="legend muted tiny">
              <span class="key down"></span>{t('apps.down')}
              <span class="key up"></span>{t('apps.up')}
              <span class="sep">·</span>{t('apps.today.total', { value: bytes(todaySum) })}
            </p>
            <ul class="apps" aria-label={t('apps.today.list')}>
              {#each rows as r (r.id)}
                <li>
                  <button
                    type="button"
                    class="app"
                    aria-expanded={open === r.id}
                    aria-controls="devs-{r.id}"
                    onclick={() => (open = open === r.id ? null : r.id)}
                  >
                    <span class="name">{r.name}</span>
                    <span class="num value">{bytes(r.rx + r.tx)}</span>
                    <span class="bars" aria-hidden="true">
                      <span class="bar down" style:width="{r.rxBar}%"></span>
                      <span class="bar up" style:width="{r.txBar}%"></span>
                    </span>
                    <span class="muted tiny sub">
                      {t('apps.row.sub', { down: bytes(r.rx), up: bytes(r.tx) })}
                    </span>
                    <span class="chev">
                      <Icon name={open === r.id ? 'chevron-down' : 'chevron-right'} size={16} />
                    </span>
                  </button>
                  {#if open === r.id}
                    {@const devs = devicesOf(s, r.id)}
                    <div id="devs-{r.id}" class="devs">
                      {#if devs.length}
                        <table>
                          <caption class="sr">{t('apps.devices.caption', { app: r.name })}</caption>
                          <thead>
                            <tr>
                              <th scope="col">{t('apps.devices.device')}</th>
                              <th scope="col" class="r">{t('apps.down')}</th>
                              <th scope="col" class="r">{t('apps.up')}</th>
                              <th scope="col" class="share">
                                <span class="muted">{t('apps.devices.share')}</span>
                              </th>
                            </tr>
                          </thead>
                          <tbody>
                            {#each devs as d (d.mac)}
                              <tr>
                                <td><strong>{d.name}</strong></td>
                                <td class="r num">{bytes(d.rx)}</td>
                                <td class="r num">{bytes(d.tx)}</td>
                                <td class="share">
                                  <Meter
                                    value={d.share}
                                    label={t('apps.devices.shareOf', { name: d.name, app: r.name })}
                                  />
                                </td>
                              </tr>
                            {/each}
                          </tbody>
                        </table>
                      {:else}
                        <p class="muted small">{t('apps.devices.none')}</p>
                      {/if}
                    </div>
                  {/if}
                </li>
              {/each}
            </ul>
            {#if s.updated}
              <p class="muted tiny">{t('apps.updated', { time: time(s.updated) })}</p>
            {/if}
          {/if}
        </Card>
      </div>

      <div class="w4 stack">
        <Card title={t('apps.card.title')}>
          <Toggle
            label={t('apps.toggle')}
            description={t('apps.toggleText')}
            checked={s.enabled}
            disabled={busy}
            onchange={(e) => setEnabled((e.currentTarget as HTMLInputElement).checked)}
          />
          <p class="local">
            <Icon name="home" size={16} />
            <span><strong>{t('apps.local.title')}</strong> {t('apps.local.body')}</span>
          </p>
          {#if s.enabled && !s.local_only}
            <Banner tone="warning" title={t('apps.notLocal.title')}>
              {t('apps.notLocal.body')}
              {#snippet actions()}
                <Button size="sm" onclick={() => setEnabled(true, true)} disabled={busy}>
                  {t('apps.notLocal.fix')}
                </Button>
              {/snippet}
            </Banner>
          {/if}
          {#if s.enabled && !s.running}
            <Banner tone="warning">{t('apps.notRunning')}</Banner>
          {/if}
          <p class="muted tiny">{t('apps.approx')}</p>
          <div class="row">
            <Button size="sm" icon="refresh" onclick={reset} disabled={busy || weekSum === 0}>
              {t('apps.reset')}
            </Button>
          </div>
        </Card>

        <Card title={t('apps.week.title')} meta={weekSum ? bytes(weekSum) : undefined}>
          {#if week.length}
            <ol class="week">
              {#each week as w (w.id)}
                <li>
                  <div class="week-head">
                    <span>{w.name}</span>
                    <strong class="num">{bytes(total(w))}</strong>
                  </div>
                  <Meter value={pct(total(w), weekTop)} label={t('apps.week.share', { name: w.name })} />
                </li>
              {/each}
            </ol>
            <p class="muted tiny">
              {t('apps.week.span', { from: dayLabel(s.days[0]!.day), to: t('apps.week.today') })}
            </p>
          {:else}
            <p class="muted small">{t('apps.week.none')}</p>
          {/if}
        </Card>
      </div>
    </div>
  {/if}
</FeatureGate>

<style>
  .head {
    display: flex;
    align-items: center;
    gap: 12px 16px;
    margin-bottom: 16px;
  }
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
    .w8 {
      grid-column: span 8;
    }
    .w4 {
      grid-column: span 4;
    }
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
    line-height: 17px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .legend {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 6px;
    margin-bottom: 4px;
  }
  .key {
    display: inline-block;
    width: 10px;
    height: 10px;
    border-radius: 2px;
  }
  .key.up {
    margin-left: 8px;
  }
  .sep {
    margin: 0 2px;
  }
  .down {
    background: var(--chart-1);
  }
  .up {
    background: var(--chart-2);
  }
  .apps,
  .week {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .apps > li {
    border-bottom: 1px solid var(--border);
  }
  .app {
    all: unset;
    box-sizing: border-box;
    width: 100%;
    display: grid;
    grid-template-columns: minmax(0, 1fr) auto 20px;
    grid-template-areas:
      'name value chev'
      'bars bars chev'
      'sub sub chev';
    gap: 4px 12px;
    align-items: center;
    padding: 10px 4px;
    min-height: 44px;
    cursor: pointer;
    border-radius: var(--radius-md);
  }
  .app:hover {
    background: var(--surface-sunken);
  }
  .app:focus-visible {
    outline: 2px solid var(--accent);
    outline-offset: 2px;
  }
  .name {
    grid-area: name;
    font-weight: 500;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .value {
    grid-area: value;
    font-weight: 600;
  }
  .bars {
    grid-area: bars;
    display: flex;
    height: 8px;
    border-radius: 4px;
    overflow: hidden;
    background: var(--surface-sunken);
  }
  .bar {
    display: block;
    height: 100%;
  }
  .sub {
    grid-area: sub;
  }
  .chev {
    grid-area: chev;
    color: var(--ink-muted);
    display: inline-flex;
  }
  .devs {
    padding: 0 4px 12px;
    overflow-x: auto;
  }
  table {
    width: 100%;
    border-collapse: collapse;
    font-size: 13px;
  }
  th,
  td {
    text-align: left;
    padding: 6px 8px;
    border-bottom: 1px solid var(--border);
    white-space: nowrap;
  }
  th {
    font-weight: 600;
    color: var(--ink-muted);
    font-size: 12px;
  }
  td:first-child {
    white-space: normal;
  }
  .r {
    text-align: right;
  }
  .share {
    width: 100px;
    min-width: 70px;
  }
  .sr {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
    white-space: nowrap;
  }
  .local {
    display: flex;
    gap: 8px;
    align-items: flex-start;
    margin: 12px 0;
    padding: 10px 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
    font-size: 13px;
    line-height: 19px;
  }
  .local :global(svg) {
    flex: none;
    margin-top: 2px;
    color: var(--success);
  }
  .row {
    display: flex;
    gap: 8px;
    margin-top: 12px;
  }
  .week li {
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding: 8px 0;
    border-bottom: 1px solid var(--border);
  }
  .week-head {
    display: flex;
    justify-content: space-between;
    gap: 8px;
    font-size: 13px;
  }
</style>
