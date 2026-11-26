// Traffic (#59): the screen's numbers add up (networks + router itself = total), devices land on the
// network of their subnet, units read like the board, and the page renders on the mock backend.
import { render, screen } from '@testing-library/svelte';
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '$api';
import { backend, createMockBackend, resetDemo } from '../../mock/backend';
import { manualClock } from '../../mock/clock';
import { byNetwork, bytes, devicesPerNetwork, headline, networkOf, sum, topDevices } from './model';

const b = createMockBackend({ clock: manualClock() });

beforeEach(async () => {
  unwrap(await b.session.login('root', 'x'));
});

describe('traffic model', () => {
  it('formats bytes like the board', () => {
    expect(bytes(58.2e9)).toBe('58.2 GB');
    expect(bytes(300e6)).toBe('300 MB');
    expect(bytes(1.41e12)).toBe('1.41 TB');
    expect(bytes(6.1e9)).toBe('6.1 GB');
  });

  it('networks and router itself add up to the WAN total', async () => {
    const s = unwrap(await b.traffic.summary({ limit: 0 }));
    const ifaces = unwrap(await b.network.interfaces());
    for (const range of ['day', 'month'] as const) {
      const rows = byNetwork(s, range, devicesPerNetwork(s, range, ifaces));
      expect(rows.map((r) => r.id)).toEqual(['lan', 'guest', 'iot', '_router']);
      expect(rows.reduce((a, r) => a + sum(r.bytes), 0)).toBeCloseTo(sum(s[range]), -3);
    }
    expect(headline(s, 'day', byNetwork(s, 'day', {}))).toMatch(
      /^58\.\d GB used in the last 24 hours, most of it at home$/,
    );
  });

  it('top devices: named, on their network, busiest first, shares of the busiest', async () => {
    const s = unwrap(await b.traffic.summary({ limit: 0 }));
    const ifaces = unwrap(await b.network.interfaces());
    const hints = unwrap(await b.hosts.hints());
    const top = topDevices(s, 'day', hints, ifaces, 'all');
    expect(top).toHaveLength(10);
    // Host names until friendly names exist (#40).
    expect(top[0]).toMatchObject({ name: 'Samsung-TV', network: 'lan', share: 100 });
    expect(top.every((d, i) => i === 0 || d.total <= top[i - 1]!.total)).toBe(true);
    const guest = topDevices(s, 'day', hints, ifaces, 'guest');
    expect(guest.every((d) => d.network === 'guest')).toBe(true);
    const perNet = devicesPerNetwork(s, 'day', ifaces);
    expect(Object.values(perNet).reduce((a, n) => a + n, 0)).toBe(
      s.clients.filter((c) => sum(c.day) > 0).length,
    );
  });

  it('maps addresses to subnets', () => {
    const ifaces = [
      { interface: 'lan', 'ipv4-address': [{ address: '192.168.1.1', mask: 24 }] },
      { interface: 'guest', 'ipv4-address': [{ address: '192.168.40.1', mask: 24 }] },
    ] as never;
    expect(networkOf('192.168.40.17', ifaces)).toBe('guest');
    expect(networkOf('10.0.0.1', ifaces)).toBeUndefined();
    expect(networkOf(undefined, ifaces)).toBeUndefined();
  });
});

describe('traffic page', () => {
  it('renders the headline and the cards', async () => {
    resetDemo();
    unwrap(await backend.session.login('root', 'demo'));
    const { default: Page } = await import('./Page.svelte');
    render(Page);
    expect(await screen.findByRole('heading', { name: /used in the last 24 hours/ })).toBeTruthy();
    expect(await screen.findByText('By network')).toBeTruthy();
    expect(await screen.findByText('Router itself')).toBeTruthy();
  });
});
