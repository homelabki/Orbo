import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import {
  unwrap,
  type Client,
  type DeviceStatus,
  type SystemInfo,
  type WanOverview,
  type WanStatus,
} from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { normalize, quick, quickOf } from '$lib/dashboard/quick.svelte';
import { backend, resetDemo } from '../../mock/backend';
import { RateMeter, bits, guestWifi, health, seriesMbps, summary } from './model';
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
const devs = (n: number) => Array.from({ length: n }, () => ({ online: true }) as Client);

describe('status sentence', () => {
  it('says all is well with the backup ready', () => {
    const s = summary(ov(up('wan', 'Fiber', 'online'), up('wan2', 'Cable', 'standby')), devs(24));
    expect(s).toEqual({
      tone: 'success',
      badge: 'All systems normal',
      title: 'Everything is running smoothly',
      text: 'Internet is up on Fiber, and Cable is ready as a backup. 24 devices are online.',
    });
  });
  it('warns when running on the backup, and says when the internet is down', () => {
    const s = summary(ov(up('wan', 'Fiber', 'offline', false), up('wan2', 'Cable', 'online')), devs(1));
    expect(s.tone).toBe('warning');
    expect(s.text).toBe('Fiber is down, so traffic goes through Cable. 1 device is online.');
    expect(summary(ov(up('wan', 'Fiber', 'offline', false)), []).tone).toBe('danger');
  });
});

describe('live values', () => {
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

describe('Dashboard screen', () => {
  it('shows status, uplinks, busiest devices and alerts', async () => {
    render(Page);
    expect(await screen.findByRole('heading', { name: 'Everything is running smoothly' })).toBeTruthy();
    expect(await screen.findByText(/24 devices are online/)).toBeTruthy();
    expect(await screen.findByText('Fiber · Port 1')).toBeTruthy();
    expect(await screen.findByText('84.12.53.201')).toBeTruthy();
    const top = (await screen.findByRole('heading', { name: 'Busiest devices today' })).closest('section')!;
    expect(await within(top).findByText('Living-room TV')).toBeTruthy();
    expect(await screen.findByText('Fiber went down. Switched to the backup connection.')).toBeTruthy();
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

  it('quick toggles can be chosen', async () => {
    render(Page);
    await screen.findByRole('switch', { name: 'VPN server' });
    await fireEvent.click(screen.getByRole('button', { name: 'Customize' }));
    const dialog = screen.getByRole('dialog', { name: 'Quick toggles' });
    await fireEvent.click(within(dialog).getByRole('checkbox', { name: 'VPN server' }));
    await waitFor(() => expect(screen.queryByRole('switch', { name: 'VPN server' })).toBeNull());
    await waitFor(async () =>
      expect(unwrap(await backend.uci.get('orbo')).main?.quick).toEqual([
        'guest-wifi',
        'pause:kids',
        'adblock',
      ]),
    );
    expect(unwrap(await backend.apply.diff())).toEqual([]); // a preference, not staged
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

  it('the router refuses unknown ids and more than four', async () => {
    const bad = await backend.maintenance.setQuick(['wifi']);
    expect(!bad.ok && bad.error.fields).toEqual({ quick: 'bad-value' });
    const many = await backend.maintenance.setQuick([
      'guest-wifi',
      'adblock',
      'vpn-server',
      'pause:*',
      'pause:x',
    ]);
    expect(!many.ok && many.error.fields).toEqual({ quick: 'too-many' });
    await quick.load();
    const r = await quick.set(['pause:x', 'pause:x']);
    expect(r.ok && r.data.quick).toEqual(['pause:x']);
  });
});
