import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { unwrap } from '$api';
import { backend, resetDemo } from '../../mock/backend';
import type { PortInfo, WanStatus } from '$api';
import { build, headline, nodeOrder, step } from './model';
import { wire } from './links';
import Page from './Page.svelte';

beforeEach(async () => {
  resetDemo();
  await backend.session.login('root', 'demo');
});

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

async function demo() {
  const [wan, ports, clients, wireless] = await Promise.all([
    backend.wan.status(),
    backend.ports.list(),
    backend.clients.list(),
    backend.wireless.status(),
  ]);
  return build({
    wan: unwrap(wan),
    ports: unwrap(ports),
    clients: unwrap(clients),
    wireless: unwrap(wireless),
  });
}

describe('topology model', () => {
  it('places every online demo device on a port or a Wi-Fi band, no mesh', async () => {
    const tp = await demo();
    expect(tp.uplinks.map((u) => [u.name, u.style])).toEqual([
      ['Fiber', 'active'],
      ['Cable', 'standby'],
    ]);
    expect(tp.online).toBe(24);
    expect(tp.ports.flatMap((p) => p.devices).length).toBe(5);
    expect(tp.bands.map((b) => b.band)).toEqual(['2g', '5g', '6g']);
    expect(tp.bands.reduce((n, b) => n + b.devices.length, 0)).toBe(19);
    expect(tp.other).toEqual([]);
    expect(tp.ports.find((p) => p.devices.some((d) => d.name === 'NAS'))?.speed).toBe(2500);
    expect(headline(tp)).toBe('2 uplinks, 3 Wi-Fi bands and 24 devices');
  });

  it('a member left out of dual WAN is muted, not red (#199, #217)', () => {
    const u = (i: WanStatus['interface'], up: boolean, mwan3: WanStatus['mwan3']): WanStatus => ({
      interface: i,
      proto: 'dhcp',
      up,
      dns: [],
      mwan3,
    });
    const tp = build({
      wan: {
        modems: [],
        policy: 'failover',
        uplinks: [u('wan', true, 'online'), u('wan2', true, 'standby'), u('wwan', true, 'disabled')],
      },
    });
    expect(tp.links.map((l) => [l.uplink.interface, l.style])).toEqual([
      ['wan', 'active'],
      ['wan2', 'standby'],
      ['wwan', 'idle'],
    ]);
    // The stock mwan3 `balanced` policy with one tracked uplink is not dual WAN: one link.
    const one = build({
      wan: {
        modems: [],
        policy: 'balance',
        uplinks: [u('wan', false, 'disabled'), u('wwan', true, 'online')],
      },
    });
    expect(one.links.map((l) => l.uplink.interface)).toEqual(['wwan']);
  });

  it('orders nodes for the arrow keys and follows the filter', async () => {
    const tp = await demo();
    const all = nodeOrder(tp, 'all');
    expect(all[0]).toBe('internet');
    expect(all).toContain('router');
    expect(nodeOrder(tp, 'wired').some((id) => id.startsWith('band:'))).toBe(false);
    expect(step(all, 'internet', 'ArrowRight')).toBe(all[1]);
    expect(step(all, 'internet', 'ArrowLeft')).toBe('internet');
    expect(step(all, 'router', 'End')).toBe(all.at(-1));
    expect(step(all, 'router', 'a')).toBeNull();
  });
});

const port = (device: string, label: string, carrier: boolean): PortInfo => ({
  device,
  label,
  index: 0,
  role: device === 'wan' ? 'wan' : 'lan',
  suggested: device === 'wan' ? 'wan' : 'lan',
  carrier,
  devices: 0,
  is_request_port: false,
});
const up = (o: Partial<WanStatus> & Pick<WanStatus, 'interface'>): WanStatus => ({
  proto: 'dhcp',
  up: true,
  dns: [],
  ...o,
});

describe('internet links (#215, #199, #217)', () => {
  it('draws one Internet link when the Wi-Fi uplink is the Internet and the wired WAN is unplugged', () => {
    const tp = build({
      wan: {
        modems: [],
        uplinks: [
          up({ interface: 'wan', device: 'wan', port: 'WAN', up: false, mwan3: 'disabled' }),
          up({ interface: 'wwan', device: 'phy0-sta0', mwan3: 'online' }),
        ],
      },
      ports: [port('wan', 'WAN', false), port('lan1', '1', true)],
    });
    expect(tp.uplinks).toHaveLength(2);
    expect(tp.uplinks[0]!.noCable).toBe(true);
    expect(tp.links.map((u) => [u.uplink.interface, u.style])).toEqual([['wwan', 'active']]);
    expect(nodeOrder(tp, 'all')).not.toContain('uplink:wan');
    expect(headline(tp)).toMatch(/^1 uplink,/);
  });

  it('also when the unplugged WAN is still tracked, outside dual WAN', () => {
    const tp = build({
      wan: {
        modems: [],
        uplinks: [
          up({ interface: 'wan', device: 'wan', up: false }),
          up({ interface: 'wwan', device: 'phy0-sta0' }),
        ],
      },
      ports: [port('wan', 'WAN', false)],
    });
    expect(tp.links.map((u) => u.uplink.interface)).toEqual(['wwan']);
  });

  it('keeps every uplink in dual WAN, a dead primary in red', () => {
    const tp = build({
      wan: {
        modems: [],
        policy: 'failover',
        uplinks: [
          up({ interface: 'wan', device: 'wan', up: false, mwan3: 'offline' }),
          up({ interface: 'wan2', device: 'lan4', mwan3: 'online' }),
        ],
      },
      ports: [port('wan', 'WAN', false), port('lan4', '4', true)],
    });
    expect(tp.links.map((u) => u.style)).toEqual(['down', 'active']);
  });

  it('with nothing online still draws the uplink, down', () => {
    const tp = build({ wan: { modems: [], uplinks: [up({ interface: 'wan', up: false })] } });
    expect(tp.links.map((u) => u.style)).toEqual(['down']);
  });
});

describe('connectors', () => {
  const a = { x: 100, y: 0, w: 100, h: 40 };
  it('curves from bottom centre to top centre with a downward arrow', () => {
    const w = wire(a, { x: 300, y: 100, w: 100, h: 40 }, 'curve');
    expect(w.d).toBe('M150 40C150 67 350 67 350 94');
    expect(w.arrow).toBe('M346.4 94L353.6 94L350 100Z');
  });
  it('goes straight when aligned', () => {
    expect(wire(a, { x: 100, y: 100, w: 100, h: 40 }, 'curve').d).toBe('M150 40V94');
  });
  it('elbows down a rail into the left side of a child', () => {
    const w = wire(a, { x: 140, y: 60, w: 80, h: 20 }, 'elbow');
    expect(w.d).toBe('M114 40V62Q114 70 122 70H134');
    expect(w.arrow).toBe('M134 66.4L134 73.6L140 70Z');
  });
});

describe('Topology screen', () => {
  it('shows the map, moves between nodes with the keyboard and opens their details', async () => {
    render(Page);
    expect(
      await screen.findByRole('heading', { name: '2 uplinks, 3 Wi-Fi bands and 24 devices' }),
    ).toBeTruthy();
    const map = await screen.findByRole('group', { name: /Network map of/ });
    const internet = await within(map).findByRole('button', { name: /^Internet/ });
    await fireEvent.click(internet);
    expect(internet.getAttribute('aria-pressed')).toBe('true');
    await fireEvent.keyDown(internet, { key: 'ArrowRight' });
    await waitFor(() =>
      expect(
        within(map)
          .getByRole('button', { name: /Fiber · Port 1/ })
          .getAttribute('aria-pressed'),
      ).toBe('true'),
    );
    expect(await screen.findByRole('heading', { name: 'Fiber · Port 1' })).toBeTruthy();
    expect(screen.getByText('84.12.53.201')).toBeTruthy();
    expect(within(map).getByRole('link', { name: 'Kids iPad' }).getAttribute('href')).toBe(
      '#/clients/3C:22:FB:90:11:AE',
    );
  });

  it('filters, hides names and switches to the list', async () => {
    render(Page);
    const map = await screen.findByRole('group', { name: /Network map of/ });
    await within(map).findByRole('button', { name: /2.4 GHz/ });
    await fireEvent.click(screen.getByRole('button', { name: /^Wired\s+5$/ }));
    expect(within(map).queryByRole('button', { name: /2.4 GHz/ })).toBeNull();
    await fireEvent.click(screen.getByRole('switch', { name: 'Show device names' }));
    expect(within(map).queryByRole('link', { name: 'Apple TV' })).toBeNull();
    await fireEvent.click(screen.getByRole('button', { name: 'List' }));
    expect(screen.queryByRole('group', { name: /Network map of/ })).toBeNull();
    expect(screen.getByText('Network list')).toBeTruthy();
  });
});
