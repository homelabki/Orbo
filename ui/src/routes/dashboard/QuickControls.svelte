<!--
  @component
  The dashboard's quick toggles (#36): up to eight big switches (#307) chosen with "Customize" here (a side sheet,
  #287; the only place to choose them), read from the router's `orbo.main.quick` (#204).
  Every switch stages a labelled change into safe apply; until it is applied the tile keeps the new
  position and says "Not applied yet". Tailscale is the one switch that acts at once (no safe apply:
  it does not touch the router's network config, like the Tailscale screen's own switch).
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, type Client, type Result } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Button from '$lib/components/Button.svelte';
  import QuickToggle from '$lib/components/QuickToggle.svelte';
  import QuickTogglesSheet from '$lib/dashboard/QuickTogglesSheet.svelte';
  import { quick, type QuickId } from '$lib/dashboard/quick.svelte';
  import type { IconName } from '$lib/icons';
  import { href } from '$lib/router.svelte';
  import { describeError } from '$lib/states/describe';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import { count, guestWifi, mainWifi } from './model';

  let { clients }: { clients?: Client[] } = $props();

  void quick.load();

  const POLL = 30_000;
  const wireless = resource(() => backend.uci.get('wireless'), { poll: POLL, connection: null });
  const parental = resource(() => backend.parental.status(), { poll: POLL, connection: null });
  const dns = resource(() => backend.dns.status(), { poll: POLL, connection: null });
  const vpn = resource(() => backend.vpn.status(), { poll: POLL, connection: null });
  // more quick toggles (#307)
  const tailscale = resource(() => backend.tailscale.status(), { poll: POLL, connection: null });
  const upnpd = resource(() => backend.uci.get('upnpd'), { poll: POLL, connection: null });
  let customize = $state(false);

  /** Positions staged but not applied yet, by toggle. Cleared when the change set is applied or dropped. */
  let staged = $state<Record<string, boolean>>({});
  let seen: string | null = null;
  $effect(() => {
    const s = apply.status;
    const k = `${s?.state}:${s?.last?.outcome}@${s?.last?.at}`;
    untrack(() => {
      if (seen !== null && k !== seen) {
        if (s?.state !== 'staged') staged = {};
        void wireless.reload();
        void parental.reload();
        void dns.reload();
        void vpn.reload();
        void upnpd.reload();
      }
      seen = k;
    });
  });

  let busy = $state<string | null>(null);

  const clock = (ts: number) =>
    new Date(ts * 1000).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', hour12: false });

  interface Tile {
    id: string;
    title: string;
    subtitle: string;
    icon: IconName;
    tone: 'info' | 'success' | 'warning' | 'iot';
    on: boolean;
    /** Unavailable: a link to the screen that sets it up. */
    setup?: { label: string; href: string };
    run?: (on: boolean) => Promise<Result<unknown>>;
  }

  /**
   * A tile. Without `run` it has no switch to flip (still loading), with `href` a "Set up" link instead.
   * Staged and not applied yet: says so (Tailscale acts at once, #307).
   */
  function mk(
    id: QuickId,
    title: string,
    icon: IconName,
    tone: Tile['tone'],
    subtitle: string,
    on = false,
    run?: Tile['run'],
    href?: string,
  ): Tile {
    const x: Tile = { id, title, icon, tone, on, subtitle };
    if (run) {
      x.run = run;
      if (id in staged && id !== 'tailscale') x.subtitle = t('dashboard.quick.pending');
    }
    if (href) x.setup = { label: t('dashboard.quick.setup'), href };
    return x;
  }
  const off = () => t('dashboard.quick.off');
  /** Turns Wi-Fi interfaces on or off through safe apply. */
  const wifiRun =
    (sections: string[], label: (on: boolean) => string): Tile['run'] =>
    (v) =>
      apply.stage(
        sections.map((s) => ({
          op: 'set',
          config: 'wireless',
          section: s,
          values: { disabled: v ? '0' : '1' },
        })),
        label(v),
      );

  const guest = $derived(guestWifi(wireless.data));
  const main = $derived(mainWifi(wireless.data));
  const groups = $derived(parental.data?.groups ?? []);

  function tile(id: QuickId): Tile | null {
    if (id === 'guest-wifi') {
      const title = t('dashboard.quick.guest');
      if (!guest)
        return mk(id, title, 'guest', 'warning', t('dashboard.quick.guestNone'), false, undefined, '/wifi');
      const n = clients?.filter((c) => c.online && c.network === 'guest').length ?? 0;
      const on = staged[id] ?? guest.on;
      return mk(
        id,
        title,
        'guest',
        'warning',
        on
          ? t(n === 1 ? 'dashboard.quick.guestOne' : 'dashboard.quick.guestOn', { ssid: guest.ssid ?? '', n })
          : off(),
        on,
        wifiRun(guest.sections, (v) =>
          t(v ? 'dashboard.quick.label.guestOn' : 'dashboard.quick.label.guestOff'),
        ),
      );
    }
    // more quick toggles (#307)
    if (id === 'main-wifi') {
      const title = t('dashboard.quick.main');
      if (!main) return wireless.data ? null : mk(id, title, 'wifi', 'info', '…');
      const on = staged[id] ?? main.on;
      return mk(
        id,
        title,
        'wifi',
        'info',
        on ? (main.ssid ?? t('firewall.pf.on')) : off(),
        on,
        wifiRun(main.sections, (v) =>
          t(v ? 'dashboard.quick.label.mainOn' : 'dashboard.quick.label.mainOff'),
        ),
      );
    }
    if (id.startsWith('pause:')) {
      const g = id === 'pause:*' ? groups[0] : groups.find((x) => `pause:${x.id}` === id);
      if (!g)
        return parental.data && id !== 'pause:*'
          ? null
          : mk(
              id,
              t('dashboard.quick.pauseDefault'),
              'pause',
              'info',
              parental.data ? t('dashboard.quick.pauseNone') : '…',
              false,
              undefined,
              '/parental',
            );
      const on = staged[id] ?? g.paused;
      const devices = t(g.macs.length === 1 ? 'dashboard.quick.devOne' : 'dashboard.quick.devs', {
        n: g.macs.length,
      });
      return mk(
        id,
        t('dashboard.quick.pause', { name: g.name }),
        'pause',
        'info',
        on
          ? g.pause_until
            ? t('dashboard.quick.pausedUntil', { time: clock(g.pause_until) })
            : t('dashboard.quick.paused')
          : g.state.next_pause
            ? t('dashboard.quick.nextPause', { devices, time: clock(g.state.next_pause) })
            : devices,
        on,
        (v) => (v ? backend.parental.pause({ group: g.id }) : backend.parental.resume({ group: g.id })),
      );
    }
    if (id === 'adblock') {
      const d = dns.data;
      const on = staged[id] ?? !!d?.filtering;
      return mk(
        id,
        t('dashboard.quick.adblock'),
        'firewall',
        'success',
        !d
          ? '…'
          : !on
            ? off()
            : d.stats.blocked !== null
              ? t('dashboard.quick.blockedToday', { n: count(d.stats.blocked) })
              : t('dashboard.quick.domains', { n: count(d.domains) }),
        on,
        (v) => backend.dns.setFiltering({ enabled: v }),
      );
    }
    if (id === 'vpn-server') {
      const v = vpn.data;
      const title = t('dashboard.quick.vpn');
      if (vpn.error?.kind === 'not-found' || (v && !v.server))
        return mk(id, title, 'vpn', 'iot', t('dashboard.quick.vpnNone'), false, undefined, '/vpn');
      const on = staged[id] ?? !!v?.server?.enabled;
      const n = v?.peers.filter((p) => p.connected).length ?? 0;
      return mk(
        id,
        title,
        'vpn',
        'iot',
        !v ? '…' : !on ? off() : t(n === 1 ? 'dashboard.quick.vpnOne' : 'dashboard.quick.vpnOn', { n }),
        on,
        (x) => backend.vpn.setServer({ enabled: x }),
      );
    }
    if (id.startsWith('vpn-client:')) {
      const cid = id.slice(11);
      const c = vpn.data?.clients.find((x) => x.id === cid);
      if (!c) return vpn.data || vpn.error?.kind === 'not-found' ? null : mk(id, '…', 'vpn', 'iot', '…');
      const on = staged[id] ?? c.enabled;
      const n = c.devices.length;
      return mk(
        id,
        c.name,
        'vpn',
        'iot',
        on ? t(n === 1 ? 'dashboard.quick.devOne' : 'dashboard.quick.devs', { n }) : off(),
        on,
        (v) => backend.vpn.updateClient({ id: cid, enabled: v }),
      );
    }
    if (id === 'tailscale') {
      const d = tailscale.data;
      const title = t('feature.tailscale.name');
      if (!d?.installed)
        return mk(
          id,
          title,
          'mesh',
          'info',
          d ? t('dashboard.quick.vpnNone') : '…',
          false,
          undefined,
          d ? '/tailscale' : undefined,
        );
      const on = d.enabled; // acts at once, nothing staged
      return mk(id, title, 'mesh', 'info', on ? (d.tailnet ?? t('firewall.pf.on')) : off(), on, (v) =>
        backend.tailscale.setEnabled(v).then((r) => {
          if (r.ok) tailscale.data = r.data;
          return r;
        }),
      );
    }
    // upnp
    const title = t('firewall.upnp.title');
    const sec = Object.values(upnpd.data ?? {}).find((x) => x['.type'] === 'upnpd');
    if (!sec) {
      const none = !!upnpd.data || upnpd.error?.kind === 'not-found';
      return mk(
        id,
        title,
        'lan',
        'warning',
        none ? t('dashboard.quick.vpnNone') : '…',
        false,
        undefined,
        none ? '/firewall' : undefined,
      );
    }
    const on = staged[id] ?? sec.enabled === '1';
    return mk(id, title, 'lan', 'warning', on ? t('firewall.pf.on') : off(), on, (v) =>
      apply.stage(
        [{ op: 'set', config: 'upnpd', section: sec['.name'], values: { enabled: v ? '1' : '0' } }],
        t('firewall.upnp.label'),
      ),
    );
  }

  const tiles = $derived(quick.loaded ? quick.ids.map(tile).filter((x): x is Tile => !!x) : []);
  /** Every toggle the Customize sheet offers, in its order. */
  const options = $derived<QuickId[]>([
    'guest-wifi',
    'main-wifi',
    ...groups.map((g): QuickId => `pause:${g.id}`),
    'adblock',
    'vpn-server',
    ...(vpn.data?.clients ?? []).map((c): QuickId => `vpn-client:${c.id}`),
    'tailscale',
    'upnp',
  ]);

  async function flip(x: Tile, on: boolean) {
    if (!x.run) return;
    busy = x.id;
    staged = { ...staged, [x.id]: on };
    const r = await x.run(on);
    busy = null;
    if (r.ok) {
      await apply.refresh();
      return;
    }
    const { [x.id]: _, ...rest } = staged;
    staged = rest;
    const d = describeError(r.error);
    toast({
      title: t('dashboard.quick.failed', { name: x.title }),
      body: r.error.kind === 'conflict' ? t('apply.conflict.stage') : `${d.reason} ${d.fix}`,
      tone: 'danger',
    });
  }
</script>

<section class="quick" aria-labelledby="quick-title">
  <div class="head">
    <h2 id="quick-title" class="sr-only">{t('dashboard.quick.title')}</h2>
    <Button size="sm" variant="ghost" onclick={() => (customize = true)}>
      {t('dashboard.quick.customize')}
    </Button>
  </div>
  <div class="tiles">
    {#each tiles as x (x.id)}
      {#if x.setup}
        <QuickToggle title={x.title} subtitle={x.subtitle} icon={x.icon} tone={x.tone}>
          {#snippet action()}
            <Button size="sm" href={href(x.setup!.href)}>{x.setup!.label}</Button>
          {/snippet}
        </QuickToggle>
      {:else}
        <QuickToggle
          title={x.title}
          subtitle={x.subtitle}
          icon={x.icon}
          tone={x.tone}
          checked={x.on}
          disabled={busy === x.id || !x.run}
          onchange={(e: Event) => flip(x, (e.currentTarget as HTMLInputElement).checked)}
        />
      {/if}
    {/each}
  </div>
</section>

<QuickTogglesSheet bind:open={customize} {groups} {options} look={tile} />

<style>
  .quick {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .head {
    display: flex;
    justify-content: flex-end;
    margin: -8px 0 -2px;
  }
  .tiles {
    display: grid;
    grid-template-columns: repeat(4, minmax(0, 1fr));
    gap: 16px;
  }
  /* Four across only when each tile gets ~240 px (the content area, so the sidebar counts). */
  @container page (max-width: 1019.98px) {
    .tiles {
      grid-template-columns: repeat(2, minmax(0, 1fr));
    }
  }
  @media (max-width: 639.98px) {
    .tiles {
      grid-template-columns: 1fr;
      gap: 8px;
    }
  }
</style>
