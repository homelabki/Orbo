<!--
  @component
  Internet / WAN (#42): the uplinks, dual-WAN policy with health checks and failover history, adding an
  uplink (Wi-Fi, 4G, PPPoE), Dynamic DNS and IPv6. Every edit is staged into safe apply (pending banner,
  apply with rollback, Keep / Revert); the shell does the rest.
-->
<script lang="ts">
  import { readConfigs } from '$lib/states/configs';
  import { untrack } from 'svelte';
  import { backend, type UplinkId } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Button from '$lib/components/Button.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import FeatureGate from '$lib/states/FeatureGate.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import { shownUplinks } from '$lib/uplinks';
  import AddUplinkCard from './AddUplinkCard.svelte';
  import DdnsCard from './DdnsCard.svelte';
  import { activeUplink, headline, ordered, uplinkName } from './format';
  import Ipv6Card from './Ipv6Card.svelte';
  import { href } from '$lib/router.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import PortalCard from './PortalCard.svelte';
  import {
    build,
    isBridge,
    isRepeater,
    opt,
    readDual,
    removeWwanOps,
    uciText,
    WIRED,
    type Configs,
  } from './ops';
  import BridgeModal from './BridgeModal.svelte'; // bridge mode (#232)
  import PolicyCard from './PolicyCard.svelte';
  import { stage } from './stage';
  import UplinkCard from './UplinkCard.svelte';
  import UplinkModal from './UplinkModal.svelte';
  import QualityCard from './QualityCard.svelte'; // connection quality (#254)
  import CheckCard from './CheckCard.svelte'; // guided connection check (#357)
  // data allowance (#363)
  import AllowanceCard from './AllowanceCard.svelte';
  import { cutUplinks, resetDate } from './allowance';
  import { describeError } from '$lib/states/describe';
  import type { PageProps } from '../index';
  import { publicAddresses } from './pubip.svelte'; // public address (#426)
  import SpeedtestCard from './SpeedtestCard.svelte'; // speed test (#309)
  import WwanModal from './WwanModal.svelte';
  import WwanEdit from './WwanEdit.svelte'; // wwan band (#286)
  import { setupSatellite } from '../setup/status'; // mesh (#250)
  import { mainOfCode } from '$lib/mesh/mesh'; // mesh (#250)
  // router mode (#290)
  import ModeCard from './ModeCard.svelte';
  import { modeOf, upstreamOf, type ModeStep } from './mode';
  import { navigate } from '$lib/router.svelte';
  import { settingPath } from '$lib/search/focus';

  let { query }: Partial<PageProps> = $props();
  // guided connection check (#357): `?check=1` is its button pressed elsewhere; a reload does not press it again.
  const autoCheck = $derived(query?.get('check') === '1');

  /** Configs this screen reads; a missing optional one (mwan3 removed by hand) is left out. */
  const CONFIGS = ['network', 'mwan3', 'orbo', 'dhcp', 'firewall', 'wireless', /* bridge (#232) */ 'system'];

  const loadConfigs = () => readConfigs<Configs>(CONFIGS, 'network', ['not-found', 'permission-denied']);

  const wan = resource(() => backend.wan.status(), { poll: 10_000 });
  const cfg = resource(loadConfigs);
  const ports = resource(() => backend.ports.list(), { poll: 30_000, connection: null });
  const events = resource(() => backend.events.list({ type: 'wan-failover', limit: 20 }), { poll: 60_000 });
  // connection quality (#254): one sample a minute on the router.
  const quality = resource(() => backend.wan.quality(), { poll: 60_000, connection: null });
  // data allowance (#363): counted once a minute on the router.
  const allowance = resource(() => backend.allowance.status(), { poll: 60_000, connection: null });
  let lifting = $state(false);
  async function lift(id: UplinkId, lifted: boolean) {
    lifting = true;
    const r = await backend.allowance.lift(id, lifted);
    lifting = false;
    if (r.ok) allowance.data = r.data;
    else
      toast({
        tone: 'danger',
        title: t('internet.allowance.liftFailed'),
        body: describeError(r.error).reason,
      });
  }
  // sign-in check (#291): the router's watch of the Wi-Fi uplink, refreshed with its once-a-minute sampler.
  const portalWatch = resource(() => backend.wan.portalWatch(), { poll: 60_000, connection: null });
  // access point mode (#345): the upstream router's address, from the LAN bridge's DHCP lease.
  const ifaces = resource(() => backend.network.interfaces(), { poll: 60_000, connection: null });
  const PORTAL_URL = 'http://cp.cloudflare.com/generate_204';
  const portalUrl = (c: Configs) => {
    const u = opt(c.orbo?.portal, 'url');
    return u && /^http:\/\/[A-Za-z0-9.-]+(:\d+)?(\/\S*)?$/.test(u) ? u : PORTAL_URL;
  };

  // Read everything again after each safe-apply step (staged, applied, kept, reverted, rolled back).
  let version = $state(0);
  let seen: string | null = null;
  $effect(() => {
    const k = apply.step;
    untrack(() => {
      if (seen !== null && k !== seen) {
        void cfg.reload();
        void wan.reload();
        void events.reload();
        version++;
      }
      seen = k;
    });
  });

  const dual = $derived(cfg.data ? readDual(cfg.data) : null);
  const head = $derived(wan.data && cfg.data ? headline(wan.data, dual, cfg.data) : null);
  const uplinks = $derived(wan.data ? ordered(wan.data, dual) : []);
  const active = $derived(wan.data ? activeUplink(wan.data, dual) : undefined);
  // The uplink the search's "Internet connection" opens: the one in use, wired or Wi-Fi (#217).
  const main = $derived((active ?? (wan.data && shownUplinks(wan.data)[0]) ?? uplinks[0])?.interface);

  // public address (#426): read again when a line comes up, goes down or gets another address.
  const addresses = publicAddresses(() =>
    (wan.data?.uplinks ?? [])
      .map((u) => [u.interface, u.up, u.ipv4?.address, u.ipv6_prefix?.address].join())
      .join(' '),
  );

  type Dialog =
    | { kind: 'edit'; id: UplinkId }
    | { kind: 'pppoe' }
    | { kind: 'modem' }
    | { kind: 'wwan' }
    | { kind: 'wwanEdit' } // wwan band (#286)
    | { kind: 'bridge'; on: boolean } // bridge mode (#232)
    | { kind: 'wwanMode'; use: 'repeater' | 'bridge' }; // router mode (#290)
  let dialog = $state<Dialog | null>(null);

  /** router mode (#290): start the flow that switches to the mode picked. */
  function pickMode(step: ModeStep) {
    if (step.kind === 'wwan') dialog = { kind: 'wwanMode', use: step.use };
    else if (step.kind === 'bridgeOn' || step.kind === 'bridgeOff')
      dialog = { kind: 'bridge', on: step.kind === 'bridgeOn' };
    else if (step.kind === 'ports') navigate(settingPath('/lan', 'ports'));
    else if (step.kind === 'wizard') setupSatellite(step.satellite);
  }

  async function removeWwan() {
    if (!cfg.data) return;
    const name = uplinkName('wwan', cfg.data, wan.data);
    const failure = await stage(
      build(cfg.data, (o) => removeWwanOps(o, dual)),
      t('internet.label.removeWwan', { name }),
    );
    if (failure) toast({ tone: 'danger', title: t('internet.removeFailed', { name }), body: failure });
  }

  function toAdd() {
    const el = document.getElementById('add-uplink');
    el?.scrollIntoView({ block: 'center' });
    el?.querySelector<HTMLButtonElement>('button')?.focus({ preventScroll: true });
  }

  /** mesh (#250): the main router's name, from the pairing code this satellite keeps. */
  const satelliteMain = (c: Configs) => mainOfCode(opt(c.orbo?.mesh, 'code') ?? '');

  const advanced = $derived.by(() => {
    const c = cfg.data;
    if (!c) return null;
    const net = (['wan', 'wan2', 'wwan', 'wan6'] as const).map((id) => c.network?.[id]);
    const mwan3 = Object.values(c.mwan3 ?? {})
      .filter((s) => ['interface', 'member', 'policy', 'rule'].includes(s['.type']))
      .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));
    return { network: uciText(net), mwan3: uciText(mwan3) };
  });
</script>

{#if (wan.status === 'loading' || cfg.status === 'loading') && !(wan.data && cfg.data)}
  <LoadingSkeleton shape="grid" count={2} what={t('internet.what')} />
{:else if !wan.data || !cfg.data}
  {const error = $derived(wan.error ?? cfg.error)}
  {#if error}
    <ErrorBanner
      {error}
      what={t('internet.what')}
      reassure
      at={wan.failedAt ?? cfg.failedAt}
      retrying={wan.refreshing || cfg.refreshing}
      onRetry={() => Promise.all([wan.reload(), cfg.reload()])}
    />
  {/if}
{:else if modeOf(cfg.data) === 'switch'}
  {const up = $derived(upstreamOf(ifaces.data))}
  <!-- switch mode (#401): no internet of its own, only the way out of the mode -->
  <Banner
    tone="info"
    icon="topology"
    title={t('switch.title', { gateway: up.gateway ?? t('ap.yourRouter') })}
  >
    {t('internet.ap.body', {
      address: up.address ?? '…',
      fallback: (opt(cfg.data.network?.lan, 'ipaddr') ?? '').split('/')[0] ?? '',
    })}
  </Banner>
  <div id="mode"><ModeCard cfg={cfg.data} onpick={pickMode} /></div>
{:else}
  {const c = $derived(cfg.data)}
  {const ov = $derived(wan.data)}
  <div class="head">
    <div class="head-text">
      <h2 class="title">{head?.title}</h2>
      <p class="lead">{head?.body}</p>
    </div>
    <Button variant="primary" icon="plus" onclick={toAdd}>{t('internet.add.title')}</Button>
  </div>

  {#if opt(c.orbo?.mesh, 'role') === 'ap'}
    {const up = $derived(upstreamOf(ifaces.data))}
    <!-- access point mode (#345) -->
    <Banner
      tone="info"
      icon="lan"
      title={t('internet.ap.title', { gateway: up.gateway ?? t('ap.yourRouter') })}
    >
      {t('internet.ap.body', {
        address: up.address ?? '…',
        fallback: (opt(c.network?.lan, 'ipaddr') ?? '').split('/')[0] ?? '',
      })}
    </Banner>
  {:else if opt(c.orbo?.mesh, 'role') === 'satellite'}
    <!-- mesh (#250) -->
    <Banner
      tone="info"
      icon="mesh"
      title={t('internet.satellite.title', { main: satelliteMain(c) ?? t('mesh.theMain') })}
    >
      {t('internet.satellite.body', {
        address: (opt(c.network?.lan, 'ipaddr') ?? '').split('/')[0] ?? '',
      })}
    </Banner>
  {:else if isBridge(c)}
    <!-- bridge mode (#232) -->
    <Banner
      tone="info"
      icon="wifi"
      title={t('internet.bridge.title', {
        ssid: opt(c.wireless?.wwan, 'ssid') ?? opt(c.wireless?.wwan, 'bssid') ?? '',
      })}
    >
      {t('internet.bridge.body', { address: (opt(c.network?.lan, 'ipaddr') ?? '').split('/')[0] ?? '' })}
    </Banner>
  {:else if isRepeater(c)}
    <Banner
      tone="info"
      icon="wifi"
      title={t('internet.repeater.title', {
        ssid: opt(c.wireless?.wwan, 'ssid') ?? opt(c.wireless?.wwan, 'bssid') ?? '',
      })}
    >
      {t('internet.repeater.body')}
      {#snippet actions()}
        <a class="link" href={href('/lan')}>{t('internet.repeater.ports')}</a>
      {/snippet}
    </Banner>
  {/if}

  <!-- data allowance (#363) -->
  {#each cutUplinks(allowance.data) as a (a.interface)}
    <Banner tone="warning" title={t('internet.allowance.cutTitle', { name: uplinkName(a.interface, c, ov) })}>
      {t('internet.allowance.cutBody', { date: resetDate(a.end ?? 0) })}
      {#snippet actions()}
        <Button size="sm" variant="primary" disabled={lifting} onclick={() => lift(a.interface, true)}>
          {t('internet.allowance.lift')}
        </Button>
      {/snippet}
    </Banner>
  {/each}

  {#if c.network?.wwan && c.wireless?.wwan}
    {const wwan = $derived(ov.uplinks.find((u) => u.interface === 'wwan'))}
    {const ssid = $derived(opt(c.wireless.wwan, 'ssid') ?? opt(c.wireless.wwan, 'bssid') ?? '')}
    {#if wwan?.up}
      {#key ssid}<PortalCard {ssid} settled={apply.state === 'idle'} watch={portalWatch.data} />{/key}
    {/if}
  {/if}

  {#if wan.error}
    <ErrorBanner error={wan.error} what={t('internet.what')} onRetry={wan.reload} retrying={wan.refreshing} />
  {/if}

  <div class="grid">
    {#if !uplinks.length}
      <p class="muted">{t('internet.none')}</p>
    {/if}
    {#each uplinks as u (u.interface)}
      <div class="half" id={u.interface === main ? 'uplink' : `uplink-${u.interface}`}>
        <UplinkCard
          uplink={u}
          overview={ov}
          cfg={c}
          {dual}
          active={active?.interface === u.interface}
          ports={ports.data}
          {addresses}
          main={u.interface === main}
          onedit={() =>
            (dialog =
              u.interface === 'wwan'
                ? c.wireless?.wwan
                  ? { kind: 'wwanEdit' }
                  : { kind: 'wwan' }
                : { kind: 'edit', id: u.interface })}
          onremove={u.interface === 'wwan' ? removeWwan : undefined}
        />
      </div>
    {/each}

    <!-- guided connection check (#357) -->
    <div id="check">
      <CheckCard auto={autoCheck} onauto={() => navigate('/internet', { replace: true })} />
    </div>

    <!-- speed test (#309): per line, next to the uplinks -->
    <div id="speedtest">
      <SpeedtestCard cfg={c} overview={ov} order={uplinks.map((u) => u.interface)} />
    </div>

    <!-- data allowance (#363) -->
    {#if allowance.data?.uplinks.length}
      <div id="allowance">
        <AllowanceCard
          status={allowance.data}
          cfg={c}
          overview={ov}
          order={uplinks.map((u) => u.interface)}
          onlift={lift}
          onsaved={(s) => (allowance.data = s)}
          busy={lifting}
        />
      </div>
    {/if}

    {#if quality.data}
      <div id="quality">
        <QualityCard quality={quality.data} overview={ov} />
      </div>
    {/if}

    <div class="wide">
      <FeatureGate feature="mwan3">
        <PolicyCard cfg={c} overview={ov} {dual} events={events.data} />
      </FeatureGate>
    </div>
    <div class="narrow">
      <AddUplinkCard
        overview={ov}
        hasWwan={!!c.network?.wwan}
        hasWired={WIRED.some((id) => !!c.network?.[id])}
        onpick={(kind) => (dialog = { kind })}
      />
    </div>

    <div class="half" id="ddns">
      <FeatureGate feature="ddns" learnMore="https://openwrt.org/docs/guide-user/services/ddns/client">
        <DdnsCard cfg={c} overview={ov} {version} />
      </FeatureGate>
    </div>
    <div class="half" id="ipv6">
      <Ipv6Card cfg={c} overview={ov} />
    </div>
    <!-- router mode (#290): router, repeater, bridge, satellite (#250) -->
    <div class="wide" id="mode">
      <ModeCard cfg={c} onpick={pickMode} />
    </div>
  </div>

  {#if advanced}
    <details class="advanced">
      <summary>
        <strong>{t('internet.advanced.title')}</strong>
        <span class="muted small">{t('internet.advanced.text')}</span>
      </summary>
      <div class="files">
        <div class="file">
          <span class="path">/etc/config/network</span>
          <pre>{advanced.network}</pre>
        </div>
        {#if advanced.mwan3}
          <div class="file">
            <span class="path">/etc/config/mwan3</span>
            <pre>{advanced.mwan3}</pre>
          </div>
        {/if}
      </div>
      {#if c.wireless?.wwan}
        <!-- sign-in check (#291): what the automatic check sends -->
        <div class="portal-note">
          <strong>{t('internet.portal.advanced.title')}</strong>
          <p class="muted small">
            {t('internet.portal.advanced.text', {
              url: portalUrl(c),
              host: new URL(portalUrl(c)).hostname,
            })}
          </p>
        </div>
      {/if}
    </details>
  {/if}

  {#if dialog?.kind === 'wwanEdit'}
    <WwanEdit cfg={c} {dual} onclose={() => (dialog = null)} onscan={() => (dialog = { kind: 'wwan' })} />
  {:else if dialog?.kind === 'wwan'}
    <WwanModal
      cfg={c}
      {dual}
      onclose={() => (dialog = null)}
      onbridge={() => (dialog = { kind: 'bridge', on: true })}
    />
  {:else if dialog?.kind === 'wwanMode'}
    <WwanModal
      cfg={c}
      {dual}
      initialUse={dialog.use}
      onclose={() => (dialog = null)}
      onbridge={() => (dialog = { kind: 'bridge', on: true })}
    />
  {:else if dialog?.kind === 'bridge'}
    <BridgeModal on={dialog.on} cfg={c} overview={ov} onclose={() => (dialog = null)} />
  {:else if dialog}
    <UplinkModal
      reload={cfg.reload}
      mode={dialog.kind}
      target={dialog.kind === 'edit' ? dialog.id : undefined}
      cfg={c}
      overview={ov}
      {dual}
      onclose={() => (dialog = null)}
    />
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
  .link {
    color: var(--accent);
    font-size: 13px;
    font-weight: 600;
    min-height: 24px;
    display: inline-flex;
    align-items: center;
  }
  .link:hover {
    color: var(--accent-hover);
  }
  .small {
    font-size: 13px;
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
  /* speed test (#309): no gap while its card is not shown */
  .grid > :empty {
    display: none;
  }
  @container page (min-width: 1000px) {
    .grid {
      align-items: stretch;
    }
    .half {
      grid-column: span 6;
    }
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
  .portal-note {
    margin-top: 14px;
    overflow-wrap: anywhere;
  }
  .portal-note p {
    margin: 4px 0 0;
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
  }
  @media (pointer: coarse) {
    summary {
      min-height: var(--touch-target);
    }
  }
</style>
