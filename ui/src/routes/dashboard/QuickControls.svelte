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
  // more quick toggles (#307): read only while one is chosen or the Customize sheet is open.
  let customize = $state(false);
  const wants = (kind: QuickId) => customize || quick.ids.includes(kind);
  const skip = (): Promise<Result<null>> => Promise.resolve({ ok: true, data: null });
  const tailscale = resource(
    () => (untrack(() => wants('tailscale')) ? backend.tailscale.status() : skip()),
    { poll: POLL, connection: null },
  );
  const upnpd = resource(() => (untrack(() => wants('upnp')) ? backend.uci.get('upnpd') : skip()), {
    poll: POLL,
    connection: null,
  });
  let wanted = { tailscale: false, upnp: false };
  $effect(() => {
    const now = { tailscale: wants('tailscale'), upnp: wants('upnp') };
    untrack(() => {
      if (now.tailscale && !wanted.tailscale) void tailscale.reload();
      if (now.upnp && !wanted.upnp) void upnpd.reload();
      wanted = now;
    });
  });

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
        if (wanted.upnp) void upnpd.reload();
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
    /** Acts at once instead of staging (#307: Tailscale): read again afterwards. */
    now?: () => Promise<unknown>;
  }

  /** Still loading: shown greyed out, without a switch to flip. */
  const waiting = (id: QuickId, title: string, icon: IconName, tone: Tile['tone']): Tile => ({
    id,
    title,
    subtitle: '…',
    icon,
    tone,
    on: false,
  });

  const guest = $derived(guestWifi(wireless.data));
  const main = $derived(mainWifi(wireless.data));
  const groups = $derived(parental.data?.groups ?? []);

  function tile(id: QuickId): Tile | null {
    const pending = id in staged && id !== 'tailscale';
    const note = (s: string) => (pending ? t('dashboard.quick.pending') : s);
    if (id === 'guest-wifi') {
      const n = clients?.filter((c) => c.online && c.network === 'guest').length ?? 0;
      if (!guest)
        return {
          id,
          title: t('dashboard.quick.guest'),
          subtitle: t('dashboard.quick.guestNone'),
          icon: 'guest',
          tone: 'warning',
          on: false,
          setup: { label: t('dashboard.quick.setup'), href: '/wifi' },
        };
      const on = staged[id] ?? guest.on;
      return {
        id,
        title: t('dashboard.quick.guest'),
        subtitle: note(
          on
            ? t(n === 1 ? 'dashboard.quick.guestOne' : 'dashboard.quick.guestOn', {
                ssid: guest.ssid ?? '',
                n,
              })
            : t('dashboard.quick.off'),
        ),
        icon: 'guest',
        tone: 'warning',
        on,
        run: (v) =>
          apply.stage(
            guest.sections.map((s) => ({
              op: 'set',
              config: 'wireless',
              section: s,
              values: { disabled: v ? '0' : '1' },
            })),
            t(v ? 'dashboard.quick.label.guestOn' : 'dashboard.quick.label.guestOff'),
          ),
      };
    }
    // more quick toggles (#307)
    if (id === 'main-wifi') {
      const title = t('dashboard.quick.main');
      if (!main) return wireless.data ? null : waiting(id, title, 'wifi', 'info');
      const on = staged[id] ?? main.on;
      return {
        id,
        title,
        subtitle: note(on ? (main.ssid ?? t('dashboard.quick.on')) : t('dashboard.quick.off')),
        icon: 'wifi',
        tone: 'info',
        on,
        run: (v) =>
          apply.stage(
            main.sections.map((s) => ({
              op: 'set',
              config: 'wireless',
              section: s,
              values: { disabled: v ? '0' : '1' },
            })),
            t(v ? 'dashboard.quick.label.mainOn' : 'dashboard.quick.label.mainOff'),
          ),
      };
    }
    if (id.startsWith('vpn-client:')) {
      const cid = id.slice('vpn-client:'.length);
      const c = vpn.data?.clients.find((x) => x.id === cid);
      if (!c)
        return vpn.data || vpn.error?.kind === 'not-found'
          ? null
          : waiting(id, t('dashboard.quick.vpnClient'), 'vpn', 'iot');
      const on = staged[id] ?? c.enabled;
      const n = c.devices.length;
      return {
        id,
        title: c.name,
        subtitle: note(
          !on
            ? t('dashboard.quick.vpnClientOff')
            : n === 0
              ? t('dashboard.quick.vpnClientNone')
              : t(n === 1 ? 'dashboard.quick.vpnClientOne' : 'dashboard.quick.vpnClientOn', { n }),
        ),
        icon: 'vpn',
        tone: 'iot',
        on,
        run: (v) => backend.vpn.updateClient({ id: cid, enabled: v }),
      };
    }
    if (id === 'tailscale') {
      const title = t('dashboard.quick.tailscale');
      const d = tailscale.data;
      if (!d) return waiting(id, title, 'mesh', 'info');
      if (!d.installed)
        return {
          id,
          title,
          subtitle: t('dashboard.quick.notInstalled'),
          icon: 'mesh',
          tone: 'info',
          on: false,
          setup: { label: t('dashboard.quick.setup'), href: '/tailscale' },
        };
      const on = staged[id] ?? d.enabled;
      return {
        id,
        title,
        subtitle: !on
          ? t('dashboard.quick.off')
          : d.state === 'running'
            ? d.tailnet
              ? t('dashboard.quick.tsOn', { tailnet: d.tailnet })
              : t('dashboard.quick.on')
            : d.state === 'needs-login'
              ? t('dashboard.quick.tsLogin')
              : t('dashboard.quick.tsStarting'),
        icon: 'mesh',
        tone: 'info',
        on,
        run: (v) => backend.tailscale.setEnabled(v),
        now: () => tailscale.reload(),
      };
    }
    if (id === 'upnp') {
      const title = t('dashboard.quick.upnp');
      const sec = Object.values(upnpd.data ?? {}).find((s) => s['.type'] === 'upnpd');
      if (upnpd.error?.kind === 'not-found' || (upnpd.data && !sec))
        return {
          id,
          title,
          subtitle: t('dashboard.quick.notInstalled'),
          icon: 'lan',
          tone: 'warning',
          on: false,
          setup: { label: t('dashboard.quick.setup'), href: '/firewall' },
        };
      if (!sec) return waiting(id, title, 'lan', 'warning');
      const on = staged[id] ?? sec.enabled === '1';
      return {
        id,
        title,
        subtitle: note(on ? t('dashboard.quick.upnpOn') : t('dashboard.quick.off')),
        icon: 'lan',
        tone: 'warning',
        on,
        run: (v) =>
          apply.stage(
            [
              {
                op: 'set',
                config: 'upnpd',
                section: sec['.name'],
                values: { enabled: v ? '1' : '0' },
              },
            ],
            t('firewall.upnp.label'),
          ),
      };
    }
    if (id.startsWith('pause:')) {
      const g = id === 'pause:*' ? groups[0] : groups.find((x) => `pause:${x.id}` === id);
      if (!g)
        return parental.data && id !== 'pause:*'
          ? null
          : {
              id,
              title: t('dashboard.quick.pauseDefault'),
              subtitle: parental.data ? t('dashboard.quick.pauseNone') : '…',
              icon: 'pause',
              tone: 'info',
              on: false,
              setup: { label: t('dashboard.quick.setup'), href: '/parental' },
            };
      const on = staged[id] ?? g.paused;
      const devices = t(g.macs.length === 1 ? 'dashboard.quick.devOne' : 'dashboard.quick.devs', {
        n: g.macs.length,
      });
      const sub = on
        ? g.pause_until
          ? t('dashboard.quick.pausedUntil', { time: clock(g.pause_until) })
          : t('dashboard.quick.paused')
        : g.state.next_pause
          ? t('dashboard.quick.nextPause', { devices, time: clock(g.state.next_pause) })
          : devices;
      return {
        id,
        title: t('dashboard.quick.pause', { name: g.name }),
        subtitle: note(sub),
        icon: 'pause',
        tone: 'info',
        on,
        run: (v) => (v ? backend.parental.pause({ group: g.id }) : backend.parental.resume({ group: g.id })),
      };
    }
    if (id === 'adblock') {
      const d = dns.data;
      const on = staged[id] ?? !!d?.filtering;
      const sub = !d
        ? '…'
        : !on
          ? t('dashboard.quick.off')
          : d.stats.blocked !== null
            ? t('dashboard.quick.blockedToday', { n: count(d.stats.blocked) })
            : t('dashboard.quick.domains', { n: count(d.domains) });
      return {
        id,
        title: t('dashboard.quick.adblock'),
        subtitle: note(sub),
        icon: 'firewall',
        tone: 'success',
        on,
        run: (v) => backend.dns.setFiltering({ enabled: v }),
      };
    }
    // vpn-server
    const v = vpn.data;
    if (vpn.error?.kind === 'not-found' || (v && !v.server))
      return {
        id,
        title: t('dashboard.quick.vpn'),
        subtitle: t('dashboard.quick.vpnNone'),
        icon: 'vpn',
        tone: 'iot',
        on: false,
        setup: { label: t('dashboard.quick.setup'), href: '/vpn' },
      };
    const on = staged[id] ?? !!v?.server?.enabled;
    const n = v?.peers.filter((p) => p.connected).length ?? 0;
    return {
      id,
      title: t('dashboard.quick.vpn'),
      subtitle: note(
        !v
          ? '…'
          : !on
            ? t('dashboard.quick.off')
            : t(n === 1 ? 'dashboard.quick.vpnOne' : 'dashboard.quick.vpnOn', { n }),
      ),
      icon: 'vpn',
      tone: 'iot',
      on,
      run: (x) => backend.vpn.setServer({ enabled: x }),
    };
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
      if (x.now) {
        await x.now();
        const { [x.id]: _, ...rest } = staged;
        staged = rest;
        return;
      }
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
