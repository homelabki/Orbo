<!--
  @component
  LAN & VLANs (#43): the ports and their roles (the setup wizard's editor), the local networks with their
  address and DHCP settings, fixed addresses and bridge VLANs. Every edit is staged into safe apply (pending
  banner, apply with rollback, Keep / Revert); the shell does the rest.
-->
<script lang="ts">
  import { readConfigs } from '$lib/states/configs';
  import { untrack } from 'svelte';
  import { backend, type PortInfo } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Button from '$lib/components/Button.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import type { PageProps } from '../index';
  import { hasWwan, opt } from '../internet/ops';
  import { stage } from '../internet/stage';
  import { modeOf, upstreamOf } from '../internet/mode'; // router mode (#290)
  import { href } from '$lib/router.svelte';
  import { settingPath } from '$lib/search/focus';
  import { howText, netTitle } from './format';
  import { tn } from '../wifi/format';
  import CableHealth from './CableHealth.svelte'; // cable health (#393)
  import LeaseModal from './LeaseModal.svelte';
  import LeasesCard from './LeasesCard.svelte';
  import {
    advancedSections,
    devicesIn,
    isShared,
    portsOf,
    readLeases,
    readNetworks,
    readVlans,
    shareOps,
    sideNets,
    ssidsOf,
    uciText,
    type Configs,
    type Lease,
    type Vlan,
  } from './model';
  import NetworkCard from './NetworkCard.svelte';
  import { VLAN } from '../setup/ports/roles';
  import PortsCard from './PortsCard.svelte';
  import VlanModal from './VlanModal.svelte';
  import VlansCard from './VlansCard.svelte';

  let { query }: PageProps = $props();

  const CONFIGS = ['network', 'dhcp', 'wireless', 'firewall', 'orbo'];

  const loadConfigs = () => readConfigs<Configs>(CONFIGS, 'network');

  const cfg = resource(loadConfigs);
  const ports = resource(() => backend.ports.list(), { poll: 5_000 });
  const roles = resource(() => backend.ports.getRoles());
  const leases = resource(() => backend.hosts.leases(), { poll: 30_000 });
  const board = resource(() => backend.system.board());
  // switch mode (#401): the ports only; the networks are the main router's.
  const isSwitch = $derived(!!cfg.data && modeOf(cfg.data) === 'switch');
  const ifaces = resource(() => backend.network.interfaces(), { poll: 60_000, connection: null });
  const clients = resource(() => backend.clients.list(), { poll: 30_000, connection: null });

  // Read everything again after each safe-apply step (staged, applied, kept, reverted, rolled back).
  let version = $state(0);
  let seen: string | null = null;
  $effect(() => {
    const k = apply.step;
    untrack(() => {
      if (seen !== null && k !== seen) {
        void cfg.reload();
        void ports.reload();
        void roles.reload();
        version++;
      }
      seen = k;
    });
  });

  const nets = $derived(cfg.data ? readNetworks(cfg.data) : []);
  const vlans = $derived(cfg.data ? readVlans(cfg.data, nets) : []);
  const statics = $derived(cfg.data ? readLeases(cfg.data) : []);
  const known = $derived(leases.data?.dhcp_leases ?? []);
  const portList = $derived(ports.data ?? []);
  const here = $derived(portList.find((p) => p.is_request_port));
  const total = $derived(nets.reduce((n, x) => n + devicesIn(x, known), 0));

  // svelte-ignore state_referenced_locally
  let selected = $state(query.get('network') ?? 'lan');
  const current = $derived(nets.find((n) => n.id === selected) ?? nets[0]);
  // `?network=<id>` (from the search) picks the network to edit.
  $effect(() => {
    const id = query.get('network');
    if (id) untrack(() => (selected = id));
  });

  type Dialog = { kind: 'lease'; lease?: Lease } | { kind: 'vlan'; vlan?: Vlan };
  let dialog = $state<Dialog | null>(null);

  function netName(p: PortInfo): string {
    if (p.role === 'wan') return t('setup.ports.net.wan');
    if (p.role === 'wan2') return t('setup.ports.net.wan2');
    if (p.role === 'off') return t('setup.ports.net.off');
    if (p.role === 'tv') return t('setup.ports.net.tv'); // #425
    if (p.role === 'trunk') return t('setup.ports.net.trunk');
    if (isSwitch && p.role !== 'lan')
      return t('lan.ports.onVlan', { name: t(`setup.ports.net.${p.role}`), vlan: VLAN[p.role] ?? 1 });
    const n = nets.find((x) => x.role === p.role && ['lan', 'guest', 'iot'].includes(x.id));
    const name = n ? netTitle(n) : t(`setup.ports.net.${p.role}`);
    return n?.vlan && n.vlan > 1 ? t('lan.ports.onVlan', { name, vlan: n.vlan }) : name;
  }

  function edit(id: string) {
    selected = id;
    requestAnimationFrame(() => {
      const el = document.getElementById('dhcp');
      // Reduced motion (#71): jump instead of scrolling smoothly.
      const smooth = !window.matchMedia?.('(prefers-reduced-motion: reduce)').matches;
      el?.scrollIntoView({ block: 'start', behavior: smooth ? 'smooth' : 'auto' });
      el?.querySelector<HTMLInputElement>('input')?.focus({ preventScroll: true });
    });
  }

  const advanced = $derived.by(() => {
    if (!cfg.data) return null;
    const a = advancedSections(cfg.data);
    return { network: uciText(a.network), dhcp: uciText(a.dhcp) };
  });
</script>

{#if (cfg.status === 'loading' || ports.status === 'loading') && !(cfg.data && ports.data)}
  <LoadingSkeleton shape="grid" count={3} what={t('lan.what')} />
{:else if !cfg.data || !ports.data}
  {const error = $derived(cfg.error ?? ports.error)}
  {#if error}
    <ErrorBanner
      {error}
      what={t('lan.what')}
      reassure
      at={cfg.failedAt ?? ports.failedAt}
      retrying={cfg.refreshing || ports.refreshing}
      onRetry={() => Promise.all([cfg.reload(), ports.reload()])}
    />
  {/if}
{:else}
  {const c = $derived(cfg.data)}
  <div class="head">
    <div class="head-text">
      {#if isSwitch}
        {const up = $derived(upstreamOf(ifaces.data))}
        <h2 class="title">
          {t('lan.switch.head', { n: portList.length, used: portList.filter((p) => p.carrier).length })}
        </h2>
        <p class="lead">
          {t('lan.switch.lead', { gateway: up.gateway ?? t('ap.yourRouter'), address: up.address ?? '…' })}
        </p>
      {:else}
        <h2 class="title">{tn('lan.head', nets.length, { devices: total })}</h2>
        <p class="lead">{t('lan.lead')}</p>
      {/if}
      <!-- router mode (#290) -->
      {#if cfg.data}
        <p class="lead mode">
          {t('lan.mode', { mode: t(`internet.mode.${modeOf(cfg.data)}`) })}
          · <a href={href(settingPath('/internet', 'mode'))}>{t('lan.mode.change')}</a>
        </p>
      {/if}
    </div>
    {#if !isSwitch}
      <Button variant="primary" icon="plus" onclick={() => (dialog = { kind: 'vlan' })}>
        {t('lan.addNetwork')}
      </Button>
    {/if}
  </div>

  {#if ports.error}
    <ErrorBanner
      error={ports.error}
      what={t('lan.ports.what')}
      onRetry={ports.reload}
      retrying={ports.refreshing}
    />
  {/if}

  <div id="ports">
    <PortsCard
      ports={portList}
      suggested={roles.data?.suggested ?? {}}
      model={board.data?.model ?? ''}
      {netName}
      {isSwitch}
      tv={roles.data?.tv}
      clients={clients.data}
      wwan={cfg.data && hasWwan(cfg.data)
        ? (opt(cfg.data.wireless?.wwan, 'ssid') ?? opt(cfg.data.wireless?.wwan, 'bssid') ?? '')
        : undefined}
    />
  </div>

  <!-- cable health (#393) -->
  <div id="cables"><CableHealth ports={portList} /></div>

  {#if !isSwitch}
    <!-- Scrolls sideways when the columns do not fit: focusable so the keyboard can scroll it. -->
    <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
    <div class="table-wrap" tabindex="0" role="region" aria-label={t('lan.nets.title')}>
      <table>
        <caption class="sr-only">{t('lan.nets.title')}</caption>
        <thead>
          <tr>
            <th scope="col">{t('lan.nets.network')}</th>
            <th scope="col">{t('lan.nets.address')}</th>
            <th scope="col">{t('lan.nets.how')}</th>
            <th scope="col">{t('lan.nets.ports')}</th>
            <th scope="col">{t('lan.nets.wifi')}</th>
            <th scope="col" class="end">{t('lan.nets.devices')}</th>
            <th scope="col" class="end"><span class="sr-only">{t('lan.actions')}</span></th>
          </tr>
        </thead>
        <tbody>
          {#each nets as n (n.id)}
            {const np = $derived(portsOf(n, portList, vlans))}
            {const ssids = $derived(ssidsOf(c, n.id))}
            <tr class={{ sel: current?.id === n.id }} id="network-{n.id}">
              <td>
                <span class="name">
                  <RoleTag role={n.role}>
                    {n.custom ? t('lan.vlan.tag') : t(`setup.ports.tag.${n.role}`)}
                  </RoleTag>
                  <strong>{netTitle(n)}</strong>
                </span>
              </td>
              <td class="num">{n.address}/{n.mask}</td>
              <td>{howText(n)}</td>
              <td>
                <span class="chips">
                  {#each np as p (p.device)}<span class="chip num">
                      {t('ports.port', { label: p.label })}
                    </span>{/each}
                  {#if !np.length}<span class="muted">{t('lan.nets.noPorts')}</span>{/if}
                </span>
              </td>
              <td>
                <span class="chips">
                  {#each ssids as s (s)}<span class="chip">{s}</span>{/each}
                  {#if !ssids.length}<span class="muted">{t('lan.nets.noWifi')}</span>{/if}
                </span>
              </td>
              <td class="end num"><strong>{devicesIn(n, known)}</strong></td>
              <td class="end">
                <Button
                  size="sm"
                  aria-label={t('lan.nets.edit', { name: netTitle(n) })}
                  aria-pressed={current?.id === n.id}
                  onclick={() => edit(n.id)}
                >
                  {t('lan.edit')}
                </Button>
              </td>
            </tr>
          {/each}
        </tbody>
      </table>
    </div>

    <ul class="m-nets" aria-label={t('lan.nets.title')}>
      {#each nets as n (n.id)}
        {const np = $derived(portsOf(n, portList, vlans))}
        {const ssids = $derived(ssidsOf(c, n.id))}
        <li class={{ sel: current?.id === n.id }}>
          <div class="m-head">
            <RoleTag role={n.role}>{n.custom ? t('lan.vlan.tag') : t(`setup.ports.tag.${n.role}`)}</RoleTag>
            <strong>{netTitle(n)}</strong>
            <span class="m-dev num">{tn('lan.leases.meta', devicesIn(n, known))}</span>
          </div>
          <span class="num">{n.address}/{n.mask} · {howText(n)}</span>
          <span class="muted small">
            {[
              np.map((p) => t('ports.port', { label: p.label })).join(', ') || t('lan.nets.noPorts'),
              ssids.join(', ') || t('lan.nets.noWifi'),
            ].join(' · ')}
          </span>
          <Button
            size="lg"
            aria-label={t('lan.nets.edit', { name: netTitle(n) })}
            aria-pressed={current?.id === n.id}
            onclick={() => edit(n.id)}
          >
            {t('lan.edit')}
          </Button>
        </li>
      {/each}
    </ul>

    <div class="grid">
      <div class="wide" id="dhcp">
        {#if current}
          {#key `${current.id}:${version}`}
            <NetworkCard
              network={current}
              networks={nets}
              cfg={c}
              browserHere={!here || here.role === current.role}
            />
          {/key}
        {/if}
      </div>
      <div class="narrow">
        <div id="leases">
          <LeasesCard
            cfg={c}
            leases={statics}
            networks={nets}
            onadd={() => (dialog = { kind: 'lease' })}
            onedit={(l) => (dialog = { kind: 'lease', lease: l })}
          />
        </div>
        <div id="vlans">
          <VlansCard
            {vlans}
            ports={portList}
            onadd={() => (dialog = { kind: 'vlan' })}
            onedit={(v) => (dialog = { kind: 'vlan', vlan: v })}
            shared={sideNets(nets).length ? isShared(c, nets) : undefined}
            onshare={(on) => stage(shareOps(c, nets, on), t(on ? 'lan.label.share' : 'lan.label.unshare'))}
          />
        </div>
      </div>
    </div>
  {/if}

  {#if advanced}
    <details class="advanced">
      <summary>
        <strong>{t('lan.advanced.title')}</strong>
        <span class="muted small">{t('lan.advanced.text')}</span>
      </summary>
      <div class="files">
        <div class="file">
          <span class="path">/etc/config/network</span>
          <pre>{advanced.network}</pre>
        </div>
        <div class="file">
          <span class="path">/etc/config/dhcp</span>
          <pre>{advanced.dhcp}</pre>
        </div>
      </div>
    </details>
  {/if}

  {#if dialog?.kind === 'lease'}
    <LeaseModal
      cfg={c}
      networks={nets}
      leases={statics}
      lease={dialog.lease}
      {known}
      onclose={() => (dialog = null)}
    />
  {:else if dialog?.kind === 'vlan'}
    <VlanModal cfg={c} networks={nets} ports={portList} vlan={dialog.vlan} onclose={() => (dialog = null)} />
  {/if}
{/if}

<style>
  .head {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 12px 16px;
  }
  .head-text {
    flex: 1 1 320px;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }
  .title {
    margin: 0;
    font-size: 20px;
    line-height: 28px;
    font-weight: 600;
  }
  .lead {
    margin: 0;
    color: var(--ink-muted);
  }
  .muted {
    color: var(--ink-muted);
    margin: 0;
  }
  .small {
    font-size: 13px;
  }
  .table-wrap {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
    /* positioned: keeps the sr-only header text inside the scroller, not widening the page */
    position: relative;
    overflow-x: auto;
  }
  table {
    width: 100%;
    border-collapse: collapse;
    font-size: 13px;
  }
  th {
    text-align: left;
    font-size: 12px;
    font-weight: 600;
    color: var(--ink-muted);
    padding: 12px 16px;
    border-bottom: 1px solid var(--border);
    white-space: nowrap;
  }
  td {
    padding: 12px 16px;
    border-bottom: 1px solid var(--border);
    vertical-align: middle;
  }
  tr:last-child td {
    border-bottom: 0;
  }
  tr.sel td {
    background: var(--accent-tint);
  }
  .end {
    text-align: right;
  }
  .num {
    font-variant-numeric: tabular-nums;
    white-space: nowrap;
  }
  .name {
    display: flex;
    align-items: center;
    gap: 10px;
    white-space: nowrap;
  }
  .chips {
    display: flex;
    flex-wrap: wrap;
    gap: 6px;
  }
  .chip {
    display: inline-flex;
    align-items: center;
    height: 22px;
    padding: 0 8px;
    border: 1px solid var(--border);
    border-radius: var(--radius-pill);
    font-size: 12px;
    font-weight: 500;
    white-space: nowrap;
    background: var(--surface);
  }
  .m-nets {
    display: none;
    margin: 0;
    padding: 0;
    list-style: none;
    flex-direction: column;
    gap: 10px;
  }
  .m-nets li {
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding: 12px 16px 16px;
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    font-size: 13px;
  }
  .m-nets li.sel {
    border-color: var(--accent);
  }
  .m-head {
    display: flex;
    align-items: center;
    gap: 8px;
    font-size: 15px;
  }
  .m-dev {
    margin-left: auto;
    font-size: 12px;
    color: var(--ink-muted);
  }
  .m-nets .num {
    white-space: normal;
  }
  @media (max-width: 639.98px) {
    .table-wrap {
      display: none;
    }
    .m-nets {
      display: flex;
    }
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
    display: flex;
    flex-direction: column;
    gap: 16px;
    scroll-margin-top: 80px;
  }
  @container page (min-width: 1000px) {
    .wide {
      grid-column: span 7;
    }
    .narrow {
      grid-column: span 5;
    }
  }
  .advanced {
    background: var(--surface);
    border: 1px solid var(--border);
    border-radius: var(--radius-lg);
    box-shadow: var(--shadow-1);
    padding: 16px 20px;
  }
  summary {
    cursor: pointer;
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 4px 10px;
    min-height: 24px;
  }
  .files {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 320px), 1fr));
    gap: 16px;
    margin-top: 14px;
  }
  .file {
    display: flex;
    flex-direction: column;
    gap: 6px;
    min-width: 0;
  }
  .path {
    font-family: var(--font-mono);
    font-size: 12px;
    color: var(--ink-muted);
  }
  pre {
    margin: 0;
    padding: 14px 16px;
    background: var(--surface-sunken);
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    font-family: var(--font-mono);
    font-size: 12px;
    line-height: 18px;
    color: var(--ink);
    white-space: pre;
    overflow-x: auto;
    max-height: 480px;
  }
  @media (pointer: coarse) {
    summary {
      min-height: var(--touch-target);
    }
  }
</style>
