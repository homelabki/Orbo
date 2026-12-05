<!--
  @component
  The dashboard's quick toggles (#36): up to four big switches chosen in Settings (or "Customize" here),
  read from the router's `orbo.main.quick` (#204).
  Every switch stages a labelled change into safe apply; until it is applied the tile keeps the new
  position and says "Not applied yet".
-->
<script lang="ts">
  import { untrack } from 'svelte';
  import { backend, type ApplyStatus, type Client, type Result } from '$api';
  import { t } from '$i18n';
  import { apply } from '$lib/apply/apply.svelte';
  import Button from '$lib/components/Button.svelte';
  import Modal from '$lib/components/Modal.svelte';
  import QuickToggle from '$lib/components/QuickToggle.svelte';
  import QuickTogglesSettings from '$lib/dashboard/QuickTogglesSettings.svelte';
  import { quick, type QuickId } from '$lib/dashboard/quick.svelte';
  import type { IconName } from '$lib/icons';
  import { href } from '$lib/router.svelte';
  import { describeError } from '$lib/states/describe';
  import { resource } from '$lib/states/resource.svelte';
  import { toast } from '$lib/toast.svelte';
  import { count, guestWifi } from './model';

  let { clients }: { clients?: Client[] } = $props();

  void quick.load();

  const POLL = 30_000;
  const wireless = resource(() => backend.uci.get('wireless'), { poll: POLL, connection: null });
  const parental = resource(() => backend.parental.status(), { poll: POLL, connection: null });
  const dns = resource(() => backend.dns.status(), { poll: POLL, connection: null });
  const vpn = resource(() => backend.vpn.status(), { poll: POLL, connection: null });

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
      }
      seen = k;
    });
  });

  let busy = $state<string | null>(null);
  let customize = $state(false);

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
    run?: (on: boolean) => Promise<Result<ApplyStatus>>;
  }

  const guest = $derived(guestWifi(wireless.data));
  const groups = $derived(parental.data?.groups ?? []);

  function tile(id: QuickId): Tile | null {
    const pending = id in staged;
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
          disabled={busy === x.id}
          onchange={(e: Event) => flip(x, (e.currentTarget as HTMLInputElement).checked)}
        />
      {/if}
    {/each}
  </div>
</section>

<Modal bind:open={customize} title={t('dashboard.quick.customizeTitle')} onClose={() => (customize = false)}>
  <QuickTogglesSettings />
  {#snippet footer()}
    <Button variant="primary" readonlyOk onclick={() => (customize = false)}>
      {t('dashboard.quick.done')}
    </Button>
  {/snippet}
</Modal>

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
