<!--
  @component
  Dashboard (#36): status sentence with live download and upload, quick toggles, the network map strip,
  throughput over the last hour, each uplink, the ports and the busiest devices today (one card, #289),
  router health and alerts.
  Live values refresh every 2 s; tiles keep their size while loading so nothing shifts.
-->
<script lang="ts">
  import { dayMonth } from '$lib/dates';
  import { untrack } from 'svelte';
  import { backend, type TemperatureSensor, type WanStatus } from '$api';
  import { t } from '$i18n';
  import WantedPackages from '$lib/states/WantedPackages.svelte'; // router packages (#403)
  import AreaChart from '$lib/components/AreaChart.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Logo from '$lib/components/Logo.svelte';
  import Meter from '$lib/components/Meter.svelte';
  import PortPanel, { type Port } from '$lib/components/PortPanel.svelte';
  import RoleTag, { type Role } from '$lib/components/RoleTag.svelte';
  import Skeleton from '$lib/components/Skeleton.svelte';
  import Stat from '$lib/components/Stat.svelte';
  import { href } from '$lib/router.svelte';
  import Segmented from '$lib/components/Segmented.svelte';
  import { Resource, resource } from '$lib/states/resource.svelte';
  import {
    LiveWindow,
    RateMeter,
    activeUplinks,
    alertTag,
    alertTone,
    bits,
    duration,
    eventText,
    health as readHealth,
    hottest,
    hourLabels,
    linkLine,
    mbpsPair,
    mib,
    portUse,
    quietEvent,
    seriesMbps,
    shownUplinks,
    summary,
    uplinkName,
    uplinkState,
    when,
  } from './model';
  import QuickControls from './QuickControls.svelte';
  // connection quality (#254)
  import { buckets, lines as qualityLines, stats as qualityStats, within } from '../internet/quality';
  import { ifaceName } from '$lib/uplinks';
  import { upstreamOf } from '../internet/mode'; // access point mode (#345)
  import Waiting from '../clients/Waiting.svelte'; // device approval (#358)
  import { panelPort } from '../setup/ports/roles';
  import { switchMode } from '$lib/switch-mode.svelte'; // switch mode (#401)

  const sw = $derived(switchMode.on); // #401: no uplink, no internet traffic of its own
  const LIVE = 2000;
  const wan = resource(() => backend.wan.status(), { poll: 10_000 });
  const devices = resource(() => backend.network.devices(), { poll: LIVE, connection: null });
  const clients = resource(() => backend.clients.list(), { poll: 10_000, connection: null });
  const traffic = resource(() => backend.traffic.summary({ limit: 6 }), { poll: 30_000, connection: null });
  // Throughput card (#311): Live (device counters every second, default), 1 h (per minute), 24 h (per 5 min).
  // The two series load only while their view is shown.
  type View = 'live' | '1h' | '24h';
  let view = $state<View>('live');
  const hour = new Resource(() => backend.traffic.series({ scope: 'total', range: '1h', step: 60 }), {
    poll: 60_000,
    connection: null,
  });
  const day24 = new Resource(() => backend.traffic.series({ scope: 'total', range: '24h', step: 300 }), {
    poll: 60_000,
    connection: null,
  });
  $effect(() => {
    if (view === '1h') return hour.start();
    if (view === '24h') return day24.start();
  });
  const ports = resource(() => backend.ports.list(), { poll: 10_000, connection: null });
  const system = resource(() => backend.system.info(), { poll: LIVE * 5, connection: null });
  const temps = resource(() => backend.maintenance.sensors(), { poll: 30_000, connection: null }); // #365
  const board = resource(() => backend.system.board(), { connection: null });
  const events = resource(() => backend.events.summary(), { poll: 60_000, connection: null });
  const mwan3 = resource(() => backend.uci.get('mwan3'), { connection: null });
  const lan = resource(() => backend.network.interfaces(), { poll: 60_000, connection: null });
  const quality = resource(() => backend.wan.quality(), { poll: 60_000, connection: null }); // #254
  // access point mode (#345): the role, and the upstream router from the LAN bridge's lease.
  const orbo = resource(() => backend.uci.get('orbo'), { connection: null });

  const approval = resource(() => backend.approval.status(), { poll: 60_000, connection: null }); // #358

  // ── live rate ──
  const meter = new RateMeter();
  // Live chart (#311): the last LIVE_WINDOW readings, browser memory only.
  const window_ = new LiveWindow();
  let liveChart = $state.raw<{ down: number[]; up: number[] } | null>(null);
  let rate = $state.raw<{ down: number; up: number } | null>(null);
  const wanDevices = $derived(
    (wan.data ? activeUplinks(wan.data) : []).map((u) => u.device).filter((d): d is string => !!d),
  );
  // Per uplink and on the LAN side, for the network map and the uplink card (#199).
  const meters: Record<string, RateMeter> = {}; // not reactive: written in the effect
  const lanMeter = new RateMeter();
  let rates = $state.raw<Record<string, { down: number; up: number }>>({});
  let lanRate = $state.raw<{ down: number; up: number } | null>(null);
  const lanIface = $derived(lan.data?.find((i) => i.interface === 'lan'));
  // The bridge counts every home network on it; else the LAN interface's own device.
  const lanDevice = $derived(
    ['br-lan', 'switch'].find((d) => devices.data?.[d]?.statistics) ??
      lanIface?.l3_device ??
      lanIface?.device,
  );
  const perUplink: Record<string, { down: number; up: number }> = {};
  $effect(() => {
    const d = devices.data;
    if (!d) return;
    const at = Date.now();
    if (wanDevices.length) {
      const r = meter.update(d, wanDevices, at);
      if (r) {
        rate = r;
        if (untrack(() => view) === 'live') {
          window_.push(at, r);
          liveChart = window_.values();
        }
      }
    }
    for (const u of wan.data?.uplinks ?? []) {
      if (!u.device) continue;
      const r = (meters[u.interface] ??= new RateMeter()).update(d, [u.device], at);
      if (r) perUplink[u.interface] = r;
      else if (!d[u.device]?.statistics) delete perUplink[u.interface];
    }
    rates = { ...perUplink };
    if (lanDevice) {
      // Seen from the router: what it sends on the LAN (tx) is what devices download.
      const r = lanMeter.update(d, [lanDevice], at);
      if (r) lanRate = { down: r.up, up: r.down };
    }
  });
  // Until two readings exist, the per-minute rate from the traffic counters.
  const live = $derived(
    rate ?? (traffic.data ? { down: traffic.data.rate.down * 8, up: traffic.data.rate.up * 8 } : null),
  );
  const capacity = $derived(
    wan.data
      ? activeUplinks(wan.data).reduce(
          (a, u) => ({ down: a.down + (u.speed?.down ?? 0), up: a.up + (u.speed?.up ?? 0) }),
          { down: 0, up: 0 },
        )
      : null,
  );

  // Outside dual WAN, an unused uplink going down is not an alert (#217).
  const alerts = $derived(events.data?.alerts.filter((a) => !quietEvent(a, wan.data)));
  const sum = $derived(
    summary(
      wan.data,
      clients.data,
      alerts,
      orbo.data?.mesh?.role === 'ap' || sw ? { ...upstreamOf(lan.data), switch: sw } : undefined,
    ),
  );
  const now = $derived(system.data?.localtime ?? Math.floor(Date.now() / 1000));

  // ── chart ──
  // Live (#311): one reading per second while it is shown (2 s otherwise), the last LIVE_WINDOW in memory.
  // Back to Live after a while, the window starts a fresh line at the next reading (LIVE_GAP).
  $effect(() => devices.setPoll(view === 'live' ? 1000 : LIVE));
  const period = $derived(t(`dashboard.throughput.meta.${view}`));
  const liveLabels = [3, 2, 1].map((n) => t('dashboard.throughput.minAgo', { n })).concat(t('dashboard.now'));
  const chart = $derived.by(() => {
    if (view === 'live') return liveChart ? { ...liveChart, labels: liveLabels } : null;
    const s = view === '1h' ? hour.data : day24.data;
    if (!s || !s.down.length) return null;
    // The series is in UTC seconds; `now` (system localtime) is shifted by the time zone, which made the
    // running bucket's rate drop (east of UTC) or spike (west). Use the UTC clock here.
    const m = seriesMbps(s, Math.floor(Date.now() / 1000));
    return { ...m, labels: hourLabels(s) };
  });

  // ── map strip ──
  const uplinks = $derived(wan.data ? shownUplinks(wan.data) : []);
  /** Live rate of one uplink: its own counters, else the total when it is the only active one. */
  const rateOf = (u: WanStatus) => {
    if (rates[u.interface]) return rates[u.interface]!;
    const act = wan.data ? activeUplinks(wan.data) : [];
    return act.length === 1 && act[0] === u ? live : null;
  };
  const online = $derived(clients.data?.filter((c) => c.online) ?? []);
  const wifiN = $derived(online.filter((c) => c.connection.type === 'wifi').length);
  const wiredN = $derived(online.filter((c) => c.connection.type === 'wired').length);
  const lanIp = $derived(lanIface?.['ipv4-address']?.[0]?.address);
  const roleOf = (u: WanStatus): Role => (u.interface === 'wan2' ? 'wan2' : 'wan');
  const stateOf = (u: WanStatus) => uplinkState(u, ports.data, wan.data);
  // An uplink not in use (the setup chose another one) is a muted line, not a red one (#199).
  const lineOf = (u: WanStatus) => {
    const st = stateOf(u);
    if (st.tone === 'success') return 'solid';
    return st.tone === 'warning' ? 'dashed' : st.tone === 'neutral' ? 'idle' : 'down';
  };
  const lineLabel = (u: WanStatus) => {
    const st = stateOf(u);
    const r = st.tone === 'success' ? rateOf(u) : null;
    if (r) return t('dashboard.map.uplinkRate', { name: uplinkName(u), down: bits(r.down), up: bits(r.up) });
    return t('dashboard.map.uplinkState', { name: uplinkName(u), state: t(st.key).toLowerCase() });
  };

  // ── internet card ──
  const tracked = $derived.by(() => {
    const c = mwan3.data;
    if (!c) return null;
    const i = Object.values(c).find((s) => s['.type'] === 'interface' && s.track_ip);
    if (!i) return null;
    const ips = Array.isArray(i.track_ip) ? i.track_ip : [String(i.track_ip)];
    return t('dashboard.wan.health', {
      ips: ips.join(t('dashboard.status.and')),
      s: String(i.interval ?? 5),
    });
  });

  // ── connection quality (#254): the last 24 hours of each line, the latency as a sparkline ──
  const day = $derived.by(() => {
    const q = quality.data;
    if (!q?.enabled || !wan.data) return [];
    const to = (q.updated ?? 0) + 60;
    return qualityLines(q, wan.data).flatMap((l) => {
      const samples = within(l.samples, to - 86400, to);
      if (!samples.length) return [];
      const s = qualityStats(samples, l.id);
      const ms = (v?: number) => (v === undefined ? '—' : t('unit.ms', { n: v }));
      return [
        {
          id: l.id,
          name: l.id === 'internet' ? t('internet.quality.internet') : ifaceName(l.id, wan.data),
          figures: t('dashboard.quality.figures', {
            ms: ms(s.ms),
            jitter: ms(s.jitter),
            loss: s.loss === undefined ? '—' : t('unit.pct', { n: s.loss }),
          }),
          outages: s.outages
            ? t(s.outages === 1 ? 'dashboard.quality.outage' : 'dashboard.quality.outages', {
                n: s.outages,
                duration: t('internet.quality.minutes', { n: Math.max(1, s.outageMinutes) }),
              })
            : t('dashboard.quality.none'),
          bad: s.outages > 0,
          spark: buckets(samples, to - 86400, to, 96).ms,
        },
      ];
    });
  });

  // ── ports ──
  const panel = $derived<Port[]>((ports.data ?? []).map((p) => ({ ...panelPort(p), note: portUse(p) })));
  const inUse = $derived((ports.data ?? []).filter((p) => p.carrier).length);

  // ── busiest ──
  const top = $derived.by(() => {
    const list = traffic.data?.clients ?? [];
    const max = Math.max(1, ...list.map((c) => c.day.down + c.day.up));
    return list.map((c) => {
      const k = clients.data?.find((x) => x.mac === (c.mac ?? '').toUpperCase() || x.ipv4 === c.ip);
      const bytes = c.day.down + c.day.up;
      return {
        id: c.id,
        mac: k?.mac,
        name: k?.name ?? c.ip ?? c.id,
        ip: k?.ipv4 ?? c.ip ?? '',
        bytes,
        pct: Math.round((bytes / max) * 100),
      };
    });
  });
  const gb = (b: number) =>
    b >= 1e9 ? t('unit.gb', { n: (b / 1e9).toFixed(1) }) : t('unit.mb', { n: Math.round(b / 1e6) });

  // ── health ──
  const h = $derived(system.data ? readHealth(system.data) : null);
  type Tone = 'warning' | 'danger' | undefined;
  const toneOf = (pct: number): Tone => (pct >= 95 ? 'danger' : pct >= 80 ? 'warning' : undefined);
  /** LuCI's Status › Overview memory rows, each as a share of the total. */
  const memRows = (x: NonNullable<typeof h>): { key: string; value: number; total: number; tone: Tone }[] => {
    const m = x.memory;
    const pct = (v: number) => (m.total ? (v / m.total) * 100 : 0);
    return [
      { key: 'available', value: m.available, total: m.total, tone: undefined },
      { key: 'used', value: m.used, total: m.total, tone: toneOf(pct(m.used)) },
      { key: 'buffered', value: m.buffered, total: m.total, tone: undefined },
      { key: 'cached', value: m.cached, total: m.total, tone: undefined },
      ...(m.swap ? [{ key: 'swap', value: m.swap.used, total: m.swap.total, tone: toneOf(m.swap.pct) }] : []),
    ];
  };
  // temperature (#365): nothing is shown on a router without a sensor.
  const hot = $derived(hottest(temps.data?.sensors));
  const degrees = (c: number) => t('dashboard.router.degrees', { n: Math.round(c) });
  const tempTone = (l: TemperatureSensor['level']): Tone =>
    l === 'critical' ? 'danger' : l === 'warm' ? 'warning' : undefined;
  const sinceDate = dayMonth;
</script>

{#snippet use(label: string, value: number, total: number, tone?: 'warning' | 'danger')}
  {const pct = $derived(total ? Math.round((value / total) * 100) : 0)}
  <div class="use">
    <div class="row small">
      <span>{label}</span>
      <span class="muted num push">
        {t('dashboard.router.usage', { used: mib(value), total: mib(total), pct })}
      </span>
    </div>
    <Meter value={pct} {label} {tone} />
  </div>
{/snippet}

<section class="status" aria-label={t('dashboard.status.label')}>
  <div class="status-text">
    <span><Badge tone={sum.tone}>{sum.badge}</Badge></span>
    <h2 class="display">{sum.title}</h2>
    <p class="lead">{sum.text}</p>
  </div>
  {#if !sw}<div class="now">
      <Stat
        label={t('dashboard.downNow')}
        value={live ? bits(live.down) : '—'}
        sub={capacity?.down ? t('dashboard.of', { v: bits(capacity.down) }) : ' '}
      />
      <Stat
        label={t('dashboard.upNow')}
        value={live ? bits(live.up) : '—'}
        sub={capacity?.up ? t('dashboard.of', { v: bits(capacity.up) }) : ' '}
      />
    </div>{/if}
</section>

<Waiting
  clients={clients.data}
  status={approval.data}
  onChange={() => {
    void clients.reload();
    void approval.reload();
  }}
/>

{#if !sw}<QuickControls clients={clients.data} />{/if}

<section class="map" aria-label={t('dashboard.map.label')}>
  <div class="node">
    <span class="round accent"><Icon name="internet" size={22} /></span>
    <span class="col">
      <strong>{sw ? t('ports.uplink') : t('dashboard.map.internet')}</strong>
      <span class="muted small">
        {#if sw}{upstreamOf(lan.data).gateway ?? '…'}{:else}{uplinks.length === 1
            ? t('dashboard.map.uplinkOne')
            : t('dashboard.map.uplinks', { n: uplinks.length })}{/if}
      </span>
    </span>
  </div>
  <div class="links">
    {#if sw}
      {const up = $derived(ports.data?.find((p) => p.uplink))}
      <div class="link solid plain">
        <span class="lbl lan">{up ? t('ports.port', { label: up.label }) : ' '}</span>
        <span class="line"></span>
      </div>
    {/if}
    {#each sw ? [] : uplinks as u (u.interface)}
      <div class={['link', lineOf(u), roleOf(u)]}>
        <span class="lbl">{lineLabel(u)}</span>
        <span class="line"></span>
      </div>
    {/each}
  </div>
  <div class="node router">
    <Logo size={26} cutout="var(--accent-tint)" />
    <span class="col">
      <strong>{board.data?.model ?? t('dashboard.map.router')}</strong>
      <span class="muted small num">
        {[
          sw ? upstreamOf(lan.data).address : lanIp,
          board.data ? `OpenWrt ${board.data.release.version}` : '',
        ]
          .filter(Boolean)
          .join(' · ')}
      </span>
    </span>
  </div>
  <div class="links short">
    <div class="link solid plain">
      <span class="lbl lan">
        {lanRate ? t('dashboard.map.lanRate', { down: bits(lanRate.down), up: bits(lanRate.up) }) : ' '}
      </span>
      <span class="line"></span>
    </div>
  </div>
  <a class="node" href={href('/clients')}>
    <span class="round"><Icon name="clients" size={22} /></span>
    <span class="col">
      <strong>{t('dashboard.map.devices', { n: online.length })}</strong>
      <span class="muted small">{t('dashboard.map.split', { wifi: wifiN, wired: wiredN })}</span>
    </span>
  </a>
</section>

<!-- router packages (#403) -->
<WantedPackages />

<div class="grid">
  {#if !sw}<div class="wide">
      <Card title={t('dashboard.throughput.title')} meta={period}>
        {#snippet action()}
          <Segmented
            size="sm"
            label={t('dashboard.throughput.title')}
            options={[
              { value: 'live', label: t('dashboard.throughput.live') },
              { value: '1h', label: t('dashboard.throughput.1h') },
              { value: '24h', label: t('dashboard.throughput.24h') },
            ]}
            bind:value={view}
          />
        {/snippet}
        {#if chart}
          <AreaChart
            label={t('dashboard.throughput.aria', { period: period.toLowerCase() })}
            slide={view === 'live' ? 1000 : 0}
            height={190}
            series={[
              {
                name: t('dashboard.download'),
                values: chart.down,
                current: live ? bits(live.down) : undefined,
              },
              { name: t('dashboard.upload'), values: chart.up, current: live ? bits(live.up) : undefined },
            ]}
            xLabels={chart.labels}
          />
        {:else}
          <Skeleton height="222px" />
        {/if}
      </Card>
    </div>

    <div class="narrow">
      <Card
        title={t('dashboard.wan.title')}
        meta={wan.data?.policy ? t(`dashboard.wan.policy.${wan.data.policy}`) : undefined}
      >
        {#if wan.data}
          {#each uplinks as u (u.interface)}
            {const st = $derived(stateOf(u))}
            <div class="uplink">
              <div class="row">
                <RoleTag role={roleOf(u)}>
                  {u.interface === 'wwan' ? t('dashboard.wan.wifi') : undefined}
                </RoleTag>
                <strong>
                  {u.port ? t('dashboard.wan.onPort', { name: uplinkName(u), port: u.port }) : uplinkName(u)}
                </strong>
                <span class="push"><Badge tone={st.tone}>{t(st.key)}</Badge></span>
              </div>
              <div class="facts muted small">
                <span>
                  {t('dashboard.wan.ip')}<br /><strong class="num">{u.ipv4?.address ?? '—'}</strong>
                </span>
                <span>
                  {t('dashboard.wan.speed')}<br /><strong class="num">
                    {st.tone === 'success' && rateOf(u) ? mbpsPair(rateOf(u)!) : '—'}
                  </strong>
                </span>
                <span>
                  {u.mwan3 === 'standby' ? t('dashboard.wan.readyFor') : t('dashboard.wan.upFor')}<br
                  /><strong>
                    {u.up && u.uptime !== undefined ? duration(u.uptime) : '—'}
                  </strong>
                </span>
              </div>
              {#if linkLine(u)}
                <!-- Wi-Fi uplink (#292): its link rate, while no speed test measured it -->
                <p class="muted tiny m0 num">{linkLine(u)}</p>
              {/if}
            </div>
          {:else}
            <p class="muted small m0">{t('dashboard.wan.none')}</p>
          {/each}
          {#if day.length}
            <div class="quality" data-testid="quality">
              <span class="q-row">
                <span class="muted tiny">{t('dashboard.quality.title')}</span>
                <a class="push tiny q-link" href={href('/internet')}>{t('dashboard.quality.more')}</a>
              </span>
              {#each day as d (d.id)}
                <span class="q-row small">
                  {#if day.length > 1}<strong>{d.name}</strong>{/if}
                  <span class="num">{d.figures}</span>
                  <span class={['push', 'num', d.bad ? 'danger' : 'muted']}>{d.outages}</span>
                </span>
                <AreaChart
                  label={t('internet.quality.aria', { name: d.name })}
                  height={28}
                  legend={false}
                  series={[{ name: t('internet.quality.latency'), values: d.spark }]}
                />
              {/each}
            </div>
          {/if}
          {#if tracked}<span class="muted tiny">{tracked}</span>{/if}
        {:else}
          <Skeleton height="160px" />
        {/if}
      </Card>
    </div>{/if}

  <!-- Devices & ports (#289): one card, the ports and the busiest devices side by side when it is wide. -->
  <div class="devices">
    <Card title={t('dashboard.devices.title')}>
      <div class={['dp', sw && 'one']}>
        <section class="dp-part" aria-labelledby="dp-ports">
          <div class="dp-head">
            <h3 class="h3 m0" id="dp-ports">{t('dashboard.ports.title')}</h3>
            {#if ports.data}
              <span class="muted small">
                {t('dashboard.ports.meta', { n: inUse, total: ports.data.length })}
              </span>
            {/if}
            <span class="push">
              <Button variant="ghost" size="sm" href={href('/lan')}>{t('dashboard.ports.edit')}</Button>
            </span>
          </div>
          {#if ports.data}
            <PortPanel size="sm" ports={panel} label={t('dashboard.ports.label')} />
          {:else}
            <Skeleton height="200px" />
          {/if}
        </section>

        {#if !sw}<section class="dp-part" aria-labelledby="dp-top">
            <div class="dp-head">
              <h3 class="h3 m0" id="dp-top">{t('dashboard.top.title')}</h3>
              <span class="push">
                <Button variant="ghost" size="sm" href={href('/clients')}>
                  {t('dashboard.top.all', { n: clients.data?.length ?? 0 })}
                </Button>
              </span>
            </div>
            {#if traffic.data && traffic.data.source === 'none'}
              <p class="muted small m0">{t('dashboard.top.none')}</p>
            {:else if top.length}
              {#each top as c (c.id)}
                <div class="top">
                  <div class="row small">
                    {#if c.mac}<a class="strong plain" href={href(`/clients/${c.mac}`)}>{c.name}</a>
                    {:else}<strong>{c.name}</strong>{/if}
                    <span class="muted num">{c.ip}</span>
                    <strong class="num push">{gb(c.bytes)}</strong>
                  </div>
                  <Meter value={c.pct} label={t('dashboard.top.share', { name: c.name })} />
                </div>
              {/each}
            {:else if traffic.data}
              <p class="muted small m0">{t('dashboard.top.empty')}</p>
            {:else}
              <Skeleton height="200px" />
            {/if}
          </section>{/if}
      </div>
    </Card>
  </div>

  <div class="router">
    <Card title={t('dashboard.router.title')}>
      <div class="tiles">
        <Stat
          label={t('dashboard.router.cpu')}
          value={h ? h.load.toFixed(2) : '—'}
          sub={h ? t(`dashboard.router.load.${h.loadKey}`) : ' '}
        />
        <Stat
          label={t('dashboard.router.memory')}
          value={h ? `${h.memPct}%` : '—'}
          sub={h ? t('dashboard.router.memOf', { used: mib(h.memUsed), total: mib(h.memTotal) }) : ' '}
        />
        <Stat
          label={t('dashboard.router.storage')}
          value={h?.storagePct !== undefined ? `${h.storagePct}%` : '—'}
          sub={h?.storageFree !== undefined ? t('dashboard.router.free', { v: mib(h.storageFree) }) : ' '}
        />
        <Stat
          label={t('dashboard.router.uptime')}
          value={h ? duration(h.uptime).split(' ').slice(0, 2).join(' ') : '—'}
          sub={h ? t('dashboard.router.since', { date: sinceDate(h.since) }) : ' '}
        />
        {#if hot}
          <Stat
            class="wide"
            label={t('dashboard.router.temp')}
            value={degrees(hot.c)}
            tone={tempTone(hot.level)}
            sub={t(`dashboard.router.temp.${hot.level}`)}
          />
        {/if}
      </div>
      {#if h}
        <div class="usage">
          <h3 class="h3 row">
            {t('dashboard.router.memory')}
            <span class="muted small num push">
              {t('dashboard.router.total', { v: mib(h.memory.total) })}
            </span>
          </h3>
          {#each memRows(h) as r (r.key)}
            {@render use(t(`dashboard.router.mem.${r.key}`), r.value, r.total, r.tone)}
          {/each}
          {#if (temps.data?.sensors.length ?? 0) > 1}
            <h3 class="h3">{t('dashboard.router.temp')}</h3>
            {#each temps.data!.sensors as s (s.id)}
              <div class="row small">
                <span>{t(`dashboard.router.temp.kind.${s.kind}`)} <span class="muted">{s.name}</span></span>
                <span class="num push" style:color={tempTone(s.level) && `var(--${tempTone(s.level)})`}>
                  {degrees(s.c)}
                </span>
              </div>
            {/each}
          {/if}
          {#if h.disks.length}
            <h3 class="h3">{t('dashboard.router.storage')}</h3>
            {#each h.disks as d (d.key)}
              {@render use(t(`dashboard.router.disk.${d.key}`), d.used, d.total, toneOf(d.pct))}
            {/each}
          {/if}
        </div>
      {/if}
      <h3 class="h3">{t('dashboard.alerts.title')}</h3>
      {#if alerts?.length}
        <ul class="alerts">
          {#each alerts as a (a.id)}
            <li>
              <Badge tone={alertTone(a)}>{alertTag(a)}</Badge>
              <span>{eventText(a, wan.data)}<br /><span class="muted tiny">{when(a.ts, now)}</span></span>
            </li>
          {/each}
        </ul>
      {:else}
        <p class="muted small m0">{events.data ? t('dashboard.alerts.none') : '…'}</p>
      {/if}
    </Card>
  </div>
</div>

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
  .col {
    display: flex;
    flex-direction: column;
    min-width: 0;
  }
  .row {
    display: flex;
    align-items: center;
    gap: 8px;
    min-width: 0;
  }
  .push {
    margin-left: auto;
  }
  .grow {
    flex: 1;
    min-width: 0;
  }
  .ellipsis {
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .strong {
    font-weight: 600;
  }
  .plain {
    color: var(--ink);
    text-decoration: none;
  }
  a.plain:hover {
    color: var(--accent);
    text-decoration: underline;
  }
  .status {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 24px;
    padding: 24px 28px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
  }
  .status-text {
    flex: 1 1 420px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .display {
    margin: 4px 0 0;
    font-size: 28px;
    line-height: 36px;
    font-weight: 700;
    letter-spacing: -0.01em;
  }
  .lead {
    margin: 0;
    font-size: 16px;
    line-height: 24px;
    color: var(--ink-muted);
  }
  .now {
    flex: 0 1 340px;
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 10px;
  }
  .now :global(.value) {
    font-variant-numeric: tabular-nums;
  }
  .map {
    display: flex;
    align-items: center;
    padding: 18px 24px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
    overflow-x: auto;
  }
  .node {
    display: flex;
    align-items: center;
    gap: 12px;
    flex-shrink: 0;
    color: var(--ink);
    text-decoration: none;
  }
  .node.router {
    padding: 10px 14px;
    border: 1px solid var(--accent);
    background: var(--accent-tint);
    border-radius: var(--radius-md);
  }
  .round {
    width: 44px;
    height: 44px;
    border-radius: 99px;
    background: var(--surface-sunken);
    display: flex;
    align-items: center;
    justify-content: center;
  }
  .round.accent {
    background: var(--accent-tint);
    color: var(--accent-ink);
  }
  .links {
    flex: 1 0 160px;
    display: flex;
    flex-direction: column;
    gap: 8px;
    padding: 0 16px;
  }
  .links.short {
    flex: 1 0 60px;
  }
  .link {
    display: flex;
    flex-direction: column;
    gap: 3px;
    --c: var(--role-wan);
  }
  .link.wan2 {
    --c: var(--role-wan2);
  }
  .link.plain {
    --c: var(--border);
  }
  .lbl {
    font-size: 12px;
    font-weight: 600;
    color: var(--c);
    text-align: center;
    white-space: nowrap;
  }
  .line {
    display: block;
    height: 0;
    border-top: 3px solid var(--c);
    border-radius: 3px;
  }
  .lbl.lan {
    color: var(--ink-muted);
  }
  .plain .line {
    border-top-width: 2px;
  }
  .dashed .line {
    border-top: 2px dashed var(--c);
  }
  .down .line {
    border-top: 2px dotted var(--danger);
  }
  .down .lbl {
    color: var(--danger);
  }
  .idle .line {
    border-top: 2px dotted var(--border-strong);
  }
  .idle .lbl {
    color: var(--ink-muted);
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(12, minmax(0, 1fr));
    gap: 16px;
  }
  .grid > * {
    grid-column: span 12;
    min-width: 0;
    display: flex;
    flex-direction: column;
  }
  .grid > * > :global(*) {
    flex: 1;
  }
  /* Sized by the content area (the `page` container in AppShell), not the window, so the sidebar counts:
     an iPad in landscape with the full sidebar gets the two-column layout, not a squeezed three-column one. */
  @container page (min-width: 1000px) {
    .wide,
    .devices {
      grid-column: span 8;
    }
    .narrow,
    .router {
      grid-column: span 4;
    }
  }
  /* Tablets: Internet and Router side by side (dense fills the gap after Internet), Devices & ports full width. */
  @container page (min-width: 640px) and (max-width: 999.98px) {
    .grid {
      grid-auto-flow: row dense;
    }
    .narrow,
    .router {
      grid-column: span 6;
    }
  }
  .uplink {
    display: flex;
    flex-direction: column;
    gap: 8px;
    padding: 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .quality {
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  .q-link {
    color: var(--accent);
    font-weight: 600;
  }
  .q-link:hover {
    color: var(--accent-hover);
  }
  @media (pointer: coarse) {
    .q-link {
      min-height: var(--touch-target);
      display: inline-flex;
      align-items: center;
    }
  }
  .q-row {
    display: flex;
    flex-wrap: wrap;
    gap: 2px 8px;
    align-items: baseline;
  }
  .q-row .danger {
    color: var(--danger);
  }
  /* Each fact keeps its label on one line; in a narrow card the last one moves to a second row. */
  .facts {
    display: flex;
    flex-wrap: wrap;
    justify-content: space-between;
    gap: 8px 16px;
  }
  .facts > span {
    white-space: nowrap;
  }
  .facts strong {
    color: var(--ink);
  }
  .top {
    display: flex;
    flex-direction: column;
    gap: 5px;
  }
  /* Devices & ports: stacked, side by side once the card has room for both. */
  .dp {
    container-type: inline-size;
    display: grid;
    gap: 16px 28px;
  }
  .dp.one {
    grid-template-columns: minmax(0, 1fr);
  }
  .dp-part {
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .dp-part + .dp-part {
    padding-top: 16px;
    border-top: 1px solid var(--border);
  }
  .dp-head {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 4px 8px;
    min-height: 32px;
  }
  @container (min-width: 600px) {
    .dp:not(.one) {
      grid-template-columns: minmax(0, 1.15fr) minmax(0, 1fr);
    }
    .dp-part + .dp-part {
      padding-top: 0;
      border-top: 0;
      padding-left: 14px;
      margin-left: -14px;
      border-left: 1px solid var(--border);
    }
  }
  .top .row {
    align-items: baseline;
  }
  .tiles {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 8px;
  }
  .tiles > :global(.wide) {
    grid-column: 1 / -1;
  }
  .usage {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .use {
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  .use .row {
    flex-wrap: wrap;
    column-gap: 12px;
  }
  .use .push {
    white-space: nowrap;
  }
  .h3 {
    margin: 4px 0 0;
    font-size: 15px;
    font-weight: 600;
  }
  .alerts {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .alerts li {
    display: flex;
    gap: 10px;
    align-items: flex-start;
    font-size: 13px;
    line-height: 18px;
  }
  @media (max-width: 639.98px) {
    .status {
      padding: 16px;
      gap: 12px;
    }
    .display {
      font-size: 20px;
      line-height: 28px;
    }
    .lead {
      font-size: 14px;
      line-height: 20px;
    }
    .now {
      flex: 1 1 100%;
    }
    .map {
      padding: 14px 16px;
      flex-direction: column;
      align-items: stretch;
      overflow-x: visible;
    }
    .links,
    .links.short {
      flex: 0 0 auto;
      padding: 10px 0;
    }
    .links.short {
      display: none;
    }
  }
  /* Tablets (under 1000 px of content): Internet, uplinks and router on one line; devices on their own row. */
  @media (min-width: 640px) {
    @container page (max-width: 999.98px) {
      .map {
        flex-wrap: wrap;
        overflow-x: visible;
      }
      .links.short {
        display: none;
      }
      .map > a.node {
        flex: 1 0 100%;
        margin-top: 14px;
        padding-top: 14px;
        border-top: 1px solid var(--border);
      }
    }
  }
</style>
