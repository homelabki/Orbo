<!--
  @component
  Wi-Fi (#44): the Wi-Fi networks (Home, Guest, IoT…) with on/off, QR codes to join and Share, adding and
  editing a network, the radios (channel, width) and the channel advisor from the router's scan
  (`wifi.advise`). Every change is staged into safe apply. Fast roaming (802.11r/k/v) per network (#250);
  band steering is not part of Orbo.
-->
<script lang="ts">
  import { readConfigs } from '$lib/states/configs';
  import { untrack } from 'svelte';
  import { backend, ok, type Result } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Banner from '$lib/components/Banner.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import ErrorBanner from '$lib/states/ErrorBanner.svelte';
  import LoadingSkeleton from '$lib/states/LoadingSkeleton.svelte';
  import { resource } from '$lib/states/resource.svelte';
  import { navigate } from '$lib/router.svelte';
  import { toast } from '$lib/toast.svelte';
  import type { PageProps } from '../index';
  import { stage } from '../internet/stage';
  import AdvisorCard from './AdvisorCard.svelte';
  import { tn } from './format';
  import {
    advancedSections,
    readNets,
    readRadios,
    toggleOps,
    uciText,
    type Configs,
    type WifiNet,
  } from './model';
  import NetCard from './NetCard.svelte';
  import NetModal from './NetModal.svelte';
  import RadiosCard from './RadiosCard.svelte';
  import MeshCard from './MeshCard.svelte'; // mesh (#250)
  import QualityCard from './QualityCard.svelte'; // Wi-Fi quality per device (#355)
  import SyncCard from './SyncCard.svelte'; // wi-fi sync (#354)
  import PlanCard from './PlanCard.svelte'; // channel plan (#356)
  import GuestPassCard from './GuestPassCard.svelte'; // guest access (#359)
  import PasswordsCard from './PasswordsCard.svelte'; // wi-fi passwords (#392)
  import ScheduleCard from './ScheduleCard.svelte'; // wi-fi schedules (#360)
  import { when } from '../parental/model';
  import ShareModal from './ShareModal.svelte';

  let { query }: PageProps = $props();

  const CONFIGS = ['wireless', 'network', 'orbo']; // orbo: wi-fi schedules (#360)

  const loadConfigs = () => readConfigs<Configs>(CONFIGS, 'wireless');

  /** Associated stations per access point section and per radio. */
  async function loadStations(): Promise<
    Result<{
      ap: Record<string, number>;
      radio: Record<string, number>;
      live: Record<string, number | undefined>;
    }>
  > {
    const st = await backend.wireless.status();
    if (!st.ok) return st;
    const ap: Record<string, number> = {};
    const radio: Record<string, number> = {};
    const live: Record<string, number | undefined> = {};
    await Promise.all(
      Object.entries(st.data).map(async ([name, r]) => {
        const ch = Number(r.config.channel);
        live[name] = Number.isFinite(ch) && ch > 0 ? ch : undefined;
        radio[name] = 0;
        for (const i of r.interfaces) {
          if (i.config.mode !== 'ap' || !i.ifname) continue;
          // wi-fi passwords (#392): devices whose password leads elsewhere are on interfaces of their own.
          const all = await Promise.all(
            [i.ifname, ...(i.vlans ?? []).map((v) => v.ifname)].map((x) =>
              x ? backend.wireless.stations(x) : undefined,
            ),
          );
          const n = all.reduce((sum, s) => sum + (s?.ok ? s.data.length : 0), 0);
          ap[i.section] = n;
          radio[name] += n;
          if (!live[name]) {
            const info = await backend.wireless.info(i.ifname);
            if (info.ok) live[name] = info.data.channel;
          }
        }
      }),
    );
    return ok({ ap, radio, live });
  }

  const cfg = resource(loadConfigs);
  const stations = resource(loadStations, { poll: 30_000 });
  const advice = resource(() => backend.wifi.advise());
  // mesh (#250): what the wpad can do for fast roaming.
  const mesh = resource(() => backend.mesh.status());
  // wi-fi sync (#354): the access points that follow this router, or the router this one follows.
  const sync = resource(() => backend.wifiSync.status(), { poll: 10_000 });
  // guest access (#359): the pass; the password changes with it.
  const pass = resource(() => backend.guestPass.status(), { poll: 10_000 });
  // wi-fi passwords (#392)
  const pw = resource(() => backend.wifiPass.status());
  let hadPass = false;
  $effect(() => {
    if (!pass.data) return;
    const has = !!pass.data.pass;
    if (has !== hadPass) untrack(() => void cfg.reload());
    hadPass = has;
  });
  // Wi-Fi quality per device (#355), with the devices' names.
  const quality = resource(
    async () => {
      const [q, c] = await Promise.all([backend.wifi.quality(), backend.clients.list()]);
      return q.ok ? ok({ quality: q.data, clients: c.ok ? c.data : [] }) : q;
    },
    { poll: 60_000, connection: null },
  );
  // wi-fi schedules (#360): what the router does with them, and whether a cable reaches Orbo without Wi-Fi.
  const sched = resource(() => backend.wifiSchedule.status(), { poll: 10_000 });
  const ports = resource(() => backend.ports.list(), { poll: 60_000, connection: null });
  const cable = $derived(!!ports.data?.some((p) => p.role === 'lan' && p.carrier));
  const offNow = $derived(sched.data?.networks.map((n) => `${n.ssid}:${n.off}`).join());
  let wasOff: string | undefined;
  $effect(() => {
    const k = offNow;
    untrack(() => {
      if (wasOff !== undefined && k !== wasOff) void cfg.reload();
      wasOff = k;
    });
  });
  function offText(n: WifiNet): string | undefined {
    const s = sched.data?.networks.find((x) => x.off && n.ifaces.some((i) => x.ifaces.includes(i.section)));
    return s?.end
      ? t('wifi.schedule.offChip', { when: when(s.end, sched.data!.now, sched.data!.zonename) })
      : undefined;
  }
  let rescanning = $state(false);

  let version = $state(0);
  let seen: string | null = null;
  $effect(() => {
    const k = apply.step;
    untrack(() => {
      if (seen !== null && k !== seen) {
        void cfg.reload();
        void stations.reload();
        void mesh.reload(); // mesh (#250)
        void sync.reload(); // wi-fi sync (#354)
        void pass.reload(); // guest access (#359)
        void pw.reload(); // wi-fi passwords (#392)
        void sched.reload(); // wi-fi schedules (#360)
        version++;
      }
      seen = k;
    });
  });

  const nets = $derived(cfg.data ? readNets(cfg.data) : []);
  const radios = $derived(cfg.data ? readRadios(cfg.data) : []);
  const on = $derived(nets.filter((n) => n.enabled));
  const devicesOf = (n: WifiNet) => n.ifaces.reduce((s, i) => s + (stations.data?.ap[i.section] ?? 0), 0);
  const total = $derived(nets.reduce((s, n) => s + devicesOf(n), 0));
  const home = $derived(nets.find((n) => n.network === 'lan' && n.enabled));
  const lead = $derived(
    home && home.bands.length > 1
      ? t('wifi.leadSame', { ssid: home.ssid, count: home.bands.length })
      : t('wifi.lead'),
  );
  const localNets = $derived(
    Object.values(cfg.data?.network ?? {})
      .filter(
        (s) => s['.type'] === 'interface' && s.proto === 'static' && String(s.device ?? '').startsWith('br-'),
      )
      .map((s) => s['.name']),
  );

  type Dialog =
    { kind: 'share'; net: WifiNet } | { kind: 'edit'; net?: WifiNet } | { kind: 'off'; net: WifiNet };
  let dialog = $state<Dialog | null>(null);
  let toggling = $state<string | null>(null);

  // Links from the search: `?share=<network>` (QR code), `?edit=<network>` (name, password), `?add=1`.
  $effect(() => {
    const share = query.get('share');
    const edit = query.get('edit');
    const add = query.get('add');
    if (!share && !edit && !add) return;
    if (!cfg.data) return;
    untrack(() => {
      const pickNet = (id: string) => nets.find((x) => x.network === id) ?? nets.find((x) => x.ssid === id);
      const n = share ? pickNet(share) : edit ? pickNet(edit) : undefined;
      if (share && n) dialog = { kind: 'share', net: n };
      else if (edit && n) dialog = { kind: 'edit', net: n };
      else if (add) dialog = { kind: 'edit' };
      // eslint-disable-next-line svelte/prefer-svelte-reactivity -- a copy to build the URL
      const rest = new URLSearchParams(query);
      for (const k of ['share', 'edit', 'add']) rest.delete(k);
      const q = rest.toString();
      navigate(q ? `/wifi?${q}` : '/wifi', { replace: true });
    });
  });

  async function toggle(n: WifiNet, want: boolean) {
    if (!want && n.network === 'lan' && dialog?.kind !== 'off') {
      dialog = { kind: 'off', net: n };
      return;
    }
    dialog = null;
    if (!cfg.data) return;
    toggling = n.key;
    const failure = await stage(
      toggleOps(cfg.data, n, want),
      t(want ? 'wifi.label.on' : 'wifi.label.off', { ssid: n.ssid }),
    );
    toggling = null;
    if (failure) toast({ tone: 'danger', title: t('wifi.toggleFailed', { ssid: n.ssid }), body: failure });
  }

  async function rescan() {
    rescanning = true;
    const r = await backend.wifi.advise(undefined, { force: true });
    rescanning = false;
    if (r.ok) advice.data = r.data;
    else toast({ tone: 'danger', title: t('wifi.advice.failed'), body: t(`error.${r.error.kind}`) });
  }

  const advanced = $derived.by(() => {
    if (!cfg.data) return null;
    const a = advancedSections(cfg.data);
    return { radios: uciText(a.radios), ifaces: uciText(a.ifaces) };
  });
</script>

{#if cfg.status === 'loading' && !cfg.data}
  <LoadingSkeleton shape="grid" count={3} what={t('wifi.what')} />
{:else if !cfg.data}
  {#if cfg.error}
    <ErrorBanner
      error={cfg.error}
      what={t('wifi.what')}
      reassure
      at={cfg.failedAt}
      retrying={cfg.refreshing}
      onRetry={cfg.reload}
    />
  {/if}
{:else}
  {const c = $derived(cfg.data)}
  <div class="head">
    <div class="head-text">
      <h2 class="title">
        {tn('wifi.head', on.length)}
        {tn('wifi.headDevices', total)}
      </h2>
      <p class="lead">{lead}</p>
    </div>
    <Button variant="primary" icon="plus" onclick={() => (dialog = { kind: 'edit' })}>{t('wifi.add')}</Button>
  </div>

  <!-- wi-fi sync (#354): what is changed here is put back within a minute -->
  {#if sync.data?.link}
    <Banner tone="info">
      {t('wifi.sync.banner', { main: sync.data.link.main ?? sync.data.link.address })}
    </Banner>
  {/if}

  <div class="grid">
    {#if !nets.length}
      <p class="muted">{t('wifi.none')}</p>
    {/if}
    {#each nets as n, i (n.key)}
      <div
        class="third"
        id={nets.findIndex((x) => x.network === n.network) === i ? `wifi-net-${n.network}` : undefined}
      >
        <NetCard
          net={n}
          devices={devicesOf(n)}
          busy={toggling === n.key}
          offText={offText(n)}
          ontoggle={(want) => toggle(n, want)}
          onshare={() => (dialog = { kind: 'share', net: n })}
          onedit={() => (dialog = { kind: 'edit', net: n })}
        />
      </div>
    {/each}

    <!-- guest access (#359) -->
    {#if pass.data}
      {const p = $derived(pass.data.pass)}
      <div id="wifi-guest-pass">
        <GuestPassCard
          status={pass.data}
          net={p && nets.find((n) => n.ifaces.some((i) => i.section === p.section))}
          onchange={(s) => (pass.data = s)}
          onshare={(n) => (dialog = { kind: 'share', net: n })}
        />
      </div>
    {/if}

    <!-- wi-fi passwords (#392) -->
    {#if pw.data}
      <div id="wifi-passwords"><PasswordsCard status={pw.data} {nets} /></div>
    {/if}

    <div class="wide">
      {#key version}
        <RadiosCard
          cfg={c}
          {radios}
          advice={advice.data ?? []}
          live={stations.data?.live ?? {}}
          devices={stations.data?.radio ?? {}}
        />
      {/key}
    </div>
    <div class="narrow" id="wifi-advisor">
      <AdvisorCard
        cfg={c}
        {radios}
        advice={advice.data}
        loading={rescanning || advice.status === 'loading'}
        several={!!sync.data?.peers?.length}
        onrescan={rescan}
      />
    </div>
    <!-- channel plan (#356): with access points that follow this router -->
    {#if sync.data?.peers?.length}
      <div id="wifi-plan">
        {#key version}<PlanCard cfg={c} />{/key}
      </div>
    {/if}
    <!-- Wi-Fi quality per device (#355) -->
    {#if quality.data}
      <div class="wide" id="wifi-quality">
        <QualityCard {...quality.data} />
      </div>
    {/if}
    <!-- mesh (#250): satellites -->
    {#if mesh.data}
      <div class="wide" id="wifi-mesh">
        {#key version}<MeshCard status={mesh.data} />{/key}
      </div>
    {/if}
    <!-- wi-fi schedules (#360) -->
    {#if sched.data}
      <div class="narrow" id="wifi-schedule">
        <ScheduleCard cfg={c} {nets} status={sched.data} {cable} onchange={(s) => (sched.data = s)} />
      </div>
    {/if}
    <!-- wi-fi sync (#354) -->
    {#if sync.data}
      <div class="narrow" id="wifi-sync">
        <SyncCard status={sync.data} onchange={(s) => (sync.data = s)} />
      </div>
    {/if}
  </div>

  {#if advanced}
    <details class="advanced">
      <summary>
        <strong>{t('wifi.advanced.title')}</strong>
        <span class="muted small">{t('wifi.advanced.text')}</span>
      </summary>
      <div class="files">
        <div class="file">
          <span class="path">/etc/config/wireless · {t('wifi.advanced.radios')}</span>
          <pre>{advanced.radios}</pre>
        </div>
        <div class="file">
          <span class="path">/etc/config/wireless · {t('wifi.advanced.ifaces')}</span>
          <pre>{advanced.ifaces}</pre>
        </div>
      </div>
    </details>
  {/if}

  {#if dialog?.kind === 'share'}
    <ShareModal net={dialog.net} onclose={() => (dialog = null)} />
  {:else if dialog?.kind === 'edit'}
    <NetModal
      cfg={c}
      net={dialog.net}
      networks={localNets}
      wpad={mesh.data?.wpad}
      onclose={() => (dialog = null)}
    />
  {:else if dialog?.kind === 'off'}
    {const n = $derived(dialog.net)}
    <Modal
      open
      icon="alert"
      title={t('wifi.offConfirm.title', { ssid: n.ssid })}
      description={tn('wifi.offConfirm.body', devicesOf(n))}
      onClose={() => (dialog = null)}
    >
      {#snippet footer()}
        <Button onclick={() => (dialog = null)}>{t('wifi.offConfirm.keep')}</Button>
        <Button variant="danger" onclick={() => toggle(n, false)}>{t('wifi.offConfirm.go')}</Button>
      {/snippet}
    </Modal>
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
  @media (min-width: 900px) {
    .third {
      grid-column: span 6;
      align-self: stretch;
    }
  }
  @container page (min-width: 1000px) {
    .third {
      grid-column: span 4;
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
