<!--
  @component
  Firewall (#49): the zones (Internet, Home, Guest, Smart home) with plain-language reachability, the
  From × To matrix, zone policies and the traffic rules LuCI manages (read-only). Zone edits are staged into
  safe apply (pending banner, apply with rollback, Keep / Revert); the shell does the rest.
  Port forwarding (#50) has its own card (ForwardsCard); UPnP and DMZ (#51) theirs (UpnpCard, DmzCard).
-->
<script lang="ts">
  import { readConfigs } from '$lib/states/configs';
  import { clockTime } from '$lib/apply/format';
  import { untrack } from 'svelte';
  import { backend } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import Icon from '$lib/components/Icon.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import { href } from '$lib/router.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import ForwardsCard from './ForwardsCard.svelte'; // port forwarding (#50)
  import { readDevices } from './forwards'; // port forwarding (#50)
  import DmzCard from './DmzCard.svelte'; // upnp (#51)
  import ReflectorCard from './ReflectorCard.svelte'; // casting and printers (#362)
  import UpnpCard from './UpnpCard.svelte'; // upnp (#51)
  import BanipCard from './BanipCard.svelte'; // banip (#364)
  import {
    browserZone,
    flows,
    inSubnet,
    luciOnly,
    matrix as buildMatrix,
    readRules,
    readZones,
    sectionsOf,
    type Configs,
    type Zone,
  } from './model';
  import { uciText } from '$lib/uci-text';
  import PolicyModal from './PolicyModal.svelte';
  import RulesCard from './RulesCard.svelte';
  import ZoneMatrix from './ZoneMatrix.svelte';
  import ZonesModal from './ZonesModal.svelte';

  // dhcp: fixed addresses name the devices a port forward goes to (#50).
  // upnpd: UPnP on/off (#51), absent while miniupnpd is not installed.
  // wireless: router mode or not (the Wi-Fi uplink), for the one Internet zone (#293).
  const CONFIGS = ['firewall', 'network', 'orbo', 'dhcp', 'upnpd', 'wireless'];

  const loadConfigs = () => readConfigs<Configs>(CONFIGS, 'firewall');

  const cfg = resource(loadConfigs);
  const leases = resource(() => backend.hosts.leases(), { poll: 60_000 });
  // port forwarding (#50): devices the forward dialog offers.
  const hints = resource(() => backend.hosts.hints(), { poll: 60_000 });
  const blocked = resource(
    () => backend.events.list({ type: 'firewall-block', since: Math.floor(Date.now() / 1000) - 86_400 }),
    { poll: 60_000 },
  );

  // Read the config again after each safe-apply step (staged, applied, kept, reverted, rolled back).
  let seen: string | null = null;
  $effect(() => {
    const k = apply.step;
    untrack(() => {
      if (seen !== null && k !== seen) void cfg.reload();
      seen = k;
    });
  });

  const zones = $derived(cfg.data ? readZones(cfg.data) : []);
  const m = $derived(cfg.data ? buildMatrix(cfg.data, zones) : null);
  const reach = $derived(cfg.data ? flows(cfg.data, zones) : []);
  const rules = $derived(cfg.data ? readRules(cfg.data, zones) : []);
  const extra = $derived.by(() => {
    if (!cfg.data) return 0;
    const o = luciOnly(cfg.data);
    return o.nat + o.ipsets + o.includes;
  });
  const browser = $derived(browserZone(zones, location.hostname));
  // port forwarding (#50)
  const targets = $derived(
    cfg.data ? readDevices(cfg.data, zones, leases.data?.dhcp_leases, hints.data) : [],
  );

  /** Exposed: the router or a local zone is open to the internet. */
  const open = $derived(
    !!m &&
      zones.some(
        (a) =>
          a.internet &&
          (a.input === 'ACCEPT' || zones.some((b) => !b.internet && m.get(a.name, b.name).allowed)),
      ),
  );

  const attempts = $derived(blocked.data?.events.reduce((n, e) => n + (e.count ?? 1), 0) ?? 0);
  const latest = $derived(blocked.data?.events[0]);
  const time = clockTime;

  function uplinks(z: Zone, c: Configs): string {
    const names = z.networks
      .filter((n) => !n.endsWith('6') && c.network?.[n])
      .map((n) => {
        const s = c.orbo?.[n];
        const name = s?.name;
        return typeof name === 'string' && name ? name : n;
      });
    return names.join(' + ') || t('firewall.zone.noNetwork');
  }

  function devices(z: Zone): string {
    const l = leases.data?.dhcp_leases ?? [];
    const n = l.filter((x) => x.ipaddr && z.subnets.some((s) => inSubnet(x.ipaddr!, s))).length;
    return n === 0
      ? t('firewall.zone.noDevices')
      : n === 1
        ? t('firewall.zone.device')
        : t('firewall.zone.devices', { count: n });
  }

  type Dialog = { kind: 'zones' } | { kind: 'policy'; zone: Zone };
  let dialog = $state<Dialog | null>(null);

  const advanced = $derived.by(() => {
    const c = cfg.data;
    if (!c) return '';
    return uciText([
      ...sectionsOf(c.firewall, 'defaults'),
      ...sectionsOf(c.firewall, 'zone'),
      ...sectionsOf(c.firewall, 'forwarding'),
      ...sectionsOf(c.firewall, 'redirect'), // port forwarding (#50)
    ]);
  });
</script>

{#if cfg.status === 'loading' && !cfg.data}
  <LoadingSkeleton shape="grid" count={2} what={t('firewall.what')} />
{:else if !cfg.data}
  {#if cfg.error}
    <ErrorBanner
      error={cfg.error}
      what={t('firewall.what')}
      reassure
      at={cfg.failedAt}
      retrying={cfg.refreshing}
      onRetry={cfg.reload}
    />
  {/if}
{:else}
  {const c = $derived(cfg.data)}
  <div class="head">
    <span class={['shield', open && 'warn']}><Icon name="firewall" size={22} /></span>
    <div class="head-text">
      <h2 class="title">
        {open ? t('firewall.head.open') : t('firewall.head.safe')}
        {#if !open}
          {attempts === 0
            ? t('firewall.head.none')
            : attempts === 1
              ? t('firewall.head.blockedOne')
              : t('firewall.head.blocked', { count: attempts })}
        {/if}
      </h2>
      <span class="muted small">
        {#if open}
          {t('firewall.head.openText')}
        {:else if latest}
          {t('firewall.head.latest', { what: t(latest.key, latest.params) })}
          <span class="num">{time(latest.ts)}</span>.
        {/if}
        <a href={href('/logs')}>{t('firewall.head.events')}</a>
      </span>
    </div>
    <Badge tone="success">{t('firewall.badge.on')}</Badge>
  </div>

  <div class="grid">
    <div class="wide" id="firewall-reach">
      <Card title={t('firewall.reach.title')} meta={t('firewall.reach.meta', { count: zones.length })}>
        <ul class="tiles" aria-label={t('firewall.reach.tiles')}>
          {#each zones as z (z.name)}
            <li class="tile">
              <div class="tile-head">
                <span class="zone-ico {z.role}"><Icon name={z.icon} size={18} /></span>
                <strong>{z.label}</strong>
              </div>
              <span class="muted tiny num">
                {z.internet ? uplinks(z, c) : z.subnets.join(', ') || t('firewall.zone.noNetwork')}<br />
                {z.internet ? t('firewall.zone.untrusted') : devices(z)}
              </span>
            </li>
          {/each}
        </ul>
        <ul class="flows">
          {#each reach as f (`${f.from.name}>${f.to.name}`)}
            <li>
              <span class="pair" aria-hidden="true">
                <RoleTag role={f.from.role}>{f.from.label}</RoleTag>
                <Icon name="chevron-right" size={16} />
                <RoleTag role={f.to.role}>{f.to.label}</RoleTag>
              </span>
              <span class="sentence"><strong>{f.verdict}</strong> <span class="muted">{f.why}</span></span>
              <Badge tone={f.tone}>{t(`firewall.cell.${f.state}`)}</Badge>
            </li>
          {/each}
        </ul>
      </Card>
    </div>

    <div class="narrow" id="firewall-matrix">
      <Card title={t('firewall.matrix.title')} meta={t('firewall.matrix.meta')}>
        {#if m}<ZoneMatrix matrix={m} />{/if}
        <p class="muted tiny">{t('firewall.matrix.note')}</p>
        <div class="row">
          <Button size="sm" iconEnd="chevron-right" onclick={() => (dialog = { kind: 'zones' })}>
            {t('firewall.matrix.edit')}
          </Button>
        </div>
      </Card>
    </div>

    <!-- port forwarding (#50) -->
    <div class="full">
      <ForwardsCard cfg={c} {zones} devices={targets} />
    </div>

    <!-- upnp (#51) -->
    <div class="wide">
      <UpnpCard cfg={c} devices={targets} />
    </div>
    <div class="narrow">
      <DmzCard cfg={c} {zones} devices={targets} />
    </div>

    <!-- casting and printers (#362) -->
    <div class="full">
      <ReflectorCard cfg={c} {zones} />
    </div>

    <!-- banip (#364) -->
    <div class="full">
      <BanipCard />
    </div>

    <div class="wide top" id="firewall-zones">
      <Card title={t('firewall.policy.title')} meta={t('firewall.policy.meta')}>
        <table class="policies">
          <thead>
            <tr>
              <th scope="col">{t('firewall.policy.zone')}</th>
              <th scope="col">{t('firewall.policy.input')}</th>
              <th scope="col">{t('firewall.policy.forward')}</th>
              <th scope="col"><span class="sr-only">{t('firewall.save')}</span></th>
            </tr>
          </thead>
          <tbody>
            {#each zones as z (z.name)}
              <tr id="zone-{z.name}">
                <th scope="row">
                  <!-- one Internet zone (#293): search entries point at each fw4 zone's row -->
                  {#each z.members.slice(1) as mz (mz.name)}<span id="zone-{mz.name}"></span>{/each}
                  <RoleTag role={z.role}>{z.label}</RoleTag>
                  {#if browser?.name === z.name}
                    <span class="here">{t('firewall.policy.youAreHere')}</span>
                  {/if}
                </th>
                <td data-label={t('firewall.policy.input')}>
                  <Badge tone={z.input === 'ACCEPT' ? (z.internet ? 'warning' : 'success') : 'neutral'}>
                    {t(`firewall.policy.${z.input}`)}
                  </Badge>
                </td>
                <td data-label={t('firewall.policy.forward')}>
                  <Badge tone={z.forward === 'ACCEPT' ? 'success' : 'neutral'}>
                    {t(`firewall.policy.${z.forward}`)}
                  </Badge>
                </td>
                <td class="act">
                  <Button
                    variant="ghost"
                    size="sm"
                    aria-label={t('firewall.policy.edit', { zone: z.label })}
                    onclick={() => (dialog = { kind: 'policy', zone: z })}
                  >
                    {t('firewall.edit')}
                  </Button>
                </td>
              </tr>
            {/each}
          </tbody>
        </table>
      </Card>
    </div>

    <div class="narrow" id="firewall-rules">
      <RulesCard {rules} {extra} />
    </div>
  </div>

  <details class="advanced">
    <summary>
      <strong>{t('firewall.advanced.title')}</strong>
      <span class="muted small">{t('firewall.advanced.text')}</span>
    </summary>
    <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
    <pre tabindex="0" aria-label={t('firewall.advanced.title')}>{advanced}</pre>
  </details>

  {#if dialog?.kind === 'zones' && m}
    <ZonesModal cfg={c} {zones} matrix={m} onclose={() => (dialog = null)} />
  {:else if dialog?.kind === 'policy'}
    <PolicyModal zone={dialog.zone} {browser} onclose={() => (dialog = null)} />
  {/if}
{/if}

<style>
  /* A link inside a sentence is underlined, not told apart by colour alone (WCAG 1.4.1, #71). */
  .muted a {
    text-decoration: underline;
  }
  .head {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 12px 16px;
  }
  .shield {
    width: 44px;
    height: 44px;
    border-radius: var(--radius-md);
    background: var(--success-tint);
    color: var(--success);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .shield.warn {
    background: var(--warning-tint);
    color: var(--warning);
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
  }
  .grid > * > :global(*) {
    flex: 1;
  }
  @container page (min-width: 1000px) {
    .grid {
      align-items: stretch;
    }
    .wide {
      grid-column: span 7;
    }
    .narrow {
      grid-column: span 5;
    }
    .top {
      align-self: start;
    }
  }
  .tiles {
    list-style: none;
    margin: 0;
    padding: 0;
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(min(100%, 140px), 1fr));
    gap: 10px;
  }
  .tile {
    display: flex;
    flex-direction: column;
    gap: 8px;
    padding: 12px;
    border: 1px solid var(--border);
    border-radius: var(--radius-md);
    background: var(--surface);
    min-width: 0;
    overflow-wrap: anywhere;
  }
  .tile-head {
    display: flex;
    align-items: center;
    gap: 8px;
    font-size: 14px;
  }
  .zone-ico {
    width: 32px;
    height: 32px;
    border-radius: 8px;
    background: var(--ink-muted);
    color: var(--on-role);
    display: flex;
    align-items: center;
    justify-content: center;
    flex-shrink: 0;
  }
  .zone-ico.wan,
  .zone-ico.wan2 {
    background: var(--role-wan);
  }
  .zone-ico.lan {
    background: var(--role-lan);
  }
  .zone-ico.guest {
    background: var(--role-guest);
  }
  .zone-ico.iot {
    background: var(--role-iot);
  }
  .flows {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  .flows li {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 6px 10px;
    padding: 9px 0;
    border-bottom: 1px solid var(--border);
    font-size: 13px;
  }
  .flows li:last-child {
    border-bottom: 0;
  }
  .pair {
    display: flex;
    align-items: center;
    gap: 6px;
    width: 200px;
    flex-shrink: 0;
    color: var(--ink-muted);
  }
  .sentence {
    flex: 1 1 200px;
    min-width: 0;
  }
  .row {
    display: flex;
    align-items: center;
    gap: 8px;
    margin-top: auto;
  }
  .policies {
    width: 100%;
    border-collapse: collapse;
    font-size: 13px;
  }
  .policies th,
  .policies td {
    padding: 8px;
    text-align: left;
    border-bottom: 1px solid var(--border);
    vertical-align: middle;
  }
  .policies thead th {
    font-size: 12px;
    font-weight: 600;
    color: var(--ink-muted);
  }
  .policies tbody tr:last-child > * {
    border-bottom: 0;
  }
  .policies tbody th {
    font-weight: 400;
  }
  .here {
    display: block;
    margin-top: 4px;
    font-size: 12px;
    color: var(--accent);
  }
  .act {
    text-align: right;
  }
  @media (max-width: 640px) {
    .policies thead {
      display: none;
    }
    .policies tr {
      display: grid;
      grid-template-columns: 1fr auto;
      gap: 6px 12px;
      padding: 10px 0;
      border-bottom: 1px solid var(--border);
    }
    .policies tbody tr:last-child {
      border-bottom: 0;
    }
    .policies th,
    .policies td {
      padding: 0;
      border: 0;
    }
    .policies td[data-label] {
      grid-column: 1;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 8px;
    }
    .policies td[data-label]::before {
      content: attr(data-label);
      color: var(--ink-muted);
    }
    .policies .act {
      grid-column: 2;
      grid-row: 1;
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
  pre {
    margin: 14px 0 0;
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
  a {
    color: var(--accent);
  }
</style>
