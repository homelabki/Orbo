import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { unwrap, type WanStatus } from '$api';
import { backend, resetDemo } from '../../mock/backend';
import { build, headline, nodeOrder, step } from './model';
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

  it('one internet item outside dual WAN; a member not in use is muted in dual WAN (#199, #217)', () => {
    const wwan: WanStatus = { interface: 'wwan', proto: 'dhcp', up: true, dns: [], mwan3: 'online' };
    const wan: WanStatus = { interface: 'wan', proto: 'dhcp', up: true, dns: [], mwan3: 'disabled' };
    const names = (policy?: 'failover') =>
      build({ wan: { uplinks: [wan, wwan], modems: [], ...(policy ? { policy } : {}) } }).uplinks.map((u) => [
        u.name,
        u.state,
        u.style,
      ]);
    expect(names()).toEqual([['Wi-Fi uplink', 'online', 'active']]);
    expect(names('failover')).toEqual([
      ['Internet', 'disabled', 'idle'],
      ['Wi-Fi uplink', 'online', 'active'],
    ]);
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
