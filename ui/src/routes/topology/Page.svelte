<!--
  @component
  Topology (#37): the network map. Internet and its uplinks, this router, the Ethernet ports with what is
  plugged in and the wired devices behind them, and the router's Wi-Fi bands with their devices. Map or List
  view, filter by connection, device names on or off, and a detail panel for the selected node. Nodes are
  buttons: Tab reaches the map, arrow keys, Home and End move between nodes.
-->
<script lang="ts">
  import { tick } from 'svelte';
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
    type BandNode,
    type Device,
    type Filter,
    type PortNode,
    type UplinkNode,
  } from './model';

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

  const tp = $derived(
    build({
      wan: wan.data,
      ports: ports.data,
      clients: clients.data,
      wireless: radios.data?.status,
      channels: radios.data?.channels,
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
    await Promise.all([clients.reload(), wan.reload(), ports.reload(), radios.reload()]);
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

{#snippet node(id: string, title: string, sub: string, icon?: 'internet' | 'wifi' | 'lan', extra = '')}
  <button
    type="button"
    class={['node', extra, selected === id && 'sel']}
    data-node={id}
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
      <strong>{title}</strong>{#if sub}<span class="sub">{sub}</span>{/if}
    </span>
  </button>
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
    <div class="push"><Toggle label={t('topology.names')} bind:checked={names} /></div>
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
            <div class="tier">
              {@render node(
                'internet',
                t('topology.internet'),
                [
                  policy,
                  tp.uplinks.length === 1
                    ? t('topology.uplinkOne')
                    : t('topology.uplinks', { n: tp.uplinks.length }),
                ]
                  .filter(Boolean)
                  .join(' · '),
                'internet',
              )}
            </div>
            <div class="uplinks">
              {#each tp.uplinks as u (u.id)}
                <div class={['up', u.style, u.role]}>
                  <span class="vline" aria-hidden="true"></span>
                  <button
                    type="button"
                    class={['up-lbl', selected === u.id && 'sel']}
                    data-node={u.id}
                    aria-pressed={selected === u.id}
                    tabindex={selected === u.id ? 0 : -1}
                    onclick={() => (selected = u.id)}
                  >
                    <span class="row"><RoleTag role={u.role} /><strong>{uplinkTitle(u)}</strong></span>
                    <span class="sub num">{uplinkSub(u)}</span>
                  </button>
                  <span class="vline" aria-hidden="true"></span>
                </div>
              {:else}
                <div class="up down">
                  <span class="vline"></span><span class="sub">{t('topology.noUplink')}</span><span
                    class="vline"
                  ></span>
                </div>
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
            <span class="stem" aria-hidden="true"></span>
            <div class="branches">
              {#if filter !== 'wifi'}
                <div class="branch wired">
                  <span class="cap">{t('topology.ethernet')}</span>
                  <div class="kids">
                    {#each tp.ports as p (p.id)}
                      <div class="kid">
                        <span class="pcap">{t('topology.port', { label: p.label })}</span>
                        {@render node(p.id, p.name, portSub(p), 'lan', `port ${p.devices[0]?.net ?? ''}`)}
                        {#if p.devices.length > 1 || (p.devices.length === 1 && p.devices[0]!.name !== p.name)}
                          {@render chipsFor(p.devices)}
                        {/if}
                      </div>
                    {:else}
                      <p class="muted small">{t('topology.noPorts')}</p>
                    {/each}
                  </div>
                  {#if tp.emptyPorts}<span class="muted tiny">
                      {t('topology.emptyPorts', { n: tp.emptyPorts })}
                    </span>{/if}
                </div>
              {/if}
              {#if filter !== 'wired'}
                <div class="branch wifi">
                  <span class="cap">{t('topology.wifi')}</span>
                  <div class="kids">
                    {#each tp.bands as b (b.id)}
                      <div class="kid">
                        {@render node(b.id, bandLabel(b.band), bandSub(b), 'wifi', 'band')}
                        {@render chipsFor(b.devices)}
                      </div>
                    {:else}
                      <p class="muted small">{t('topology.noWifi')}</p>
                    {/each}
                  </div>
                </div>
              {/if}
            </div>
            {#if tp.other.length && filter === 'all'}
              <div class="other">
                <span class="cap">{t('topology.other')}</span>
                {@render chipsFor(tp.other)}
              </div>
            {/if}
          </div>
          <div class="legend">
            <span class="overline">{t('topology.legend.lines')}</span>
            <span class="key"><span class="sw active"></span>{t('topology.legend.active')}</span>
            <span class="key"><span class="sw standby"></span>{t('topology.legend.standby')}</span>
            <span class="key"><span class="sw down"></span>{t('topology.legend.down')}</span>
            {#if tp.uplinks.some((u) => u.style === 'idle')}
              <span class="key"><span class="sw idle"></span>{t('topology.legend.idle')}</span>
            {/if}
            <span class="key"><span class="sw wired"></span>{t('topology.legend.wired')}</span>
            <span class="key"><span class="sw wifi"></span>{t('topology.legend.wifi')}</span>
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
                {#each tp.uplinks as u (u.id)}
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
                {t(`topology.state.${u.state}`)}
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
    container: map / inline-size;
    --line: var(--border-strong);
    display: flex;
    flex-direction: column;
    align-items: center;
    padding: 8px 0;
    overflow-x: auto;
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
    font: inherit;
    color: var(--ink);
    text-align: left;
    cursor: pointer;
  }
  .node.router {
    border-color: var(--accent);
    padding: 12px 14px;
    min-width: 240px;
  }
  .node.sel,
  .up-lbl.sel {
    border: 2px solid var(--accent);
    background: var(--accent-tint);
    box-shadow: 0 0 0 4px var(--accent-tint);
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
  .node.lan .ico,
  .node.port.lan .ico {
    color: var(--role-lan);
  }
  .node.port.iot .ico {
    color: var(--role-iot);
  }
  .node.port.guest .ico {
    color: var(--role-guest);
  }
  .uplinks {
    display: flex;
    justify-content: center;
    gap: 24px;
  }
  .up {
    display: flex;
    flex-direction: column;
    align-items: center;
    --c: var(--role-wan);
  }
  .up.wan2 {
    --c: var(--role-wan2);
  }
  .vline {
    display: block;
    width: 0;
    height: 22px;
    border-left: 3px solid var(--c);
  }
  .up.standby .vline {
    border-left: 2px dashed var(--c);
  }
  .up.down .vline {
    border-left: 2px dotted var(--danger);
  }
  .up.idle .vline {
    border-left: 2px dotted var(--border-strong);
  }
  .up-lbl {
    display: flex;
    flex-direction: column;
    gap: 3px;
    align-items: center;
    padding: 6px 10px;
    border: 1px solid transparent;
    border-radius: var(--radius-md);
    background: transparent;
    font: inherit;
    color: var(--ink);
    cursor: pointer;
  }
  .up-lbl strong {
    font-size: 13px;
    color: var(--c);
  }
  .up.down .up-lbl strong {
    color: var(--danger);
  }
  .up.idle .up-lbl strong {
    color: var(--ink-muted);
  }
  .stem {
    width: 0;
    height: 20px;
    border-left: 2px solid var(--line);
  }
  .branches {
    display: flex;
    gap: 32px;
    align-items: flex-start;
    justify-content: center;
    width: 100%;
  }
  .branch {
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 8px;
    min-width: 0;
  }
  .cap,
  .pcap {
    font-size: 11px;
    line-height: 14px;
    font-weight: 700;
    letter-spacing: 0.04em;
    text-transform: uppercase;
    color: var(--ink-muted);
  }
  .pcap {
    text-transform: none;
    letter-spacing: 0;
    font-weight: 600;
  }
  .kids {
    display: flex;
    gap: 12px;
    align-items: flex-start;
    position: relative;
    padding-top: 18px;
  }
  .kid {
    position: relative;
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 6px;
    width: 120px;
    padding-top: 2px;
  }
  /* Tree connectors: a bar across the top of the siblings and a drop to each node. */
  .kid::before {
    content: '';
    position: absolute;
    top: -18px;
    left: -6px;
    right: -6px;
    border-top: 2px solid var(--line);
  }
  .kid:first-child::before {
    left: 50%;
  }
  .kid:last-child::before {
    right: 50%;
  }
  .kid:only-child::before {
    display: none;
  }
  .kid::after {
    content: '';
    position: absolute;
    top: -18px;
    left: 50%;
    height: 18px;
    border-left: 2px solid var(--line);
  }
  .wifi .kid::before {
    border-top-style: dashed;
  }
  .wifi .kid::after {
    border-left-style: dashed;
  }
  .kid .node {
    width: 100%;
    padding: 8px 10px;
    gap: 8px;
  }
  .kid .ntext strong {
    overflow-wrap: anywhere;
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
  .other {
    margin-top: 16px;
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 6px;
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
  .sw {
    width: 28px;
    height: 0;
  }
  .sw.active {
    border-top: 3px solid var(--role-wan);
  }
  .sw.standby {
    border-top: 2px dashed var(--role-wan2);
  }
  .sw.down {
    border-top: 2px dotted var(--danger);
  }
  .sw.idle {
    border-top: 2px dotted var(--border-strong);
  }
  .sw.wired {
    border-top: 2px solid var(--border-strong);
  }
  .sw.wifi {
    border-top: 2px dashed var(--border-strong);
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

  @container map (max-width: 819.98px) {
    .branches {
      flex-direction: column;
      align-items: stretch;
      gap: 20px;
    }
    .branch {
      align-items: stretch;
    }
    .kids {
      flex-direction: column;
      align-items: stretch;
      padding-top: 0;
      padding-left: 18px;
      gap: 10px;
      border-left: 2px solid var(--line);
    }
    .wifi .kids {
      border-left-style: dashed;
    }
    .kid {
      width: auto;
      align-items: flex-start;
    }
    .kid::before {
      display: block;
      top: 28px;
      left: -18px;
      right: auto;
      width: 16px;
    }
    .kid:first-child::before,
    .kid:last-child::before,
    .kid:only-child::before {
      display: block;
      left: -18px;
      right: auto;
    }
    .kid::after {
      display: none;
    }
    .devs {
      justify-content: flex-start;
    }
    .cap {
      align-self: flex-start;
    }
  }
  @media (max-width: 639.98px) {
    .uplinks {
      gap: 8px;
    }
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
