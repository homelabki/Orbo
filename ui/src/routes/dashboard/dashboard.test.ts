import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import {
  ok,
  unwrap,
  type Client,
  type PortInfo,
  type DeviceStatus,
  type SystemInfo,
  type WanOverview,
  type WanStatus,
} from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { quick } from '$lib/dashboard/quick.svelte';
import { backend, resetDemo } from '../../mock/backend';
import { RateMeter, bits, guestWifi, health, seriesMbps, summary, uplinkState } from './model';
import Page from './Page.svelte';

beforeEach(async () => {
  resetDemo();
  localStorage.clear();
  quick.reset();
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
  it('does not make the status sentence say the internet is down', () => {
    const s = summary(ov(wired('disabled'), wwan), devs(3));
    expect(s.tone).toBe('success');
    expect(s.text).toBe('Internet is up on Wi-Fi uplink. 3 devices are online.');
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

  it('shows an unplugged wired uplink not in use as muted, next to the Wi-Fi uplink (#199)', async () => {
    vi.spyOn(backend.wan, 'status').mockResolvedValue(ok(ov(wired('disabled'), wwan)));
    const ports = unwrap(await backend.ports.list()).map((p) =>
      p.device === 'wan' ? { ...p, carrier: false } : p,
    );
    vi.spyOn(backend.ports, 'list').mockResolvedValue(ok(ports));
    const { container } = render(Page);
    expect(await screen.findByText('Internet · no cable')).toBeTruthy();
    expect(screen.getByText('Wi-Fi uplink · online')).toBeTruthy();
    expect(container.querySelector('.map .link.idle')).toBeTruthy();
    expect(container.querySelector('.map .link.down')).toBeNull();
    expect(screen.getByRole('heading', { name: 'Everything is running smoothly' })).toBeTruthy();
    expect(screen.getByText('No cable')).toBeTruthy();
    vi.restoreAllMocks();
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
    expect(JSON.parse(localStorage.getItem('orbo.dashboard.quick')!)).toEqual([
      'guest-wifi',
      'pause:kids',
      'adblock',
    ]);
  });
});
