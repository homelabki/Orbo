// clients (#40): the mock `orbo.clients` against the demo home and the safe-apply machine.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import type { Client } from '../api/types';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock } from './clock';
import { CLIENTS } from './fixtures';

let b: MockBackend;

beforeEach(async () => {
  b = createMockBackend({ clock: manualClock() });
  unwrap(await b.session.login('root', 'x'));
});

const list = async () => unwrap(await b.clients.list());
const byName = (l: Client[], name: string) => l.find((c) => c.name === name)!;
const IPAD = '3C:22:FB:90:11:AE';
const OLD = '60:D2:62:7A:13:C4';

async function applyKeep() {
  unwrap(await b.apply.apply(30));
  unwrap(await b.apply.keep());
}

describe('clients.list', () => {
  it('matches the demo home: 25 devices, 24 online, 19 Wi-Fi (6 Upstairs), 5 wired', async () => {
    const l = await list();
    expect(l).toHaveLength(25);
    const online = l.filter((c) => c.online);
    expect(online).toHaveLength(24);
    const wifi = online.filter((c) => c.connection.type === 'wifi');
    expect(wifi).toHaveLength(19);
    expect(online.filter((c) => c.connection.type === 'wired')).toHaveLength(5);
    expect(
      wifi.filter((c) => c.connection.type === 'wifi' && c.connection.node_name === 'Upstairs'),
    ).toHaveLength(6);
    expect(l.filter((c) => c.network === 'lan')).toHaveLength(15);
    expect(l.filter((c) => c.network === 'guest')).toHaveLength(4);
    expect(l.filter((c) => c.network === 'iot')).toHaveLength(6);
    expect(l.at(-1)!.name).toBe('Old tablet');
    expect(new Set(l.map((c) => c.mac))).toEqual(new Set(CLIENTS.map((c) => c.mac)));
  });

  it('fills each client from the running config and the runtime views', async () => {
    const l = await list();
    const ipad = byName(l, 'Kids iPad');
    expect(ipad).toMatchObject({
      mac: IPAD,
      custom_name: 'Kids iPad',
      hostname: 'Kids-iPad',
      vendor: 'Apple',
      random_mac: false,
      ipv4: '192.168.1.57',
      network: 'lan',
      online: true,
      fixed_ip: '192.168.1.57',
      blocked: false,
      connection: { type: 'wifi', node: '192.168.1.2', node_name: 'Upstairs', band: '5g', signal: -63 },
    });
    expect(ipad.sources).toEqual(['dhcp', 'neigh', 'wifi', 'static']);
    const tv = byName(l, 'Living-room TV');
    expect(tv.connection).toMatchObject({ type: 'wifi', node: null, band: '5g', ifname: expect.any(String) });
    expect(byName(l, 'NAS').connection).toEqual({ type: 'wired', device: 'lan2' });
    expect(byName(l, 'Old tablet')).toMatchObject({
      online: false,
      blocked: true,
      connection: { type: 'unknown' },
    });
    expect(byName(l, 'ESP-3F2A').first_seen).toBe(Math.floor(Date.parse('2026-11-22T08:00:00Z') / 1000));
  });

  it('get adds the UCI sections, and refuses bad or unknown MACs', async () => {
    const d = unwrap(await b.clients.get(IPAD.toLowerCase()));
    expect(d.sections).toEqual({ host: 'kids_ipad' });
    expect(unwrap(await b.clients.get(OLD)).sections.block).toHaveLength(1);
    const bad = await b.clients.get('nope');
    expect(!bad.ok && bad.error.fields).toEqual({ mac: 'bad-value' });
    const missing = await b.clients.get('02:00:00:00:00:09');
    expect(!missing.ok && missing.error.kind).toBe('not-found');
  });
});

describe('clients.rename', () => {
  it('takes effect at once, and clearing falls back to the static lease name', async () => {
    expect(unwrap(await b.clients.rename(IPAD, 'Tablet')).name).toBe('Tablet');
    expect(byName(await list(), 'Tablet').mac).toBe(IPAD);
    const cleared = unwrap(await b.clients.rename(IPAD, ''));
    expect(cleared.name).toBe('Kids-iPad');
    expect(cleared.custom_name).toBeUndefined();
    const r = await b.clients.rename(IPAD, 'x'.repeat(65));
    expect(!r.ok && r.error.fields).toEqual({ name: 'too-long' });
  });
});

describe('clients changes go through safe apply', () => {
  it('setFixedIp stages a labelled host, live after keep', async () => {
    const tv = '8C:79:F5:1A:22:41';
    const s = unwrap(await b.clients.setFixedIp(tv, '192.168.1.42'));
    expect(s.state).toBe('staged');
    const diff = unwrap(await b.apply.diff());
    expect(diff[0]).toMatchObject({ config: 'dhcp', op: 'add', section: 'orbo_8c79f51a2241' });
    expect(diff.every((c) => c.label === 'Fixed IP 192.168.1.42 for Living-room TV')).toBe(true);
    expect(byName(await list(), 'Living-room TV').fixed_ip).toBeUndefined();
    await applyKeep();
    expect(byName(await list(), 'Living-room TV').fixed_ip).toBe('192.168.1.42');
    unwrap(await b.clients.setFixedIp(tv, null));
    await applyKeep();
    expect(byName(await list(), 'Living-room TV').fixed_ip).toBeUndefined();
  });

  it('setFixedIp validates like the router', async () => {
    const fields = async (ip: string) => {
      const r = await b.clients.setFixedIp(IPAD, ip);
      return !r.ok && r.error.fields;
    };
    expect(await fields('192.168.1')).toEqual({ ip: 'bad-value' });
    expect(await fields('10.1.1.1')).toEqual({ ip: 'out-of-range' });
    expect(await fields('192.168.30.50')).toEqual({ ip: 'out-of-range' });
    expect(await fields('192.168.1.1')).toEqual({ ip: 'not-allowed' });
    expect(await fields('192.168.1.10')).toEqual({ ip: 'exists' });
    expect(await fields('192.168.1.23')).toEqual({ ip: 'in-use' });
  });

  it('block and unblock', async () => {
    unwrap(await b.clients.block(IPAD));
    await applyKeep();
    expect(byName(await list(), 'Kids iPad').blocked).toBe(true);
    const again = await b.clients.block(IPAD);
    expect(!again.ok && again.error.fields).toEqual({ mac: 'exists' });
    unwrap(await b.clients.unblock(IPAD));
    unwrap(await b.clients.unblock(OLD));
    await applyKeep();
    const l = await list();
    expect(byName(l, 'Kids iPad').blocked).toBe(false);
    expect(byName(l, 'Old tablet').blocked).toBe(false);
  });

  it('setLimits stages an nftables include named after its values', async () => {
    unwrap(await b.clients.setLimits(IPAD, { down: 20_000, up: 5_000 }));
    const diff = unwrap(await b.apply.diff());
    expect(diff.find((c) => c.option === 'path')?.value).toBe(
      '/etc/orbo/limits/3c22fb9011ae-c0a80139-20000-5000.nft',
    );
    expect(diff[0]!.label).toBe('Speed limit for Kids iPad: 20 Mbps down, 5 Mbps up');
    await applyKeep();
    expect(byName(await list(), 'Kids iPad').limits).toEqual({ down: 20_000, up: 5_000 });
    const bad = await b.clients.setLimits(IPAD, { down: -5 });
    expect(!bad.ok && bad.error.fields).toEqual({ down: 'out-of-range' });
    unwrap(await b.clients.setLimits(IPAD, {}));
    await applyKeep();
    expect(byName(await list(), 'Kids iPad').limits).toBeUndefined();
  });

  it('conflicts while a change set waits for confirmation', async () => {
    unwrap(await b.clients.block(IPAD));
    unwrap(await b.apply.apply(30));
    const r = await b.clients.unblock(OLD);
    expect(!r.ok && r.error.kind).toBe('conflict');
  });
});

describe('clients.wake', () => {
  it('targets the broadcast address of the device network', async () => {
    expect(unwrap(await b.clients.wake('00:11:32:8E:4F:02'))).toEqual({
      sent: true,
      mac: '00:11:32:8E:4F:02',
      network: 'lan',
      address: '192.168.1.255',
      port: 9,
    });
    expect(unwrap(await b.clients.wake('EC:B5:FA:0C:44:91')).address).toBe('192.168.30.255');
  });
});
