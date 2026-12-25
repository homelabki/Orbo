import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cleanup, fireEvent, render, screen, within } from '@testing-library/svelte';
import { unwrap, type Client, type TrafficSummary } from '$api';
import { backend, resetDemo } from '../../mock/backend';
import { bestOf, budget } from '$lib/test-timing';
import {
  SpeedMeter,
  buildRows,
  counts,
  loadView,
  saveView,
  search,
  signalBars,
  signalLevel,
  sortRows,
  toCsv,
  type Row,
} from './model';
import Page from './Page.svelte';

// 22 Nov 2026, the demo's reference day: ESP-3F2A and the two guest devices joined this week.
const NOW = Math.floor(Date.UTC(2026, 10, 22, 13, 2) / 1000);

beforeEach(async () => {
  resetDemo();
  sessionStorage.clear();
  await backend.session.login('root', 'demo');
});

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

async function demoRows(now = NOW): Promise<Row[]> {
  const [c, tr, p] = await Promise.all([
    backend.clients.list(),
    backend.traffic.summary({ limit: 0 }),
    backend.ports.list(),
  ]);
  return buildRows(unwrap(c), { traffic: unwrap(tr), ports: unwrap(p), now });
}

describe('client rows', () => {
  it('match the demo home: 25 devices, 19 on Wi-Fi, 5 wired, Home 15, Guest 4, Smart home 6', async () => {
    const rows = await demoRows();
    expect(counts(rows)).toEqual({
      all: 25,
      wifi: 19,
      wired: 5,
      lan: 15,
      guest: 4,
      iot: 6,
      blocked: 1,
      ap: 2,
    });
    expect(rows.filter((r) => r.online)).toHaveLength(24);
    expect(
      rows
        .filter((r) => r.isNew)
        .map((r) => r.name)
        .sort(),
    ).toEqual(['ESP-3F2A', 'Guest laptop', 'Guest phone']);
    const old = rows.find((r) => r.name === 'Old tablet')!;
    expect(old).toMatchObject({ blocked: true, online: false, connection: 'Offline · blocked' });
    const nas = rows.find((r) => r.name === 'NAS')!;
    expect(nas.wired).toBe(true);
    expect(nas.connection).toMatch(/^Port \S+ · \d/);
    const ipad = rows.find((r) => r.name === 'Kids iPad')!;
    expect(ipad.connection).toMatch(/^5 GHz · /);
    expect(ipad.signal).toBeLessThan(-55);
    expect(ipad.usage).toBeGreaterThan(5e9);
  });

  it('mark access points (#346): an Orbo AP and a Ubiquiti one, with their icon', async () => {
    const rows = await demoRows();
    const aps = rows.filter((r) => r.ap);
    expect(aps.map((r) => r.name).sort()).toEqual(['Garden AP', 'Upstairs AP']);
    expect(aps.every((r) => r.icon === 'ap')).toBe(true);
    const list = unwrap(await backend.clients.list());
    expect(list.find((c) => c.name === 'Upstairs AP')!.ap).toEqual({
      kind: 'orbo',
      role: 'ap',
      link: 'wired',
    });
    expect(list.find((c) => c.name === 'Garden AP')!.ap).toEqual({ kind: 'vendor' });
    expect(list.find((c) => c.name === 'NAS')!.ap).toBeUndefined();
  });

  it('setAccessPoint marks, unmarks and goes back to automatic', async () => {
    const NAS = '00:11:32:8E:4F:02';
    expect(unwrap(await backend.clients.setAccessPoint(NAS, true))).toMatchObject({
      ap: { kind: 'user', link: 'wired' },
      ap_mark: true,
    });
    const off = unwrap(await backend.clients.setAccessPoint('78:8a:20:5a:71:e3', false));
    expect([off.ap, off.ap_mark]).toEqual([undefined, false]);
    const auto = unwrap(await backend.clients.setAccessPoint('78:8A:20:5A:71:E3', null));
    expect([auto.ap, auto.ap_mark]).toEqual([{ kind: 'vendor' }, undefined]);
    const bad = await backend.clients.setAccessPoint('nope', true);
    expect(bad.ok).toBe(false);
  });

  it('sort by usage (busiest first) and keep offline devices last', async () => {
    const rows = sortRows(await demoRows(), 'usage', 'desc');
    expect(rows[0]!.name).toBe('Living-room TV');
    expect(rows.at(-1)!.name).toBe('Old tablet');
    const byIp = sortRows(rows, 'ip', 'asc').map((r) => r.ip);
    expect(byIp.indexOf('192.168.1.10')).toBeLessThan(byIp.indexOf('192.168.1.15'));
    expect(sortRows(rows, 'name', 'asc')[0]!.name).toBe('Apple TV');
  });

  it('search by name, vendor, IP or any spelling of the MAC', async () => {
    const rows = await demoRows();
    const find = (q: string) => rows.filter((r) => search(r, q)).map((r) => r.name);
    expect(find('kids')).toEqual(expect.arrayContaining(['Kids iPad', 'Kids laptop']));
    expect(find('192.168.1.42')).toEqual(['Living-room TV']);
    expect(find('3c22fb')).toEqual(['Kids iPad']);
    expect(find('3C-22-FB')).toEqual(['Kids iPad']);
    expect(find('synology')).toEqual(['NAS']);
  });

  it('signal levels follow the legend', () => {
    expect([signalLevel(-52), signalLevel(-63), signalLevel(-74)]).toEqual(['good', 'fair', 'weak']);
    expect([signalBars(-47), signalBars(-58), signalBars(-66), signalBars(-80)]).toEqual([4, 3, 2, 1]);
  });

  it('exports CSV with quoting and no formulas', () => {
    const rows: Row[] = [
      {
        mac: 'AA:BB:CC:DD:EE:FF',
        name: '=HYPERLINK("x")',
        vendor: 'Acme, Inc',
        ip: '192.168.1.5',
        network: 'lan',
        online: true,
        wifi: true,
        wired: false,
        connection: '5 GHz · Home',
        signal: -60,
        speed: { down: 12_300_000, up: 400_000 },
        usage: 1234,
        blocked: false,
        isNew: true,
        waiting: false,
        ap: false,
        icon: 'clients',
      },
    ];
    const [head, line] = toCsv(rows).trim().split('\r\n');
    expect(head).toMatch(/^Name,Vendor,IP address,MAC address,/);
    expect(line).toBe(
      `"'=HYPERLINK(""x"")","Acme, Inc",192.168.1.5,AA:BB:CC:DD:EE:FF,Home,5 GHz · Home,-60,12.3,0.4,1234,yes,no,yes`,
    );
  });

  it('remember the view for the session and ignore junk', () => {
    saveView({ sort: 'name', dir: 'asc', filter: 'guest', q: 'tab', hidden: ['mac'] });
    expect(loadView()).toEqual({ sort: 'name', dir: 'asc', filter: 'guest', q: 'tab', hidden: ['mac'] });
    sessionStorage.setItem('orbo.clients.view', '{"sort":"evil","filter":3,"hidden":["x","ip"]}');
    expect(loadView()).toEqual({ sort: 'usage', dir: 'desc', filter: 'all', q: '', hidden: ['ip'] });
    sessionStorage.setItem('orbo.clients.view', 'not json');
    expect(loadView().sort).toBe('usage');
  });

  it('handle 250 devices quickly', () => {
    const many: Client[] = Array.from({ length: 250 }, (_, i) => ({
      mac: `02:00:00:00:${(i >> 8).toString(16).padStart(2, '0')}:${(i & 255).toString(16).padStart(2, '0')}`.toUpperCase(),
      name: `Device ${i}`,
      random_mac: true,
      ipv4: `192.168.1.${i % 250}`,
      ipv6: [],
      network: ['lan', 'guest', 'iot'][i % 3],
      online: i % 10 !== 0,
      connection:
        i % 4 ? { type: 'wifi', band: '5g', signal: -40 - (i % 40) } : { type: 'wired', device: 'lan1' },
      blocked: i % 50 === 0,
      sources: ['dhcp'],
    }));
    const best = bestOf(10, () => {
      const rows = buildRows(many, { now: NOW });
      sortRows(
        rows.filter((r) => search(r, 'dev')),
        'signal',
        'desc',
      );
      counts(rows);
    });
    expect(best).toBeLessThan(budget(50));
  });
});

describe('speed meter', () => {
  const wifi = (rx: number, tx: number): Client => ({
    mac: 'AA:AA:AA:AA:AA:AA',
    name: 'Phone',
    random_mac: false,
    ipv6: [],
    online: true,
    connection: { type: 'wifi', rx_bytes: rx, tx_bytes: tx },
    blocked: false,
    sources: ['wifi'],
  });
  const wired: Client = {
    mac: 'BB:BB:BB:BB:BB:BB',
    name: 'NAS',
    random_mac: false,
    ipv6: [],
    online: true,
    connection: { type: 'wired', device: 'lan2' },
    blocked: false,
    sources: ['neigh'],
  };
  it('uses Wi-Fi counters between polls (AP tx is the download)', () => {
    const m = new SpeedMeter();
    expect(m.update([wifi(0, 0)], undefined, 100).size).toBe(0);
    const s = m.update([wifi(125_000, 1_250_000)], undefined, 105).get('AA:AA:AA:AA:AA:AA')!;
    expect(s.down).toBeCloseTo(2_000_000);
    expect(s.up).toBeCloseTo(200_000);
    // Reconnected: counters start over, no negative speed.
    expect(m.update([wifi(10, 10)], undefined, 110).has('AA:AA:AA:AA:AA:AA')).toBe(false);
  });

  it("takes the router's per-client rate, never the sliding 24-hour sum (#316)", () => {
    // A wired Steam Deck on a bridge-mode router: 104 GB in 24 h, busier yesterday than now.
    const deck: Client = { ...wired, mac: '10:82:86:00:3D:EC', name: 'SteamDeck' };
    const sum = (day: number, rate?: { down: number; up: number }) =>
      ({
        now: 1000,
        source: 'nft',
        clients: [{ id: deck.mac, mac: deck.mac, day: { down: day, up: 0 }, ...(rate ? { rate } : {}) }],
      }) as unknown as TrafficSummary;
    const m = new SpeedMeter();
    expect(m.update([deck], sum(104e9, { down: 2_500_000, up: 50_000 }), 1000).get(deck.mac)).toEqual({
      down: 20_000_000,
      up: 400_000,
    });
    // Stale sample (no `rate`): no speed rather than one from the shrinking 24-hour sum.
    expect(m.update([deck], sum(103e9), 1060).has(deck.mac)).toBe(false);
  });
});

describe('Clients screen', () => {
  it('lists the devices with filters, flags and sorting', async () => {
    render(Page, { params: [], query: new URLSearchParams() });
    expect(await screen.findByRole('heading', { name: /^24 devices connected/ })).toBeTruthy();
    const table = screen.getByRole('table');
    expect(within(table).getAllByRole('row')).toHaveLength(26);
    expect(within(table).getByRole('link', { name: 'Kids iPad' }).getAttribute('href')).toBe(
      '#/clients/3C:22:FB:90:11:AE',
    );
    const old = within(table).getByRole('link', { name: 'Old tablet' }).closest('tr')!;
    expect(within(old).getByText('Blocked')).toBeTruthy();

    const guest = screen.getByRole('button', { name: /^Guest\s+4$/ });
    await fireEvent.click(guest);
    expect(guest.getAttribute('aria-pressed')).toBe('true');
    expect(within(table).getAllByRole('row')).toHaveLength(5);
    expect(JSON.parse(sessionStorage.getItem('orbo.clients.view')!).filter).toBe('guest');

    await fireEvent.click(screen.getByRole('button', { name: /^All\s+25$/ }));
    await fireEvent.click(within(table).getByRole('button', { name: 'Name' }));
    const first = within(table).getAllByRole('row')[1]!;
    expect(within(first).getByRole('link').textContent).toBe('Apple TV');
    expect(within(table).getByRole('columnheader', { name: /Name/ }).getAttribute('aria-sort')).toBe(
      'ascending',
    );
  });

  it('filters by text and hides columns', async () => {
    render(Page, { params: [], query: new URLSearchParams() });
    const filter = await screen.findByRole('searchbox', { name: 'Filter by name, IP or MAC' });
    await fireEvent.input(filter, { target: { value: 'zzz' } });
    expect(await screen.findByText('No devices match')).toBeTruthy();
    await fireEvent.click(screen.getByRole('button', { name: 'Show all devices' }));
    expect(screen.getByRole('table')).toBeTruthy();

    await fireEvent.click(screen.getByRole('button', { name: 'Columns' }));
    await fireEvent.click(screen.getByRole('checkbox', { name: 'MAC address' }));
    expect(screen.queryByRole('columnheader', { name: 'MAC' })).toBeNull();
    expect(JSON.parse(sessionStorage.getItem('orbo.clients.view')!).hidden).toEqual(['mac']);
  });
});
