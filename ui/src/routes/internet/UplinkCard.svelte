<!--
  @component
  One uplink: state, how it connects, addresses, speed, uptime and its traffic over the last hour.
-->
<script lang="ts">
  import { backend, type PortInfo, type WanOverview, type WanStatus } from '$api';
  import { t } from '$i18n';
  import AreaChart from '$lib/components/AreaChart.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Badge from '$lib/components/Badge.svelte';
  import Button from '$lib/components/Button.svelte';
  import Card from '$lib/components/Card.svelte';
  import RoleTag from '$lib/components/RoleTag.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { portRanges, refusedKey } from '$lib/uplink/uplink';
  import { bucketMbps, duration, linkRate, protoLabel, speed, uplinkName, uplinkState } from './format';
  import { opt, type Configs, type DualSettings } from './ops';
  // public address (#426)
  import PublicAddress from './PublicAddress.svelte';
  import type { PublicAddresses } from './pubip.svelte';

  interface Props {
    uplink: WanStatus;
    overview: WanOverview;
    cfg: Configs;
    dual: DualSettings | null;
    /** The uplink carrying traffic in failover. */
    active: boolean;
    onedit: () => void;
    onremove?: () => void;
    /** `ports.list`, to say "No cable" for an unplugged wired uplink. */
    ports?: PortInfo[];
    /** public address (#426); `main`: this card has its settings. */
    addresses?: PublicAddresses;
    main?: boolean;
  }

  let { uplink, overview, cfg, dual, active, onedit, onremove, ports, addresses, main }: Props = $props();

  const id = $derived(uplink.interface);
  const name = $derived(uplinkName(id, cfg, overview));
  const state = $derived(uplinkState(uplink, overview, ports));
  const rank = $derived(dual ? dual.members.findIndex((m) => m.interface === id) + 1 : 0);
  const share = $derived.by(() => {
    if (dual?.policy !== 'balance') return 0;
    const wired = dual.members.filter((m) => m.interface !== 'wwan' || dual.members.length === 1);
    const me = wired.find((m) => m.interface === id);
    const total = wired.reduce((n, m) => n + m.weight, 0);
    return me && total ? Math.round((me.weight / total) * 100) : 0;
  });
  const primaryName = $derived(
    dual?.members[0] ? uplinkName(dual.members[0].interface, cfg, overview) : name,
  );

  const statusLine = $derived.by(() => {
    if (state.tone === 'danger') return t('internet.line.offline');
    if (state.tone === 'neutral') return t('internet.line.disabled');
    if (!dual) return t('internet.line.all');
    if (dual.policy === 'balance')
      return share ? t('internet.line.share', { n: share }) : t('internet.line.backup');
    return active ? t('internet.line.all') : t('internet.line.standby', { name: primaryName });
  });

  const meta = $derived(
    uplink.port
      ? `${t(`internet.iface.${id}`)} · ${t('ports.port', { label: uplink.port })}`
      : t(`internet.iface.${id}`),
  );

  const traffic = resource(
    () => backend.traffic.series({ scope: 'interface', id: uplink.interface, range: '1h' }),
    { poll: 60_000, connection: null },
  );
  const series = $derived.by(() => {
    const s = traffic.data;
    if (!s || traffic.status !== 'ok' || !s.down.length) return null;
    const down = s.down.map((b) => bucketMbps(b, s.step));
    const up = s.up.map((b) => bucketMbps(b, s.step));
    const fmt = (v: number) => t('unit.mbps', { n: v >= 10 ? Math.round(v) : Math.round(v * 10) / 10 });
    return [
      { name: t('internet.traffic.down'), values: down, current: fmt(down.at(-2) ?? down.at(-1) ?? 0) },
      { name: t('internet.traffic.up'), values: up, current: fmt(up.at(-2) ?? up.at(-1) ?? 0) },
    ];
  });
</script>

<Card title={name} {meta} as="article" class="uplink">
  {#snippet action()}
    <div class="actions">
      {#if onremove}
        <Button size="sm" variant="ghost" onclick={onremove} aria-label={t('internet.removeName', { name })}>
          {t('internet.remove')}
        </Button>
      {/if}
      <Button
        size="sm"
        variant="ghost"
        icon="settings"
        onclick={onedit}
        aria-label={t('internet.editName', { name })}
      >
        {t('internet.edit')}
      </Button>
    </div>
  {/snippet}
  <div class="row">
    {#if id === 'wwan'}
      <RoleTag role="wan2">{t('internet.iface.wwan')}</RoleTag>
    {:else}
      <RoleTag role={id} />
    {/if}
    <Badge tone={state.tone}>{t(state.key)}</Badge>
    <span class="muted line">{statusLine}</span>
    {#if rank && dual?.policy === 'failover'}
      <span class="muted num prio">{t('internet.priority')} <strong>{rank}</strong></span>
    {/if}
  </div>
  <!-- Orange (#425) -->
  {#if uplink.refused}
    <Banner tone="danger" flat title={t('uplink.refused.title')}>
      {t(refusedKey(uplink.refused.code))}
      {#if uplink.refused.code}{t('uplink.refused.code', { code: uplink.refused.code })}{/if}
      {t('uplink.refused.wait')}
    </Banner>
  {/if}
  <!-- Free (#425) -->
  {#if uplink.tunnel && uplink.tunnel.state !== 'up'}
    <Banner tone="warning" flat>{t(`uplink.tunnel.${uplink.tunnel.state}`)}</Banner>
  {/if}
  <dl class="kv">
    <div>
      <dt>{t('internet.kv.proto')}</dt>
      <dd>{protoLabel(uplink.provider ?? uplink.proto)}</dd>
    </div>
    <div>
      <dt>{t('internet.kv.ip')}</dt>
      <dd class="num">{uplink.ipv4 ? uplink.ipv4.address : '—'}</dd>
    </div>
    <div>
      <dt>{t('internet.kv.gateway')}</dt>
      <dd class="num">{uplink.ipv4?.gateway ?? '—'}</dd>
    </div>
    <div>
      <dt>{t('internet.kv.dns')}</dt>
      <dd class="num">{uplink.dns.length ? uplink.dns.join(', ') : '—'}</dd>
    </div>
    {#if uplink.tunnel?.ports?.length}
      <div title={t('uplink.tunnel.portsHint')}>
        <dt>{t('uplink.tunnel.ports')}</dt>
        <dd class="num">{portRanges(uplink.tunnel.ports)}</dd>
      </div>
    {/if}
    {#if uplink.tunnel?.mtu}
      <div>
        <dt>{t('uplink.tunnel.mtu')}</dt>
        <dd class="num">{t('uplink.tunnel.bytes', { n: uplink.tunnel.mtu })}</dd>
      </div>
    {/if}
    <!-- Wi-Fi uplink (#292): without a speed test, the link rate, labelled as such -->
    {#if !uplink.speed && uplink.up && linkRate(uplink.link)}
      <div title={t('internet.linkRateHint', { ssid: opt(cfg.wireless?.wwan, 'ssid') ?? name })}>
        <dt>{t('internet.kv.linkRate')}</dt>
        <dd class="num">{linkRate(uplink.link)}</dd>
      </div>
    {:else}
      <div>
        <dt>{t('internet.kv.speed')}</dt>
        <dd class="num">{uplink.speed ? speed(uplink.speed) : '—'}</dd>
      </div>
    {/if}
    <div>
      <dt>{t(state.tone === 'warning' ? 'internet.kv.ready' : 'internet.kv.uptime')}</dt>
      <dd class="num">{uplink.up && uplink.uptime !== undefined ? duration(uplink.uptime) : '—'}</dd>
    </div>
  </dl>
  {#if addresses}<PublicAddress {uplink} {name} {addresses} settings={main} />{/if}
  {#if series}
    <div class="chart">
      <span class="muted small">{t('internet.traffic.title')}</span>
      <AreaChart {series} height={44} label={t('internet.traffic.label', { name })} />
    </div>
  {/if}
</Card>

<style>
  .actions {
    display: flex;
    gap: 4px;
  }
  .row {
    display: flex;
    align-items: center;
    flex-wrap: wrap;
    gap: 8px 10px;
  }
  .muted {
    color: var(--ink-muted);
  }
  .line,
  .prio {
    font-size: 13px;
  }
  .prio {
    margin-left: auto;
  }
  .prio strong {
    color: var(--ink);
  }
  .small {
    font-size: 12px;
  }
  .num {
    font-variant-numeric: tabular-nums;
  }
  .kv {
    display: grid;
    grid-template-columns: repeat(3, minmax(0, 1fr));
    gap: 12px 16px;
    margin: 0;
    font-size: 13px;
  }
  .kv div {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  .kv dt {
    color: var(--ink-muted);
  }
  .kv dd {
    margin: 0;
    font-weight: 600;
    overflow-wrap: anywhere;
  }
  .chart {
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding: 12px;
    background: var(--surface-sunken);
    border-radius: var(--radius-md);
  }
  @media (max-width: 639px) {
    .kv {
      grid-template-columns: repeat(2, minmax(0, 1fr));
    }
  }
</style>
