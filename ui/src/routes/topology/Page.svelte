<!--
  @component
  Topology (#37): the network map. Internet and its uplinks, this router, the Ethernet ports with what is
  plugged in and the wired devices behind them, the router's Wi-Fi bands with their devices, and its mesh
  satellites with the backhaul's signal and rate (#250). Map or List
  view, filter by connection, device names on or off, and a detail panel for the selected node. Nodes are
  buttons: Tab reaches the map, arrow keys, Home and End move between nodes.
-->
<script lang="ts">
  import { tick, untrack } from 'svelte';
  import { bits, RateMeter } from '../dashboard/model';
  import { backend, ok, type Result, type WirelessStatus } from '$api';
  import { t } from '$i18n';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import Logo from '$lib/components/Logo.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import Stat from '$lib/components/Stat.svelte';
  import Toggle from '$lib/components/Toggle.svelte';
  import { href } from '$lib/router.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import {
    bandLabel,
    build,
    byNet,
    devicesText,
    headline,
    linkSpeed,
    netLabel,
    netRole,
    nodeOrder,
    step,
    satelliteSub,
    type BandNode,
    type SatelliteNode,
    type Device,
    type Filter,
    type PortNode,
    type LinkStyle,
    type UplinkNode,
  } from './model';
  import { wire, type Box, type Route } from './links';

  const POLL = 10_000;
  const clients = resource(() => backend.clients.list(), { poll: POLL });
  const wan = resource(() => backend.wan.status(), { poll: POLL, connection: null });
  const ports = resource(() => backend.ports.list(), { poll: POLL, connection: null });
  const board = resource(() => backend.system.board(), { connection: null });
  const lan = resource(() => backend.network.interfaces(), { poll: 60_000, connection: null });
  const system = resource(() => backend.system.info(), { poll: 60_000, connection: null });

  /** Wireless status plus the live channel of each radio (`iwinfo info` of its first access point). */
  async function loadRadios(): Promise<Result<{ status: WirelessStatus; channels: Record<string, number> }>> {
    const s = await backend.wireless.status();
    if (!s.ok) return s;
    const channels: Record<string, number> = {};
    await Promise.all(
      Object.entries(s.data).map(async ([radio, r]) => {
        const ifname = r.interfaces.find((i) => i.config.mode === 'ap' && i.ifname)?.ifname;
        if (!ifname) return;
        const info = await backend.wireless.info(ifname);
        if (info.ok && info.data.channel) channels[radio] = info.data.channel;
      }),
    );
    return ok({ status: s.data, channels });
  }
  const radios = resource(loadRadios, { poll: 60_000, connection: null });
  const devices = resource(() => backend.network.devices(), { poll: 5000, connection: null });
  // mesh (#250): the backhaul's peers.
  const mesh = resource(() => backend.mesh.status(), { poll: 30_000, connection: null });

  const tp = $derived(
    build({
      wan: wan.data,
      ports: ports.data,
      clients: clients.data,
      wireless: radios.data?.status,
      channels: radios.data?.channels,
      mesh: mesh.data,
    }),
  );

  let view = $state<'map' | 'list'>('map');
  let filter = $state<Filter>('all');
  let names = $state(true);
  let selected = $state('router');
  const order = $derived(nodeOrder(tp, filter));
  $effect(() => {
    if (!order.includes(selected)) selected = 'router';
  });

  let mapEl = $state<HTMLElement>();
  async function onKey(e: KeyboardEvent) {
    const id = (e.target as HTMLElement).closest<HTMLElement>('[data-node]')?.dataset.node;
    if (!id) return;
    const next = step(order, id, e.key);
    if (!next) return;
    e.preventDefault();
    selected = next;
    await tick();
    mapEl?.querySelector<HTMLElement>(`[data-node="${CSS.escape(next)}"]`)?.focus();
  }

  const updated = $derived(
    clients.data
      ? new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', hour12: false })
      : '',
  );
  const lanIp = $derived(lan.data?.find((i) => i.interface === 'lan')?.['ipv4-address']?.[0]?.address);

  async function refresh() {
    await Promise.all([clients.reload(), wan.reload(), ports.reload(), radios.reload(), mesh.reload()]);
  }

  const chips = $derived([
    { id: 'all' as const, n: tp.online },
    { id: 'wired' as const, n: tp.wired },
    { id: 'wifi' as const, n: tp.wifi },
  ]);

  const sel = $derived.by(() => {
    const u = tp.uplinks.find((x) => x.id === selected);
    if (u) return u;
    const p = tp.ports.find((x) => x.id === selected);
    if (p) return p;
    const b = tp.bands.find((x) => x.id === selected);
    if (b) return b;
    const m = tp.satellites.find((x) => x.id === selected); // mesh (#250)
    if (m) return m;
    return selected === 'internet' ? ('internet' as const) : ('router' as const);
  });

  const uplinkSub = (u: UplinkNode) => {
    const st = t(`topology.state.${u.state}`);
    const sp = u.uplink.speed
      ? t('topology.speedPair', {
          down: Math.round(u.uplink.speed.down / 1e6),
          up: Math.round(u.uplink.speed.up / 1e6),
        })
      : '';
    return [st, sp].filter(Boolean).join(' · ');
  };
  const uplinkTitle = (u: UplinkNode) =>
    u.port ? t('topology.onPort', { name: u.name, port: u.port }) : u.name;
  const portSub = (p: PortNode) =>
    [linkSpeed(p.speed), p.seen > 1 ? devicesText(p.seen) : ''].filter(Boolean).join(' · ');
  const bandSub = (b: BandNode) =>
    [b.channel !== undefined ? t('topology.channel', { n: b.channel }) : '', devicesText(b.devices.length)]
      .filter(Boolean)
      .join(' · ');
  const policy = $derived(wan.data?.policy ? t(`topology.policy.${wan.data.policy}`) : '');
  const days = (s: number) => Math.floor(s / 86400);

  // ── live rate per uplink (byte counters between two polls, as on the dashboard) ──
  const meters: Record<string, RateMeter> = {};
  let rates = $state.raw<Record<string, { down: number; up: number }>>({});
  $effect(() => {
    const d = devices.data;
    if (!d) return;
    const next: Record<string, { down: number; up: number }> = {};
    const prevAll = untrack(() => rates);
    for (const u of untrack(() => tp.links)) {
      const dev = u.uplink.device;
      if (!dev || u.state !== 'online') continue;
      const m = (meters[u.id] ??= new RateMeter());
      const r = m.update(d, [dev], Date.now());
      const prev = prevAll[u.id];
      if (r) next[u.id] = r;
      else if (prev) next[u.id] = prev;
    }
    rates = next;
  });
  const linkSub = (u: UplinkNode) => {
    const r = rates[u.id];
    if (r) return t('topology.rate', { down: bits(r.down), up: bits(r.up) });
    return u.noCable && u.state === 'offline' ? t('topology.state.noCable') : uplinkSub(u);
  };

  // ── connectors ──
  /** Below this width the map is one column; above, Ethernet and Wi-Fi sit side by side. */
  const WIDE = 640;
  let mapWidth = $state(0);
  const stack = $derived(mapWidth < WIDE);

  interface Edge {
    id: string;
    from: string;
    to: string;
    route: Route;
    style: LinkStyle;
    role?: string;
    flow: boolean;
  }
  const devKey = (col: string, k: string) => `${col}>${k}`;
  const showChips = (p: PortNode) =>
    p.devices.length > 1 || (p.devices.length === 1 && p.devices[0]!.name !== p.name);
  const chipKeys = (devs: Device[]) => (names ? devs.map((d) => d.mac) : byNet(devs).map((g) => g.net));

  const edges = $derived.by(() => {
    const e: Edge[] = [];
    const add = (from: string, to: string, route: Route, style: LinkStyle, role?: string, leaf = false) =>
      e.push({
        id: `${from}~${to}`,
        from,
        to,
        route,
        style,
        ...(role ? { role } : {}),
        flow: !leaf && (style === 'active' || style === 'wired' || style === 'wifi'),
      });
    for (const u of tp.links) {
      add('internet', u.id, 'curve', u.style, u.role);
      add(u.id, 'router', 'curve', u.style, u.role);
    }
    if (!tp.links.length) {
      add('internet', 'uplink:none', 'curve', 'down');
      add('uplink:none', 'router', 'curve', 'down');
    }
    const branch = (hub: string, style: LinkStyle, cols: { id: string; devs: Device[] }[]) => {
      add('router', hub, stack ? 'elbow' : 'curve', style);
      for (const c of cols) {
        add(hub, c.id, 'elbow', style);
        for (const k of chipKeys(c.devs)) add(c.id, devKey(c.id, k), 'elbow', style, undefined, true);
      }
    };
    if (filter !== 'wifi')
      branch(
        'hub:wired',
        'wired',
        tp.ports.map((p) => ({ id: p.id, devs: showChips(p) ? p.devices : [] })),
      );
    if (filter !== 'wired')
      branch(
        'hub:wifi',
        'wifi',
        tp.bands.map((b) => ({ id: b.id, devs: b.devices })),
      );
    // mesh (#250): the satellites, a Wi-Fi branch of their own.
    if (filter !== 'wired' && tp.satellites.length)
      branch(
        'hub:mesh',
        'wifi',
        tp.satellites.map((m) => ({ id: m.id, devs: [] })),
      );
    return e;
  });

  let canvasEl = $state<HTMLElement>();
  let boxes = $state.raw<Record<string, Box>>({});
  function measure() {
    if (!canvasEl || !mapEl) return;
    mapWidth = mapEl.clientWidth;
    const base = canvasEl.getBoundingClientRect();
    const next: Record<string, Box> = {};
    for (const el of canvasEl.querySelectorAll<HTMLElement>('[data-anchor]')) {
      const r = el.getBoundingClientRect();
      next[el.dataset.anchor!] = { x: r.left - base.left, y: r.top - base.top, w: r.width, h: r.height };
    }
    boxes = next;
  }
  let frame = 0;
  const schedule = () => {
    cancelAnimationFrame(frame);
    frame = requestAnimationFrame(measure);
  };
  $effect(() => {
    if (!canvasEl || !mapEl || typeof ResizeObserver === 'undefined') return;
    const ro = new ResizeObserver(schedule);
    ro.observe(mapEl);
    ro.observe(canvasEl);
    return () => {
      ro.disconnect();
      cancelAnimationFrame(frame);
    };
  });
  $effect(() => {
    void edges;
    void rates;
    tick().then(schedule);
  });

  const wires = $derived(
    edges.flatMap((e) => {
      const a = boxes[e.from],
        b = boxes[e.to];
      if (!a || !b || !a.w || !b.w) return [];
      const hot = e.to === selected;
      return [{ ...e, hot, ...wire(a, b, e.route) }];
    }),
  );
  const legend = $derived<LinkStyle[]>([
    'active',
    'standby',
    'down',
    ...(tp.links.some((u) => u.style === 'idle') ? (['idle'] as const) : []),
    'wired',
    'wifi',
  ]);
</script>

{#snippet chipsFor(devices: Device[])}
  {#if names}
    <div class="devs">
      {#each devices as d (d.mac)}
        <a class="dev" href={href(`/clients/${d.mac}`)}><span class="dot {d.net}"></span>{d.name}</a>
      {/each}
    </div>
  {:else if devices.length}
    <div class="devs">
      {#each byNet(devices) as g (g.net)}
        <span class="dev"><span class="dot {g.net}"></span>{netLabel(g.net)} {g.devices.length}</span>
      {/each}
    </div>
  {/if}
{/snippet}

{#snippet satelliteCard(m: SatelliteNode)}
  <Card title={m.name}>
    {#snippet action()}
      <Badge tone={m.quality === 'good' ? 'success' : m.quality === 'weak' ? 'warning' : 'neutral'}>
        {t(`topology.sat.q.${m.quality}`)}
      </Badge>
    {/snippet}
    <div class="tiles">
      <Stat
        label={t('topology.sat.signal')}
        value={m.peer.signal !== undefined ? t('topology.sat.dbm', { n: m.peer.signal }) : '—'}
      />
      <Stat
        label={t('topology.sat.rates')}
        value={m.peer.rx_rate !== undefined || m.peer.tx_rate !== undefined
          ? t('topology.sat.rate', {
              rx: Math.round(m.peer.rx_rate ?? 0),
              tx: Math.round(m.peer.tx_rate ?? 0),
            })
          : '—'}
      />
    </div>
    <dl class="dl">
      <dt>{t('topology.sat.mac')}</dt>
      <dd class="num">{m.peer.mac}</dd>
      {#if m.via}<dt>{t('topology.sat.through')}</dt>
        <dd>{m.via}</dd>{/if}
      {#if m.peer.expected !== undefined}<dt>{t('topology.sat.expected')}</dt>
        <dd class="num">{t('topology.mbps', { n: Math.round(m.peer.expected) })}</dd>{/if}
      {#if m.peer.connected !== undefined}<dt>{t('topology.sat.up')}</dt>
        <dd>{t('topology.sat.hours', { n: Math.floor(m.peer.connected / 3600) })}</dd>{/if}
    </dl>
    <Button href={href('/wifi')} iconEnd="chevron-right">{t('topology.open.wifi')}</Button>
  </Card>
{/snippet}

{#snippet node(
  id: string,
  title: string,
  sub: string,
  icon?: 'internet' | 'wifi' | 'lan' | 'mesh',
  extra = '',
  kicker = '',
)}
  <button
    type="button"
    class={['node', extra, selected === id && 'sel']}
    data-node={id}
    data-anchor={id}
    aria-pressed={selected === id}
    tabindex={selected === id ? 0 : -1}
    onclick={() => (selected = id)}
  >
    {#if extra.includes('router')}
      <Logo size={30} cutout={selected === id ? 'var(--accent-tint)' : 'var(--surface)'} />
    {:else if icon}
      <span class={['ico', icon === 'internet' && 'round']}><Icon name={icon} size={18} /></span>
    {/if}
    <span class="ntext">
      {#if kicker}<span class="kicker">{kicker}</span>{/if}
      <strong>{title}</strong>{#if sub}<span class="sub">{sub}</span>{/if}
    </span>
  </button>
{/snippet}

{#snippet leaves(col: string, devs: Device[], style: LinkStyle)}
  {#if devs.length}
    <ul class={['leaves', style]}>
      {#if names}
        {#each devs as d (d.mac)}
          <li>
            <a class="dev" href={href(`/clients/${d.mac}`)} title={d.name} data-anchor={devKey(col, d.mac)}>
              <span class="dot {d.net}"></span><span class="dn">{d.name}</span>
            </a>
          </li>
        {/each}
      {:else}
        {#each byNet(devs) as g (g.net)}
          <li>
            <span class="dev" data-anchor={devKey(col, g.net)}>
              <span class="dot {g.net}"></span>{netLabel(g.net)}
              {g.devices.length}
            </span>
          </li>
        {/each}
      {/if}
    </ul>
  {/if}
{/snippet}

{#snippet swatch(style: LinkStyle)}
  <svg class={['sw', 'w', style]} width="34" height="10" viewBox="0 0 34 10" aria-hidden="true">
    <path class="line" d="M1 5H27" />
    <path class="arrow" d="M27 1.4L27 8.6L33 5Z" />
  </svg>
{/snippet}

{#if clients.status === 'loading'}
  <LoadingSkeleton shape="card" what={t('nav.topology')} />
{:else if clients.error && !clients.data}
  <ErrorBanner error={clients.error} what={t('topology.what')} onRetry={clients.reload} />
{:else}
  <div class="head">
    <h2 class="title">{headline(tp)}</h2>
    <span class="muted small push">{t('topology.updated', { time: updated })}</span>
    <Button icon="refresh" size="sm" onclick={refresh}>{t('topology.refresh')}</Button>
  </div>

  <div class="toolbar" role="toolbar" aria-label={t('topology.options')}>
    <div class="seg" role="group" aria-label={t('topology.view')}>
      <button type="button" aria-pressed={view === 'map'} onclick={() => (view = 'map')}>
        <Icon name="topology" size={16} />{t('topology.map')}
      </button>
      <button type="button" aria-pressed={view === 'list'} onclick={() => (view = 'list')}>
        <Icon name="clients" size={16} />{t('topology.list')}
      </button>
    </div>
    <span class="sep" aria-hidden="true"></span>
    <div class="chips" role="group" aria-label={t('topology.show')}>
      {#each chips as c (c.id)}
        <button type="button" class="chip" aria-pressed={filter === c.id} onclick={() => (filter = c.id)}>
          {t(`topology.chip.${c.id}`)} <span class="n">{c.n}</span>
        </button>
      {/each}
    </div>
    <div class="push"><Toggle label={t('topology.names')} readonlyOk bind:checked={names} /></div>
  </div>

  <div class="grid">
    <div class="main">
      <Card
        title={view === 'map' ? t('topology.mapTitle') : t('topology.listTitle')}
        meta={t('topology.hint')}
      >
        {#if view === 'map'}
          <!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
          <div
            class="map"
            role="group"
            aria-label={t('topology.mapLabel', { name: board.data?.model ?? t('topology.router') })}
            bind:this={mapEl}
            onkeydown={onKey}
          >
            <div class={['canvas', stack ? 'stack' : 'wide']} bind:this={canvasEl}>
              <svg class="wires" aria-hidden="true">
                {#each wires as w (w.id)}
                  <g class={['w', w.style, w.role, w.hot && 'hot']}>
                    <path class="line" d={w.d} />
                    {#if w.flow}<path class="flow" d={w.d} />{/if}
                    <path class="arrow" d={w.arrow} />
                  </g>
                {/each}
              </svg>
              <div class="tier">
                {@render node(
                  'internet',
                  t('topology.internet'),
                  [
                    policy,
                    tp.links.length === 1
                      ? t('topology.uplinkOne')
                      : t('topology.uplinks', { n: tp.links.length }),
                  ]
                    .filter(Boolean)
                    .join(' · '),
                  'internet',
                  'internet',
                )}
              </div>
              <div class="uplinks">
                {#each tp.links as u (u.id)}
                  <button
                    type="button"
                    class={['up', u.style, u.role, selected === u.id && 'sel']}
                    data-node={u.id}
                    data-anchor={u.id}
                    aria-pressed={selected === u.id}
                    tabindex={selected === u.id ? 0 : -1}
                    onclick={() => (selected = u.id)}
                  >
                    <span class="row"><RoleTag role={u.role} /><strong>{uplinkTitle(u)}</strong></span>
                    <span class="sub num">{linkSub(u)}</span>
                  </button>
                {:else}
                  <span class="up down" data-anchor="uplink:none">
                    <span class="sub">{t('topology.noUplink')}</span>
                  </span>
                {/each}
              </div>
              <div class="tier">
                {@render node(
                  'router',
                  board.data?.model ?? t('topology.router'),
                  [lanIp, t('topology.thisRouter')].filter(Boolean).join(' · '),
                  undefined,
                  'router',
                )}
              </div>
              <div class="groups">
                {#if filter !== 'wifi'}
                  <section class="group wired" aria-label={t('topology.ethernet')}>
                    <span class="hub" data-anchor="hub:wired">
                      <Icon name="lan" size={14} /><span>{t('topology.ethernet')}</span><span class="n">
                        {devicesText(tp.ports.reduce((n, p) => n + p.seen, 0))}
                      </span>
                    </span>
                    <div class="cols">
                      {#each tp.ports as p (p.id)}
                        <div class="col">
                          {@render node(
                            p.id,
                            p.name,
                            portSub(p),
                            'lan',
                            `port ${p.devices[0]?.net ?? ''}`,
                            t('topology.port', { label: p.label }),
                          )}
                          {@render leaves(p.id, showChips(p) ? p.devices : [], 'wired')}
                        </div>
                      {:else}
                        <p class="muted small empty">{t('topology.noPorts')}</p>
                      {/each}
                    </div>
                    {#if tp.emptyPorts}<span class="muted tiny note">
                        {t('topology.emptyPorts', { n: tp.emptyPorts })}
                      </span>{/if}
                  </section>
                {/if}
                {#if filter !== 'wired'}
                  <section class="group wifi" aria-label={t('topology.wifi')}>
                    <span class="hub" data-anchor="hub:wifi">
                      <Icon name="wifi" size={14} /><span>{t('topology.wifi')}</span><span class="n">
                        {devicesText(tp.bands.reduce((n, b) => n + b.devices.length, 0))}
                      </span>
                    </span>
                    <div class="cols">
                      {#each tp.bands as b (b.id)}
                        <div class="col">
                          {@render node(
                            b.id,
                            bandLabel(b.band),
                            bandSub(b),
                            'wifi',
                            'band',
                            b.ssids.join(', '),
                          )}
                          {@render leaves(b.id, b.devices, 'wifi')}
                        </div>
                      {:else}
                        <p class="muted small empty">{t('topology.noWifi')}</p>
                      {/each}
                    </div>
                  </section>
                {/if}
                {#if filter !== 'wired' && tp.satellites.length}
                  <!-- mesh (#250) -->
                  <section class="group wifi mesh" aria-label={t('topology.mesh')}>
                    <span class="hub" data-anchor="hub:mesh">
                      <Icon name="mesh" size={14} /><span>{t('topology.mesh')}</span><span class="n">
                        {tp.satellites.length}
                      </span>
                    </span>
                    <div class="cols">
                      {#each tp.satellites as m (m.id)}
                        <div class="col">
                          {@render node(
                            m.id,
                            m.name,
                            satelliteSub(m),
                            'mesh',
                            `sat ${m.quality}`,
                            t(`topology.sat.q.${m.quality}`),
                          )}
                        </div>
                      {/each}
                    </div>
                  </section>
                {/if}
              </div>
              {#if tp.other.length && filter === 'all'}
                <div class="other">
                  <span class="cap">{t('topology.other')}</span>
                  {@render chipsFor(tp.other)}
                </div>
              {/if}
            </div>
          </div>
          <div class="legend">
            <span class="overline">{t('topology.legend.lines')}</span>
            {#each legend as s (s)}
              <span class="key">{@render swatch(s)}{t(`topology.legend.${s}`)}</span>
            {/each}
            <span class="sep" aria-hidden="true"></span>
            <span class="overline">{t('topology.legend.networks')}</span>
            {#each ['lan', 'guest', 'iot'] as const as n (n)}
              <span class="key"><span class="dot {n}"></span>{netLabel(n)}</span>
            {/each}
          </div>
        {:else}
          <ul class="tree">
            <li>
              <strong>{t('topology.internet')}</strong>
              {#if policy}<span class="muted"> · {policy}</span>{/if}
              <ul>
                {#each tp.links as u (u.id)}
                  <li>
                    <RoleTag role={u.role} /> <strong>{uplinkTitle(u)}</strong>
                    <span class="muted">· {uplinkSub(u)}</span>
                  </li>
                {/each}
              </ul>
            </li>
            <li>
              <strong>{board.data?.model ?? t('topology.router')}</strong>
              <span class="muted">· {[lanIp, t('topology.thisRouter')].filter(Boolean).join(' · ')}</span>
              <ul>
                {#if filter !== 'wifi'}
                  <li>
                    <strong>{t('topology.ethernet')}</strong>
                    <ul>
                      {#each tp.ports as p (p.id)}
                        <li>
                          {t('topology.port', { label: p.label })} · <strong>{p.name}</strong>
                          {#if portSub(p)}<span class="muted"> · {portSub(p)}</span>{/if}
                          {#if p.devices.length}{@render chipsFor(p.devices)}{/if}
                        </li>
                      {/each}
                    </ul>
                  </li>
                {/if}
                {#if filter !== 'wired'}
                  <li>
                    <strong>{t('topology.wifi')}</strong>
                    <ul>
                      {#each tp.bands as b (b.id)}
                        <li>
                          <strong>{bandLabel(b.band)}</strong> <span class="muted">· {bandSub(b)}</span>
                          {@render chipsFor(b.devices)}
                        </li>
                      {/each}
                    </ul>
                  </li>
                {/if}
                {#if filter !== 'wired' && tp.satellites.length}
                  <!-- mesh (#250) -->
                  <li>
                    <strong>{t('topology.mesh')}</strong>
                    <ul>
                      {#each tp.satellites as m (m.id)}
                        <li>
                          <strong>{m.name}</strong> <span class="muted">· {satelliteSub(m)}</span>
                        </li>
                      {/each}
                    </ul>
                  </li>
                {/if}
              </ul>
            </li>
          </ul>
        {/if}
      </Card>
    </div>

    <div class="side">
      {#if sel === 'internet'}
        <Card title={t('topology.internet')}>
          <p class="small m0">{policy || t('topology.single')}</p>
          {#each tp.uplinks as u (u.id)}
            <button type="button" class="pick" onclick={() => (selected = u.id)}>
              <RoleTag role={u.role} /> <span class="grow">{uplinkTitle(u)}</span><span class="muted small">
                {u.noCable ? t('topology.state.noCable') : t(`topology.state.${u.state}`)}
              </span>
            </button>
          {/each}
          <Button href={href('/internet')} iconEnd="chevron-right">{t('topology.open.internet')}</Button>
        </Card>
      {:else if sel === 'router'}
        <Card title={board.data?.model ?? t('topology.router')}>
          {#snippet action()}<Badge tone="success">{t('topology.state.online')}</Badge>{/snippet}
          <div class="tiles">
            <Stat
              label={t('topology.d.devices')}
              value={tp.online}
              sub={t('topology.d.split', { wifi: tp.wifi, wired: tp.wired })}
            />
            <Stat
              label={t('topology.d.uptime')}
              value={system.data ? t('topology.d.days', { n: days(system.data.uptime) }) : '—'}
            />
          </div>
          <dl class="dl">
            <dt>{t('topology.d.address')}</dt>
            <dd class="num">{lanIp ?? '—'}</dd>
            <dt>{t('topology.d.firmware')}</dt>
            <dd>{board.data?.release.description ?? '—'}</dd>
            <dt>{t('topology.d.ports')}</dt>
            <dd>{t('topology.d.portsUsed', { n: tp.ports.length, empty: tp.emptyPorts })}</dd>
            <dt>{t('topology.d.wifi')}</dt>
            <dd>{tp.bands.map((b) => bandLabel(b.band)).join(', ') || '—'}</dd>
          </dl>
          <Button href={href('/clients')} iconEnd="chevron-right">{t('topology.open.clients')}</Button>
        </Card>
      {:else if sel.kind === 'uplink'}
        <Card title={uplinkTitle(sel)}>
          {#snippet action()}
            <Badge
              tone={sel.state === 'online'
                ? 'success'
                : sel.state === 'standby'
                  ? 'warning'
                  : sel.state === 'offline'
                    ? 'danger'
                    : 'neutral'}
            >
              {t(`topology.state.${sel.state}`)}
            </Badge>
          {/snippet}
          <div class="tiles">
            <Stat
              label={t('topology.d.down')}
              value={sel.uplink.speed
                ? t('topology.mbps', { n: Math.round(sel.uplink.speed.down / 1e6) })
                : '—'}
            />
            <Stat
              label={t('topology.d.up')}
              value={sel.uplink.speed
                ? t('topology.mbps', { n: Math.round(sel.uplink.speed.up / 1e6) })
                : '—'}
            />
          </div>
          <dl class="dl">
            <dt>{t('topology.d.ip')}</dt>
            <dd class="num">{sel.uplink.ipv4?.address ?? '—'}</dd>
            <dt>{t('topology.d.proto')}</dt>
            <dd>{t(`internet.proto.${sel.uplink.proto}`)}</dd>
            {#if sel.uplink.ipv4?.gateway}<dt>{t('topology.d.gateway')}</dt>
              <dd class="num">{sel.uplink.ipv4.gateway}</dd>{/if}
          </dl>
          <Button href={href('/internet')} iconEnd="chevron-right">{t('topology.open.internet')}</Button>
        </Card>
      {:else if sel.kind === 'port'}
        <Card title={t('topology.port', { label: sel.label })}>
          {#snippet action()}<RoleTag role={sel.role} />{/snippet}
          <div class="tiles">
            <Stat label={t('topology.d.link')} value={linkSpeed(sel.speed) || '—'} />
            <Stat label={t('topology.d.devices')} value={sel.seen} />
          </div>
          <dl class="dl">
            <dt>{t('topology.d.plugged')}</dt>
            <dd>{sel.name}</dd>
            {#if sel.here}<dt>{t('topology.d.you')}</dt>
              <dd>{t('topology.d.youHere')}</dd>{/if}
          </dl>
          {#if sel.devices.length}{@render chipsFor(sel.devices)}{/if}
          <Button href={href('/lan')} iconEnd="chevron-right">{t('topology.open.lan')}</Button>
        </Card>
      {:else if sel.kind === 'satellite'}
        <!-- mesh (#250) -->
        {@render satelliteCard(sel)}
      {:else}
        <Card title={bandLabel(sel.band)}>
          <div class="tiles">
            <Stat label={t('topology.d.channel')} value={sel.channel ?? '—'} />
            <Stat label={t('topology.d.devices')} value={sel.devices.length} />
          </div>
          <dl class="dl">
            <dt>{t('topology.d.networks')}</dt>
            <dd>{sel.ssids.join(', ') || '—'}</dd>
          </dl>
          {#each byNet(sel.devices) as g (g.net)}
            <span class="row small">
              <RoleTag role={netRole(g.net)}>{netLabel(g.net)}</RoleTag><span class="muted">
                {devicesText(g.devices.length)}
              </span>
            </span>
            {@render chipsFor(g.devices)}
          {/each}
          <Button href={href('/wifi')} iconEnd="chevron-right">{t('topology.open.wifi')}</Button>
        </Card>
      {/if}
    </div>
  </div>
{/if}

<style>
  .muted {
    color: var(--ink-muted);
  }
  .small {
    font-size: 13px;
  }
  .tiny {
    font-size: 12px;
  }
  .m0 {
    margin: 0;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .push {
    margin-left: auto;
  }
  .grow {
    flex: 1;
    text-align: left;
  }
  .row {
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }
  .head {
    display: flex;
    align-items: center;
    gap: 8px 16px;
    flex-wrap: wrap;
  }
  .title {
    margin: 0;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .toolbar {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 12px 16px;
    padding: 10px 16px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
  }
  .sep {
    width: 1px;
    height: 28px;
    background: var(--border);
  }
  .seg {
    display: inline-flex;
    padding: 3px;
    gap: 2px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
  }
  .seg button {
    height: 32px;
    padding: 0 14px;
    border: 0;
    border-radius: 6px;
    background: transparent;
    font: inherit;
    font-weight: 600;
    font-size: 13px;
    color: var(--ink-muted);
    cursor: pointer;
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }
  .seg button[aria-pressed='true'] {
    background: var(--surface);
    color: var(--ink);
    box-shadow: var(--shadow-1);
  }
  .chips {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }
  .chip {
    height: 32px;
    padding: 0 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-pill);
    background: var(--surface);
    font: inherit;
    font-size: 13px;
    font-weight: 500;
    color: var(--ink);
    cursor: pointer;
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }
  .chip .n {
    color: var(--ink-muted);
    font-variant-numeric: tabular-nums;
  }
  .chip[aria-pressed='true'] {
    background: var(--accent-tint);
    border-color: var(--accent);
    color: var(--accent-ink);
    font-weight: 600;
  }
  .chip[aria-pressed='true'] .n {
    color: var(--accent-ink);
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(12, minmax(0, 1fr));
    gap: 16px;
    align-items: start;
  }
  .main,
  .side {
    grid-column: span 12;
    min-width: 0;
  }
  @media (min-width: 1100px) {
    .main {
      grid-column: span 9;
    }
    .side {
      grid-column: span 3;
      position: sticky;
      top: 16px;
    }
  }

  /* ── map ── */
  .map {
    padding: 4px 0 8px;
    overflow-x: auto;
  }
  .canvas {
    position: relative;
    display: flex;
    flex-direction: column;
    align-items: center;
    padding: 4px 2px 8px;
    min-width: min-content;
  }
  .canvas > :not(.wires) {
    position: relative;
  }
  .wires {
    position: absolute;
    inset: 0;
    width: 100%;
    height: 100%;
    overflow: visible;
    pointer-events: none;
  }
  /* Lines: style by meaning, colour by role. */
  .w {
    --c: var(--border-strong);
    color: var(--c);
  }
  .w.wan {
    --c: var(--role-wan);
  }
  .w.wan2 {
    --c: var(--role-wan2);
  }
  .w.down {
    --c: var(--danger);
  }
  .w.idle {
    --c: var(--border-strong);
  }
  .w.hot {
    --c: var(--accent);
  }
  .w .line,
  .w .flow {
    fill: none;
    stroke: currentColor;
    stroke-linecap: round;
    stroke-linejoin: round;
  }
  .w .line {
    stroke-width: 2;
  }
  .w.active .line {
    stroke-width: 3;
  }
  .w.standby .line {
    stroke-dasharray: 7 5;
    stroke-linecap: butt;
  }
  .w.down .line,
  .w.idle .line {
    stroke-dasharray: 0.5 5;
  }
  .w.wifi .line {
    stroke-dasharray: 5 4;
    stroke-linecap: butt;
  }
  .w .arrow {
    fill: currentColor;
  }
  /* Traffic flowing from the Internet towards the devices. */
  .w .flow {
    stroke-width: 3;
    stroke-dasharray: 0.1 18;
    color: var(--accent);
    animation: flow 1.4s linear infinite;
  }
  .w.active .flow {
    stroke-width: 2;
    color: var(--surface);
  }
  .w.wifi .flow {
    animation-duration: 1.8s;
  }
  @keyframes flow {
    to {
      stroke-dashoffset: -18.1;
    }
  }
  @media (prefers-reduced-motion: reduce) {
    .w .flow {
      display: none;
    }
  }

  .tier {
    display: flex;
    justify-content: center;
  }
  .node {
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 10px 12px;
    min-height: 56px;
    background: var(--surface);
    border: 1px solid var(--border-strong);
    border-radius: var(--radius-md);
    box-shadow: var(--shadow-1);
    font: inherit;
    color: var(--ink);
    text-align: left;
    cursor: pointer;
    transition:
      border-color 0.15s,
      box-shadow 0.15s;
  }
  .node:hover,
  .up:hover {
    border-color: var(--accent);
  }
  .node.internet {
    border-radius: var(--radius-pill);
    padding: 8px 18px 8px 10px;
  }
  .node.router {
    border: 1px solid var(--accent);
    padding: 12px 14px;
    min-width: 240px;
  }
  .node.sel,
  .up.sel {
    border-color: var(--accent);
    background: var(--accent-tint);
    box-shadow:
      0 0 0 1px var(--accent),
      0 0 0 5px var(--accent-tint);
  }
  .ntext {
    display: flex;
    flex-direction: column;
    min-width: 0;
  }
  .ntext strong {
    font-size: 14px;
    line-height: 18px;
  }
  .kicker {
    font-size: 11px;
    line-height: 14px;
    font-weight: 600;
    color: var(--ink-muted);
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .sub {
    font-size: 12px;
    line-height: 16px;
    color: var(--ink-muted);
  }
  .ico {
    width: 32px;
    height: 32px;
    border-radius: 9px;
    background: var(--surface-sunken);
    color: var(--ink-muted);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .ico.round {
    border-radius: 99px;
    background: var(--accent-tint);
    color: var(--accent-ink);
  }
  .node.port .ico,
  .node.port.lan .ico {
    color: var(--role-lan);
  }
  .node.port.iot .ico {
    color: var(--role-iot);
  }
  .node.port.guest .ico {
    color: var(--role-guest);
  }
  .node.band .ico,
  .node.sat .ico {
    color: var(--accent);
  }
  /* mesh (#250): a weak backhaul shows on the node. */
  .node.sat.weak .ico {
    color: var(--warning-ink, var(--warning));
  }

  /* Uplinks sit on their link, between the Internet and the router. */
  .uplinks {
    display: flex;
    justify-content: center;
    gap: 24px;
    margin: 36px 0;
  }
  .up {
    --c: var(--role-wan);
    display: flex;
    flex-direction: column;
    gap: 3px;
    align-items: center;
    padding: 6px 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    background: var(--surface);
    box-shadow: var(--shadow-1);
    font: inherit;
    color: var(--ink);
    cursor: pointer;
  }
  .up.wan2 {
    --c: var(--role-wan2);
  }
  .up strong {
    font-size: 13px;
    color: var(--c);
  }
  .up.down strong,
  .up.down .sub {
    color: var(--danger);
  }
  .up.idle strong {
    color: var(--ink-muted);
  }

  .groups {
    display: flex;
    gap: 32px;
    align-items: flex-start;
    justify-content: center;
    margin-top: 44px;
    width: 100%;
  }
  .group {
    flex: 1 1 0;
    max-width: 420px;
    display: flex;
    flex-direction: column;
    align-items: flex-start;
    min-width: 0;
  }
  .hub {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    height: 26px;
    padding: 0 10px;
    border: 1px solid var(--border);
    border-radius: var(--radius-pill);
    background: var(--surface-sunken);
    font-size: 11px;
    font-weight: 700;
    letter-spacing: 0.04em;
    text-transform: uppercase;
    color: var(--ink-muted);
    white-space: nowrap;
  }
  .hub .n {
    font-weight: 500;
    letter-spacing: 0;
    text-transform: none;
  }
  .cols {
    display: flex;
    flex-direction: column;
    align-self: stretch;
    gap: 10px;
    margin-top: 10px;
    padding-left: 32px;
  }
  .col {
    display: flex;
    flex-direction: column;
    align-items: stretch;
    min-width: 0;
  }
  .col > .node {
    width: 100%;
    padding: 8px 10px;
    gap: 8px;
  }
  .col .ntext strong {
    overflow-wrap: anywhere;
  }
  .leaves {
    list-style: none;
    margin: 0;
    padding: 10px 0 0 30px;
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .leaves .dev {
    max-width: 100%;
  }
  .dn {
    overflow: hidden;
    text-overflow: ellipsis;
  }
  .empty,
  .note {
    margin: 8px 0 0;
  }
  .devs {
    display: flex;
    flex-wrap: wrap;
    gap: 6px;
    justify-content: center;
  }
  .side .devs,
  .tree .devs {
    justify-content: flex-start;
  }
  .dev {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    height: 24px;
    padding: 0 9px;
    border: 1px solid var(--border);
    border-radius: var(--radius-pill);
    background: var(--surface);
    font-size: 12px;
    font-weight: 500;
    color: var(--ink);
    white-space: nowrap;
    text-decoration: none;
    max-width: 100%;
    overflow: hidden;
    text-overflow: ellipsis;
  }
  a.dev:hover {
    border-color: var(--accent);
  }
  .dot {
    width: 8px;
    height: 8px;
    border-radius: 99px;
    flex-shrink: 0;
    background: var(--ink-muted);
  }
  .dot.lan {
    background: var(--role-lan);
  }
  .dot.guest {
    background: var(--role-guest);
  }
  .dot.iot {
    background: var(--role-iot);
  }
  .cap {
    font-size: 11px;
    line-height: 14px;
    font-weight: 700;
    letter-spacing: 0.04em;
    text-transform: uppercase;
    color: var(--ink-muted);
  }
  .other {
    margin-top: 20px;
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 6px;
  }

  /* Stacked: one column, links run down a rail on the left (phones, narrow cards, many ports). */
  .stack {
    align-items: stretch;
    min-width: 0;
  }
  .stack .node,
  .stack .up {
    min-width: 0;
    max-width: 100%;
  }
  .stack .up strong {
    overflow-wrap: anywhere;
  }
  .stack .tier {
    justify-content: stretch;
  }
  .stack .tier > .node {
    flex: 1;
    min-width: 0;
  }
  .stack .uplinks {
    gap: 8px;
    margin: 28px 0;
  }
  .stack .up {
    flex: 1 1 0;
    min-width: 0;
  }
  .stack .groups {
    flex-direction: column;
    align-items: stretch;
    gap: 16px;
    margin-top: 16px;
    padding-left: 36px;
  }
  .stack .group {
    max-width: none;
  }
  .stack .other {
    align-items: flex-start;
  }

  .legend {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 20px;
    padding-top: 12px;
    border-top: 1px solid var(--border);
  }
  .overline {
    font-size: 11px;
    font-weight: 700;
    letter-spacing: 0.06em;
    text-transform: uppercase;
    color: var(--ink-muted);
  }
  .key {
    display: inline-flex;
    align-items: center;
    gap: 8px;
    font-size: 12px;
  }
  .sw.active {
    --c: var(--role-wan);
  }
  .sw.standby {
    --c: var(--role-wan2);
  }

  /* ── list ── */
  .tree,
  .tree ul {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .tree ul {
    padding-left: 20px;
    border-left: 2px solid var(--border);
    margin: 6px 0 6px 6px;
  }
  .tree li {
    padding: 6px 0;
    font-size: 13px;
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .tree li > :global(*) {
    align-self: flex-start;
  }

  /* ── side ── */
  .tiles {
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 8px;
  }
  .dl {
    margin: 0;
    display: grid;
    grid-template-columns: auto 1fr;
    gap: 8px 12px;
    font-size: 13px;
  }
  .dl dt {
    color: var(--ink-muted);
  }
  .dl dd {
    margin: 0;
    overflow-wrap: anywhere;
  }
  .pick {
    display: flex;
    align-items: center;
    gap: 8px;
    width: 100%;
    min-height: 40px;
    padding: 6px 10px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    font: inherit;
    color: var(--ink);
    cursor: pointer;
  }

  @media (max-width: 639.98px) {
    .node.router {
      min-width: 0;
    }
    .seg button,
    .chip {
      height: var(--touch-target);
    }
    .sep {
      display: none;
    }
    .dev {
      height: 32px;
    }
  }
</style>
