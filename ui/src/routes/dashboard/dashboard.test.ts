import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import {
  ok,
  unwrap,
  type Client,
  type PortInfo,
  type DeviceStatus,
  type SystemInfo,
  type TemperatureSensor,
  type WanOverview,
  type WanStatus,
} from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { normalize, quick, quickOf } from '$lib/dashboard/quick.svelte';
import { backend, resetDemo } from '../../mock/backend';
import {
  LIVE_GAP,
  LiveWindow,
  RateMeter,
  bits,
  guestWifi,
  health,
  hottest,
  linkLine,
  mbpsPair,
  seriesMbps,
  shownUplinks,
  summary,
  uplinkState,
} from './model';
import Page from './Page.svelte';

beforeEach(async () => {
  resetDemo();
  localStorage.clear();
  quick.forget();
  await backend.session.login('root', 'demo');
  await apply.refresh();
});

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

const up = (i: WanStatus['interface'], name: string, mwan3: WanStatus['mwan3'], isUp = true): WanStatus => ({
  interface: i,
  name,
  proto: 'dhcp',
  up: isUp,
  dns: [],
  mwan3,
});
const ov = (...u: WanStatus[]): WanOverview => ({ uplinks: u, modems: [] });
const dual = (...u: WanStatus[]): WanOverview => ({ uplinks: u, modems: [], policy: 'failover' });
const devs = (n: number) => Array.from({ length: n }, () => ({ online: true }) as Client);

describe('status sentence', () => {
  it('says all is well with the backup ready', () => {
    const s = summary(dual(up('wan', 'Fiber', 'online'), up('wan2', 'Cable', 'standby')), devs(24));
    expect(s).toEqual({
      tone: 'success',
      badge: 'All systems normal',
      title: 'Everything is running smoothly',
      text: 'Internet is up on Fiber, and Cable is ready as a backup. 24 devices are online.',
    });
  });
  it('warns when running on the backup, and says when the internet is down', () => {
    const s = summary(dual(up('wan', 'Fiber', 'offline', false), up('wan2', 'Cable', 'online')), devs(1));
    expect(s.tone).toBe('warning');
    expect(s.text).toBe('Fiber is down, so traffic goes through Cable. 1 device is online.');
    expect(summary(ov(up('wan', 'Fiber', 'offline', false)), []).tone).toBe('danger');
    // access point mode (#345): no uplink of its own, the upstream router's address
    const ap = summary(ov(), devs(1), [], { gateway: '192.168.1.1' });
    expect([ap.tone, ap.badge, ap.title]).toEqual([
      'success',
      'Access point',
      'Access point behind 192.168.1.1',
    ]);
    expect(summary(ov(), [], [], {}).tone).toBe('warning');
  });
});

// #199: Internet from the Wi-Fi uplink, the wired uplink unplugged and left out of mwan3.
const wired = (mwan3: WanStatus['mwan3']): WanStatus => ({
  interface: 'wan',
  device: 'wan',
  port: 'WAN',
  proto: 'dhcp',
  up: false,
  dns: [],
  mwan3,
});
const wwan: WanStatus = {
  interface: 'wwan',
  device: 'phy0-sta0',
  proto: 'dhcp',
  up: true,
  dns: [],
  mwan3: 'online',
};
const port = (carrier: boolean) => ({ device: 'wan', label: 'WAN', carrier }) as PortInfo;

describe('an uplink not in use (#199)', () => {
  it('is neutral, never red, and says when its cable is unplugged', () => {
    expect(uplinkState(wired('disabled'))).toEqual({ tone: 'neutral', key: 'internet.state.disabled' });
    expect(uplinkState(wired('disabled'), [port(false)])).toEqual({
      tone: 'neutral',
      key: 'internet.state.unplugged',
    });
    expect(uplinkState(wired('disabled'), [port(true)]).key).toBe('internet.state.disabled');
    // An uplink in use that lost its cable is still a problem.
    expect(uplinkState(wired('offline'), [port(false)])).toEqual({
      tone: 'danger',
      key: 'internet.state.unplugged',
    });
    expect(uplinkState({ ...wwan, up: false, mwan3: 'offline' }, [port(false)]).key).toBe(
      'internet.state.offline',
    );
  });
  it('one internet item outside dual WAN: the active uplink, wired or Wi-Fi (#217)', () => {
    const names = (o: WanOverview) => shownUplinks(o).map((u) => u.interface);
    expect(names(ov(wired('disabled'), wwan))).toEqual(['wwan']);
    expect(names(ov({ ...wired('disabled'), up: true }, wwan))).toEqual(['wwan']);
    expect(names(ov(wired('offline'), wwan))).toEqual(['wwan']);
    expect(names(ov(wired('disabled')))).toEqual(['wan']);
    // Nothing online: the one mwan3 uses, not the one left out.
    expect(names(ov(wired('disabled'), { ...wwan, up: false, mwan3: 'offline' }))).toEqual(['wwan']);
    // Dual WAN: every member, a dead one included.
    expect(names(dual(wired('offline'), wwan))).toEqual(['wan', 'wwan']);
  });
  it('does not make the status sentence say the internet is down', () => {
    const s = summary(ov(wired('disabled'), wwan), devs(3));
    expect(s.tone).toBe('success');
    expect(s.text).toBe('Internet is up on Wi-Fi uplink. 3 devices are online.');
  });
});

describe('live values', () => {
  it('report no rate for devices without counters, not 0 bit/s (#199)', () => {
    const m = new RateMeter();
    expect(m.update({}, ['phy0-sta0'], 1000)).toBeNull();
    expect(m.update({}, ['phy0-sta0'], 3000)).toBeNull();
    expect(mbpsPair({ down: 54e6, up: 3.4e6 })).toBe('54 / 3.4');
    // Wi-Fi uplink (#292): the link rate under the facts, unless a speed test measured it.
    const w = {
      interface: 'wwan' as const,
      proto: 'dhcp' as const,
      up: true,
      dns: [],
      link: { down: 866_700_000, up: 780_000_000, signal: -58 },
    };
    expect(linkLine(w)).toBe('Wi-Fi link 867 / 780 Mbps · -58 dBm');
    expect(linkLine({ ...w, link: { up: 72_200_000 } })).toBe('Wi-Fi link 72 Mbps');
    expect(linkLine({ ...w, speed: { down: 1, up: 1 } })).toBe('');
    expect(linkLine({ ...w, up: false })).toBe('');
  });
  it('stay sane through restarts, device changes, re-polls and glitches (#214)', () => {
    const st = (rx: number, tx: number, speed?: string) =>
      ({ statistics: { rx_bytes: rx, tx_bytes: tx }, ...(speed ? { speed } : {}) }) as DeviceStatus;
    const m = new RateMeter();
    const a = { wan: st(1e9, 1e8), 'phy0-sta0': st(0, 0) };
    expect(m.update(a, ['wan', 'phy0-sta0'], 0)).toBeNull();
    // The same poll again a second later (another resource refreshed): skipped, base kept.
    expect(m.update(a, ['wan', 'phy0-sta0'], 1900)).toBeNull();
    // wan restarted (counters back near 0) while the Wi-Fi uplink moved 2.5 MB in 2 s: only that counts.
    const b = { wan: st(10, 10), 'phy0-sta0': st(2_500_000, 500_000) };
    expect(m.update(b, ['wan', 'phy0-sta0'], 2000)).toEqual({ down: 10_000_000, up: 2_000_000 });
    // Too soon after: skipped.
    expect(m.update({ ...b }, ['wan', 'phy0-sta0'], 2300)).toBeNull();
    // A device that just appeared (wan↔wwan switch) has no base: left out.
    const c = { 'phy0-sta0': st(5_000_000, 1_000_000), wwan2: st(9e12, 9e12) };
    expect(m.update(c, ['phy0-sta0', 'wwan2'], 4000)).toEqual({ down: 10_000_000, up: 2_000_000 });
    // 13 Gbit/s on Wi-Fi: over MAX_RATE, a glitch → no rate rather than a spike.
    expect(
      m.update({ 'phy0-sta0': st(5_000_000 + 3_250_000_000, 1_000_000) }, ['phy0-sta0'], 6000),
    ).toBeNull();
    // Over the link speed (100 Mbit/s): dropped too.
    const w = new RateMeter();
    expect(w.update({ wan: st(0, 0, '100F') }, ['wan'], 0)).toBeNull();
    expect(w.update({ wan: st(100_000_000, 0, '100F') }, ['wan'], 2000)).toBeNull();
    expect(w.update({ wan: st(100_000_000 + 25_000_000, 0, '100F') }, ['wan'], 4000)).toEqual({
      down: 100_000_000,
      up: 0,
    });
  });
  it('turn WAN byte counters into bit/s and start over on a reset', () => {
    const m = new RateMeter();
    const d = (rx: number, tx: number) =>
      ({ wan: { statistics: { rx_bytes: rx, tx_bytes: tx } } }) as unknown as Record<string, DeviceStatus>;
    expect(m.update(d(0, 0), ['wan'], 1000)).toBeNull();
    expect(m.update(d(78_000_000, 12_000_000), ['wan'], 3000)).toEqual({ down: 312_000_000, up: 48_000_000 });
    expect(m.update(d(5, 5), ['wan'], 5000)).toBeNull();
    expect(bits(312_000_000)).toBe('312 Mbps');
    expect(bits(4_200_000)).toBe('4.2 Mbps');
  });

  it('scale the running minute of the hour chart', () => {
    const s = {
      scope: 'total' as const,
      range: '1h' as const,
      step: 60 as const,
      start: 0,
      down: [7.5e6, 3.75e6],
      up: [0, 0],
    };
    expect(seriesMbps(s, 90).down).toEqual([1, 1]);
    // 2 s into the minute: a quarter of the step at least, not a 30× spike (#214).
    expect(seriesMbps({ ...s, down: [7.5e6, 1.875e6] }, 62).down).toEqual([1, 1]);
  });

  it('read router health', () => {
    const h = health({
      localtime: 2_000_000,
      uptime: 1_000_000,
      load: [11796, 0, 0],
      memory: { total: 512 * 1048576, free: 0, shared: 0, buffered: 0, available: 302 * 1048576 },
      root: { total: 100, free: 31, used: 69, avail: 31 },
    } as SystemInfo);
    expect(h.load).toBeCloseTo(0.18, 2);
    expect(h.loadKey).toBe('relaxed');
    expect(h.memPct).toBe(41);
    expect(h.storagePct).toBe(69);
  });

  it('read memory and storage like LuCI from a real procd reply', () => {
    // `ubus call system info` on a 25.12 SNAPSHOT router: memory and swap in bytes, root/tmp in KiB.
    const h = health({
      localtime: 1_764_700_000,
      uptime: 3600,
      load: [8192, 4096, 2048],
      memory: {
        total: 503_000_000,
        free: 350_000_000,
        shared: 1_000_000,
        buffered: 4_000_000,
        available: 380_000_000,
        cached: 40_000_000,
      },
      root: { total: 81_920, free: 61_440, used: 20_480, avail: 57_344 },
      tmp: { total: 245_760, free: 243_712, used: 2_048, avail: 243_712 },
      swap: { total: 0, free: 0 },
    });
    expect(h.memory).toEqual({
      total: 503_000_000,
      available: 380_000_000,
      used: 123_000_000,
      buffered: 4_000_000,
      cached: 40_000_000,
    });
    expect(h.disks.map((d) => [d.key, d.pct, d.used, d.free])).toEqual([
      ['root', 25, 20_480 * 1024, 57_344 * 1024],
      ['tmp', 1, 2_048 * 1024, 243_712 * 1024],
    ]);
    expect(h.storagePct).toBe(25);
    expect(h.storageFree).toBe(57_344 * 1024);
  });

  it('never leave the tiles empty: no root, no available, some swap', () => {
    const h = health({
      localtime: 10,
      uptime: 5,
      load: [0, 0, 0],
      memory: {
        total: 256 * 1048576,
        free: 100 * 1048576,
        shared: 0,
        buffered: 6 * 1048576,
        cached: 30 * 1048576,
      },
      tmp: { total: 1024, free: 768, used: 256, avail: 768 },
      swap: { total: 64 * 1048576, free: 48 * 1048576 },
    } as SystemInfo);
    expect(h.memory.available).toBe(136 * 1048576);
    expect(h.memPct).toBe(47);
    expect(h.memory.swap).toEqual({ used: 16 * 1048576, total: 64 * 1048576, free: 48 * 1048576, pct: 25 });
    expect(h.disks.map((d) => d.key)).toEqual(['tmp']);
    expect(h.storagePct).toBe(25);
    // Empty root (initramfs) is skipped too.
    const r = health({ ...({} as SystemInfo), memory: { total: 0 } } as SystemInfo);
    expect(r.memPct).toBe(0);
    expect(r.disks).toEqual([]);
    expect(r.storagePct).toBeUndefined();
  });

  it('find the guest Wi-Fi of the demo', async () => {
    const g = guestWifi(unwrap(await backend.uci.get('wireless')));
    expect(g).toEqual({ sections: ['guest_2g', 'guest_5g'], ssid: 'Orbo-Guest', on: true });
  });
});

describe('live throughput window (#311)', () => {
  it('keeps the last readings, right-aligned, in Mbps', () => {
    const w = new LiveWindow(4);
    expect(w.values().down.every(Number.isNaN)).toBe(true);
    w.push(1000, { down: 10e6, up: 1e6 });
    w.push(2000, { down: 20e6, up: 2e6 });
    expect(w.values().down.slice(2)).toEqual([10, 20]);
    expect(w.values().up.slice(0, 2).every(Number.isNaN)).toBe(true);
    for (let i = 3; i <= 6; i++) w.push(i * 1000, { down: i * 1e6, up: 0 });
    expect(w.down.length).toBe(4);
    expect(w.values().down).toEqual([3, 4, 5, 6]);
    expect(w.last).toBe(6000);
  });

  it('starts over after a gap (hidden tab, Live left a while)', () => {
    const w = new LiveWindow(4);
    w.push(1000, { down: 1e6, up: 0 });
    w.push(2000 + LIVE_GAP, { down: 2e6, up: 0 });
    expect(w.down).toEqual([2]);
    expect(w.last).toBe(2000 + LIVE_GAP);
  });
});

describe('Dashboard screen', () => {
  it('throughput card: Live by default, then 1 h and 24 h (#311)', async () => {
    const devices = vi.spyOn(backend.network, 'devices');
    const series = vi.spyOn(backend.traffic, 'series');
    const { container } = render(Page);
    const card = (await screen.findByRole('heading', { name: 'Throughput' })).closest('section')!;
    const radios = within(card).getAllByRole('radio');
    expect(radios.map((r) => r.textContent?.trim())).toEqual(['Live', '1 h', '24 h']);
    expect(within(card).getByRole('radio', { name: 'Live' }).getAttribute('aria-checked')).toBe('true');
    expect(within(card).getByText('Last 3 minutes')).toBeTruthy();
    // Live polls the counters every second and draws them without asking for a series.
    await waitFor(() => expect(devices.mock.calls.length).toBeGreaterThanOrEqual(3), { timeout: 4000 });
    await waitFor(
      () =>
        expect(within(card).getByRole('img').getAttribute('aria-label')).toMatch(/in Mbps, last 3 minutes/),
      { timeout: 4000 },
    );
    expect(container.querySelector('clipPath')).toBeTruthy();
    expect(series).not.toHaveBeenCalled();

    await fireEvent.click(within(card).getByRole('radio', { name: '1 h' }));
    expect(within(card).getByText('Last hour')).toBeTruthy();
    await waitFor(() => expect(series).toHaveBeenCalledWith({ scope: 'total', range: '1h', step: 60 }));
    await waitFor(() =>
      expect(within(card).getByRole('img').getAttribute('aria-label')).toMatch(/in Mbps, last hour/),
    );

    await fireEvent.click(within(card).getByRole('radio', { name: '24 h' }));
    expect(within(card).getByText('Last 24 hours')).toBeTruthy();
    await waitFor(() => expect(series).toHaveBeenCalledWith({ scope: 'total', range: '24h', step: 300 }));
    await waitFor(() =>
      expect(within(card).getByRole('img').getAttribute('aria-label')).toMatch(/in Mbps, last 24 hours/),
    );
    expect(container.querySelector('clipPath')).toBeNull();
    vi.restoreAllMocks();
  }, 12_000);

  it('shows status, uplinks, busiest devices and alerts', async () => {
    render(Page);
    expect(await screen.findByRole('heading', { name: 'Everything is running smoothly' })).toBeTruthy();
    expect(await screen.findByText(/24 devices are online/)).toBeTruthy();
    expect(await screen.findByText('Fiber · Port 1')).toBeTruthy();
    expect(await screen.findByText('84.12.53.201')).toBeTruthy();
    const top = (await screen.findByRole('heading', { name: 'Busiest devices today' })).closest('section')!;
    expect(await within(top).findByText('Living-room TV')).toBeTruthy();
    // Ports and busiest devices share one card (#289), each part keeps its action.
    const card = screen.getByRole('region', { name: 'Devices & ports' });
    expect(within(card).getByRole('heading', { name: 'Ports' })).toBeTruthy();
    expect(within(card).getByRole('heading', { name: 'Busiest devices today' })).toBeTruthy();
    expect(within(card).getByRole('link', { name: 'Edit roles' }).getAttribute('href')).toBe('#/lan');
    expect(
      within(card)
        .getByRole('link', { name: /^All \d+$/ })
        .getAttribute('href'),
    ).toBe('#/clients');
    expect(screen.getAllByRole('region', { name: 'Ports' })).toHaveLength(1);
    expect(await screen.findByText('Fiber went down. Switched to the backup connection.')).toBeTruthy();
  });

  it('shows the Wi-Fi uplink alone, with live speeds, when the wired one is unplugged and unused (#199)', async () => {
    vi.spyOn(backend.wan, 'status').mockResolvedValue(ok(ov(wired('disabled'), wwan)));
    const real = backend.network.devices.bind(backend.network);
    // The demo has no Wi-Fi uplink device: give it the counters of the demo's WAN port.
    vi.spyOn(backend.network, 'devices').mockImplementation(async () => {
      const r = await real();
      return r.ok ? ok({ ...r.data, 'phy0-sta0': r.data.wan! }) : r;
    });
    const { container } = render(Page);
    expect(await screen.findByText('1 uplink')).toBeTruthy();
    await waitFor(() => expect(screen.getByText(/^Wi-Fi uplink · ↓ .+ \/ ↑ .+/)).toBeTruthy(), {
      timeout: 6000,
    });
    expect(screen.queryByText(/^Internet ·/)).toBeNull();
    expect(container.querySelector('.map .link.down')).toBeNull();
    await waitFor(
      () => expect(container.querySelector('.map .lbl.lan')?.textContent).toMatch(/↓ .+ \/ ↑ .+/),
      {
        timeout: 6000,
      },
    );
    const card = (await screen.findByRole('heading', { name: 'Internet' })).closest('section')!;
    expect(within(card).queryByText(/Port/)).toBeNull();
    expect(within(card).getByText(/^\d+(\.\d)? \/ \d+(\.\d)?$/)).toBeTruthy();
    expect(screen.getByRole('heading', { name: 'Everything is running smoothly' })).toBeTruthy();
    vi.restoreAllMocks();
  }, 10_000);

  it('says "No cable" for an unplugged dual WAN member (#199)', async () => {
    vi.spyOn(backend.wan, 'status').mockResolvedValue(ok(dual(wired('offline'), wwan)));
    const ports = unwrap(await backend.ports.list()).map((p) =>
      p.device === 'wan' ? { ...p, carrier: false } : p,
    );
    vi.spyOn(backend.ports, 'list').mockResolvedValue(ok(ports));
    const { container } = render(Page);
    expect(await screen.findByText('Internet · no cable')).toBeTruthy();
    expect(screen.getByText('No cable')).toBeTruthy();
    expect(container.querySelector('.map .link.down')).toBeTruthy();
    vi.restoreAllMocks();
  });

  it('shows memory and storage like LuCI, with bars', async () => {
    render(Page);
    expect(await screen.findByRole('meter', { name: 'Disk (overlay)' })).toBeTruthy();
    expect(screen.getByRole('meter', { name: 'Temporary (/tmp)' })).toBeTruthy();
    for (const name of ['Available', 'Used', 'Buffered', 'Cached'])
      expect(screen.getByRole('meter', { name })).toBeTruthy();
    expect(screen.queryByRole('meter', { name: 'Swap' })).toBeNull();
    expect(screen.getByText('512 MB total')).toBeTruthy();
    expect(screen.getByText('22 MB / 32 MB · 69%')).toBeTruthy();
  });

  it('a quick toggle stages into safe apply', async () => {
    render(Page);
    const sw = await screen.findByRole('switch', { name: 'Guest Wi-Fi' });
    await waitFor(() => expect((sw as HTMLInputElement).checked).toBe(true));
    await fireEvent.click(sw);
    await waitFor(async () => expect(unwrap(await backend.apply.diff()).length).toBeGreaterThan(0));
    const changes = unwrap(await backend.apply.diff());
    expect(changes.every((c) => c.label === 'Turn off guest Wi-Fi')).toBe(true);
    expect(await screen.findByText('Not applied yet')).toBeTruthy();
  });

  it('quick toggles: the Customize sheet reorders, removes and adds, live and saved (#287)', async () => {
    render(Page);
    await screen.findByRole('switch', { name: 'VPN server' });
    await fireEvent.click(screen.getByRole('button', { name: 'Customize' }));
    const sheet = screen.getByRole('dialog', { name: 'Quick toggles' });
    const saved = async () => unwrap(await backend.uci.get('orbo')).main?.quick;
    expect(within(sheet).getByText('4 of 8 slots')).toBeTruthy();
    // more quick toggles (#307): the new kinds are offered (Main Wi-Fi, the demo's VPN client, Tailscale, UPnP)
    for (const name of ['Main Wi-Fi', 'Tailscale', 'UPnP'])
      expect(await within(sheet).findByRole('button', { name: `Add ${name}` })).toBeTruthy();

    // reorder with the arrow keys on the handle (#307), announced
    const handle = within(sheet).getByRole('button', {
      name: 'Move VPN server, position 4 of 4: arrow keys',
    });
    handle.focus();
    await fireEvent.keyDown(handle, { key: 'ArrowUp' });
    await waitFor(async () =>
      expect(await saved()).toEqual(['guest-wifi', 'pause:kids', 'vpn-server', 'adblock']),
    );
    expect(within(sheet).getByText('VPN server moved to position 3 of 4')).toBeTruthy();
    // the tiles behind follow
    const names = () => screen.getAllByRole('switch').map((x) => x.getAttribute('aria-labelledby'));
    const order = names().map((id) => document.getElementById(id!)!.textContent);
    expect(order).toEqual(['Guest Wi-Fi', 'Pause Kids', 'VPN server', 'Ad blocking']);
    // focus stays on the moved toggle's handle
    await waitFor(() =>
      expect(document.activeElement).toBe(
        within(sheet).getByRole('button', { name: 'Move VPN server, position 3 of 4: arrow keys' }),
      ),
    );
    await fireEvent.keyDown(document.activeElement!, { key: 'ArrowUp' });
    await fireEvent.keyDown(document.activeElement!, { key: 'ArrowUp' }); // queued behind the first save
    await waitFor(async () =>
      expect(await saved()).toEqual(['vpn-server', 'guest-wifi', 'pause:kids', 'adblock']),
    );
    await fireEvent.keyDown(document.activeElement!, { key: 'ArrowUp' }); // already first: nothing
    await fireEvent.keyDown(
      within(sheet).getByRole('button', { name: 'Move VPN server, position 1 of 4: arrow keys' }),
      {
        key: 'ArrowDown',
      },
    );
    await waitFor(async () =>
      expect(await saved()).toEqual(['guest-wifi', 'vpn-server', 'pause:kids', 'adblock']),
    );

    await fireEvent.click(
      within(sheet).getByRole('button', { name: 'Remove Guest Wi-Fi from the dashboard' }),
    );
    await waitFor(async () => expect(await saved()).toEqual(['vpn-server', 'pause:kids', 'adblock']));
    expect(screen.queryByRole('switch', { name: 'Guest Wi-Fi' })).toBeNull();
    expect(within(sheet).getByText('3 of 8 slots')).toBeTruthy();
    expect(within(sheet).getByText('Empty slot. Add one from the list below.')).toBeTruthy();

    await fireEvent.click(within(sheet).getByRole('button', { name: 'Add Guest Wi-Fi' }));
    await waitFor(async () =>
      expect(await saved()).toEqual(['vpn-server', 'pause:kids', 'adblock', 'guest-wifi']),
    );
    expect(await screen.findByRole('switch', { name: 'Guest Wi-Fi' })).toBeTruthy();
    expect(unwrap(await backend.apply.diff())).toEqual([]); // a preference, not staged

    await fireEvent.click(within(sheet).getByRole('button', { name: 'Back to the default four' }));
    await waitFor(async () =>
      expect(await saved()).toEqual(['guest-wifi', 'pause:*', 'adblock', 'vpn-server']),
    );
  });

  it('quick toggles: more kinds (#307): main Wi-Fi, a VPN client, Tailscale and UPnP', async () => {
    unwrap(await backend.maintenance.setQuick(['main-wifi', 'vpn-client:orbo_vpnc1', 'tailscale', 'upnp']));
    render(Page);
    const order = ['Main Wi-Fi', 'Office VPN', 'Tailscale', 'UPnP'];
    for (const name of order) expect(await screen.findByRole('switch', { name })).toBeTruthy();
    const names = () =>
      screen
        .getAllByRole('switch')
        .map((x) => document.getElementById(x.getAttribute('aria-labelledby')!)!.textContent);
    expect(names()).toEqual(order);
    const sw = (name: string) => screen.getByRole('switch', { name }) as HTMLInputElement;
    await waitFor(() => expect(sw('UPnP').checked).toBe(true));
    await waitFor(() => expect(sw('Tailscale').checked).toBe(true));
    expect(sw('Main Wi-Fi').checked).toBe(true);

    // Tailscale acts at once, nothing staged
    await fireEvent.click(sw('Tailscale'));
    await waitFor(async () => expect(unwrap(await backend.tailscale.status()).enabled).toBe(false));
    expect(unwrap(await backend.apply.diff())).toEqual([]);
    await waitFor(() => expect(sw('Tailscale').checked).toBe(false));

    // the others stage into safe apply
    await fireEvent.click(sw('UPnP'));
    await waitFor(async () =>
      expect(unwrap(await backend.apply.diff()).some((c) => c.config === 'upnpd')).toBe(true),
    );
    await fireEvent.click(sw('Main Wi-Fi'));
    await waitFor(async () =>
      expect(unwrap(await backend.apply.diff()).some((c) => c.label === 'Turn off the main Wi-Fi')).toBe(
        true,
      ),
    );
    const vpnOn = sw('Office VPN').checked;
    await fireEvent.click(sw('Office VPN'));
    await waitFor(async () =>
      expect(unwrap(await backend.apply.diff()).some((c) => c.config === 'network')).toBe(true),
    );
    await waitFor(() => expect(sw('Office VPN').checked).toBe(!vpnOn));
  });

  it('quick toggles: when the eight slots are full, Add waits for a free slot (#307)', async () => {
    unwrap(await backend.parental.setGroup({ name: 'Teens', macs: ['aa:bb:cc:dd:ee:ff'] }));
    unwrap(await backend.apply.apply());
    unwrap(await backend.apply.keep());
    await apply.refresh();
    const eight = [
      'guest-wifi',
      'pause:kids',
      'adblock',
      'vpn-server',
      'main-wifi',
      'vpn-client:orbo_vpnc1',
      'tailscale',
      'upnp',
    ];
    unwrap(await backend.maintenance.setQuick(eight));
    render(Page);
    await screen.findByRole('switch', { name: 'VPN server' });
    await fireEvent.click(screen.getByRole('button', { name: 'Customize' }));
    const sheet = screen.getByRole('dialog', { name: 'Quick toggles' });
    expect(within(sheet).getByText('8 of 8 slots')).toBeTruthy();
    const add = (await within(sheet).findByRole('button', { name: 'Add Pause Teens' })) as HTMLButtonElement;
    expect(add.disabled).toBe(true);
    await fireEvent.click(
      within(sheet).getByRole('button', { name: 'Remove Ad blocking from the dashboard' }),
    );
    await waitFor(() => expect(add.disabled).toBe(false));
    await fireEvent.click(add);
    await waitFor(async () =>
      expect(unwrap(await backend.uci.get('orbo')).main?.quick).toEqual([
        ...eight.filter((x) => x !== 'adblock'),
        'pause:teens',
      ]),
    );
    expect(await screen.findByRole('switch', { name: 'Pause Teens' })).toBeTruthy();
  });
});

describe('quick toggles store (#204)', () => {
  it('reads orbo.main.quick, translating the ids Settings wrote before', () => {
    expect(quickOf(undefined)).toBeNull();
    expect(quickOf(['none'])).toEqual([]);
    expect(quickOf(['pause-kids', 'ad-blocking', 'smart-queue', 'wifi', 'vpn-server'])).toEqual([
      'pause:*',
      'adblock',
      'vpn-server',
    ]);
    // more quick toggles (#307), at most eight kept
    expect(
      normalize(['main-wifi', 'tailscale', 'upnp', 'vpn-client:orbo_vpnc1', 'vpn-client:', 'vpn-client:a b']),
    ).toEqual(['main-wifi', 'tailscale', 'upnp', 'vpn-client:orbo_vpnc1']);
    expect(normalize(['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i'].map((x) => `pause:${x}`))).toHaveLength(8);
    expect(normalize(['adblock', 'ad-blocking', 'pause:kids', 'guest-wifi', 'vpn-server'])).toEqual([
      'adblock',
      'pause:kids',
      'guest-wifi',
      'vpn-server',
    ]);
  });

  it("moves this browser's old choice to the router when the router has none", async () => {
    localStorage.setItem('orbo.dashboard.quick', JSON.stringify(['vpn-server', 'adblock']));
    await quick.load();
    expect(quick.ids).toEqual(['vpn-server', 'adblock']);
    expect(unwrap(await backend.uci.get('orbo')).main?.quick).toEqual(['vpn-server', 'adblock']);
    expect(localStorage.getItem('orbo.dashboard.quick')).toBeNull();
  });

  it("the router's choice wins over this browser's old one", async () => {
    unwrap(await backend.maintenance.setQuick(['guest-wifi']));
    localStorage.setItem('orbo.dashboard.quick', JSON.stringify(['vpn-server']));
    await quick.load();
    expect(quick.ids).toEqual(['guest-wifi']);
    expect(localStorage.getItem('orbo.dashboard.quick')).toBeNull();
  });

  it('the router refuses unknown ids and more than eight', async () => {
    const bad = await backend.maintenance.setQuick(['wifi']);
    expect(!bad.ok && bad.error.fields).toEqual({ quick: 'bad-value' });
    const many = await backend.maintenance.setQuick([
      'guest-wifi',
      'adblock',
      'vpn-server',
      'pause:*',
      'pause:x',
      'main-wifi',
      'tailscale',
      'upnp',
      'vpn-client:x',
    ]);
    expect(!many.ok && many.error.fields).toEqual({ quick: 'too-many' });
    await quick.load();
    const r = await quick.set(['pause:x', 'pause:x']);
    expect(r.ok && r.data.quick).toEqual(['pause:x']);
  });
});

describe('temperature (#365)', () => {
  const s = (o: Partial<TemperatureSensor>): TemperatureSensor => ({
    id: 'a',
    name: 'x',
    kind: 'other',
    c: 50,
    level: 'ok',
    ...o,
  });

  it('shows the processor, unless another sensor is close to its own limit', () => {
    const cpu = s({ id: 'cpu', kind: 'cpu', c: 48 });
    const wifi = s({ id: 'wifi', kind: 'wifi', c: 70 });
    expect(hottest([wifi, cpu])?.id).toBe('cpu');
    expect(hottest([{ ...wifi, level: 'critical', crit: 70 }, cpu])?.id).toBe('wifi');
    expect(hottest([wifi])?.id).toBe('wifi');
    expect(hottest([])).toBeNull();
    expect(hottest(undefined)).toBeNull();
  });

  it('is on the router card, and absent without a sensor', async () => {
    const { unmount } = render(Page);
    expect((await screen.findAllByText('Temperature')).length).toBeGreaterThan(0);
    unmount();
    const spy = vi.spyOn(backend.maintenance, 'sensors').mockResolvedValue(ok({ sensors: [] }));
    render(Page);
    await screen.findByText('Up for');
    await waitFor(() => expect(spy).toHaveBeenCalled());
    expect(screen.queryByText('Temperature')).toBeNull();
    spy.mockRestore();
  });
});
