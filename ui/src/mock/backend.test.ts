import { beforeEach, describe, expect, it, vi } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, INSTALL_MS, STORAGE_KEY, WRONG_PASSWORD, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { CLIENTS, WIFI_PASSWORD } from './fixtures';

function memoryStorage() {
  const m = new Map<string, string>();
  return {
    getItem: (k: string) => m.get(k) ?? null,
    setItem: (k: string, v: string) => void m.set(k, v),
    removeItem: (k: string) => void m.delete(k),
    map: m,
  };
}

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
});

const login = async () => unwrap(await b.session.login('root', 'anything'));

describe('session', () => {
  it('logs in root with any non-empty password except the wrong one', async () => {
    for (const [u, p] of [
      ['root', ''],
      ['root', WRONG_PASSWORD],
      ['admin', 'x'],
    ]) {
      const r = await b.session.login(u!, p!);
      expect(!r.ok && r.error.kind).toBe('permission-denied');
    }
    const s = await login();
    expect(s.ubus_rpc_session).toMatch(/^[0-9a-f]{32}$/);
    expect(s).toMatchObject({ timeout: 1800, data: { username: 'root' } });
    expect(unwrap(await b.session.resume())).toBe(true);
  });

  it('refuses calls without a session', async () => {
    const r = await b.system.board();
    expect(!r.ok && r.error.kind).toBe('permission-denied');
    expect(unwrap(await b.session.resume())).toBe(false);
  });

  it('expires after 30 idle minutes and tells the app once', async () => {
    const onExpired = vi.fn();
    b.session.onExpired(onExpired);
    await login();
    clock.advance(29 * 60_000);
    unwrap(await b.system.info()); // refreshes the idle timer
    clock.advance(29 * 60_000);
    unwrap(await b.system.info());
    clock.advance(31 * 60_000);
    const r = await b.system.info();
    expect(!r.ok && r.error.kind).toBe('session-expired');
    expect(onExpired).toHaveBeenCalledTimes(1);
    const again = await b.system.info();
    expect(!again.ok && again.error.kind).toBe('permission-denied');
  });

  it('honours a longer idle timeout ("Keep me signed in")', async () => {
    const s = unwrap(await b.session.login('root', 'anything', { timeout: 43200 }));
    expect(s.timeout).toBe(43200);
    clock.advance(11 * 3600_000);
    unwrap(await b.system.info());
    clock.advance(11 * 3600_000);
    unwrap(await b.system.info());
    clock.advance(13 * 3600_000);
    const r = await b.system.info();
    expect(!r.ok && r.error.kind).toBe('session-expired');
  });

  it('expireSession simulates expiry', async () => {
    const onExpired = vi.fn();
    b.session.onExpired(onExpired);
    await login();
    b.demo.expireSession();
    const r = await b.uci.get('network');
    expect(!r.ok && r.error.kind).toBe('session-expired');
    expect(onExpired).toHaveBeenCalledOnce();
  });

  it('logout ends the session', async () => {
    await login();
    unwrap(await b.session.logout());
    expect(unwrap(await b.session.resume())).toBe(false);
  });
});

describe('persistence', () => {
  it('keeps session, staged changes and apply state across a reload', async () => {
    const storage = memoryStorage();
    const first = createMockBackend({ clock, storage });
    unwrap(await first.session.login('root', 'x'));
    unwrap(
      await first.apply.stage([
        { op: 'set', config: 'system', section: hostSection(), values: { hostname: 'den' } },
      ]),
    );
    unwrap(await first.apply.apply());
    clock.advance(10_000);

    const second = createMockBackend({ clock, storage });
    expect(unwrap(await second.session.resume())).toBe(true);
    expect(unwrap(await second.apply.status())).toMatchObject({ state: 'confirming', seconds_left: 50 });
    expect(unwrap(await second.system.board()).hostname).toBe('den');
    clock.advance(50_000);
    expect(unwrap(await second.system.board()).hostname).toBe('orbo-home');
  });

  it('resetDemo restores fixtures and signs out', async () => {
    const storage = memoryStorage();
    const m = createMockBackend({ clock, storage });
    unwrap(await m.session.login('root', 'x'));
    unwrap(
      await m.apply.stage([{ op: 'set', config: 'wireless', section: 'home_5g', values: { ssid: 'Other' } }]),
    );
    m.demo.reset();
    expect(unwrap(await m.session.resume())).toBe(false);
    unwrap(await m.session.login('root', 'x'));
    expect(unwrap(await m.uci.section('wireless', 'home_5g')).ssid).toBe('Orbo-Home');
    expect(JSON.parse(storage.map.get(STORAGE_KEY)!).apply.phase).toBe('idle');
  });

  it('survives broken or blocked storage', async () => {
    const throwing = {
      getItem: () => {
        throw new Error('blocked');
      },
      setItem: () => {
        throw new Error('blocked');
      },
      removeItem: () => {},
    };
    const m = createMockBackend({ clock, storage: throwing });
    unwrap(await m.session.login('root', 'x'));
    const garbage = memoryStorage();
    garbage.setItem(STORAGE_KEY, '{not json');
    const g = createMockBackend({ clock, storage: garbage });
    expect(unwrap(await g.session.resume())).toBe(false);
  });
});

function hostSection() {
  // The system section is anonymous; its name is stable for a given fixture.
  return Object.keys(createMockBackend({ clock: manualClock() }).demo.state().committed.system!)[0]!;
}

describe('fixtures', () => {
  beforeEach(login);

  it('is the demo home of the boards', async () => {
    const board = unwrap(await b.system.board());
    expect(board).toMatchObject({
      hostname: 'orbo-home',
      model: 'Orbo Demo AX3000',
      release: { version: '25.12.0' },
    });
    const online = CLIENTS.filter((c) => c.link.kind !== 'offline');
    expect(CLIENTS).toHaveLength(25);
    expect(online).toHaveLength(24);
    expect(online.filter((c) => c.link.kind === 'wifi')).toHaveLength(19);
    expect(online.filter((c) => c.link.kind === 'wired')).toHaveLength(5);
    const net = (n: string) => CLIENTS.filter((c) => c.network === n).length;
    expect([net('lan'), net('guest'), net('iot')]).toEqual([15, 4, 6]);
  });

  it('has dual WAN with Fiber and Cable up', async () => {
    const ifs = unwrap(await b.network.interfaces());
    const wan = ifs.find((i) => i.interface === 'wan')!;
    const wan2 = ifs.find((i) => i.interface === 'wan2')!;
    expect(wan).toMatchObject({
      up: true,
      proto: 'dhcp',
      device: 'wan',
      'ipv4-address': [{ address: '84.12.53.201' }],
    });
    expect(wan2).toMatchObject({ up: true, device: 'lan1', 'ipv4-address': [{ address: '78.40.11.9' }] });
    expect(ifs.find((i) => i.interface === 'lan')!['ipv4-address']).toEqual([
      { address: '192.168.1.1', mask: 24 },
    ]);
    expect(Object.keys(unwrap(await b.uci.get('mwan3')))).toContain('failover');
  });

  it('has 6 ports, port 6 empty', async () => {
    const d = unwrap(await b.network.devices());
    expect(['wan', 'lan1', 'lan2', 'lan3', 'lan4', 'lan5'].map((n) => d[n]!.carrier)).toEqual([
      true,
      true,
      true,
      true,
      true,
      false,
    ]);
    expect(d.lan2!.speed).toBe('2500F');
  });

  it('has 3 Wi-Fi networks on 3 radios, every Wi-Fi device on them', async () => {
    const w = unwrap(await b.wireless.status());
    const aps = Object.values(w).flatMap((r) => r.interfaces.filter((i) => i.config.mode === 'ap'));
    expect([...new Set(aps.map((i) => i.config.ssid))]).toEqual(['Orbo-Home', 'Orbo-Guest', 'Orbo-IoT']);
    expect(aps.find((i) => i.section === 'home_5g')!.config.key).toBe(WIFI_PASSWORD);
    const main = (
      await Promise.all(aps.map(async (i) => unwrap(await b.wireless.stations(i.ifname!)).length))
    ).reduce((a, n) => a + n, 0);
    expect(main).toBe(19);
    expect(unwrap(await b.wireless.info('phy1-ap0'))).toMatchObject({
      ssid: 'Orbo-Home',
      channel: 44,
      frequency: 5220,
    });
    const [scan] = unwrap(await b.wifi.scan('radio1'));
    expect(scan!.results.filter((s) => s.channel === 44)).toHaveLength(1);
    expect((await b.wireless.info('phy9-ap0')).ok).toBe(false);
  });

  it('has leases and hints for the clients', async () => {
    const { dhcp_leases } = unwrap(await b.hosts.leases());
    expect(dhcp_leases).toHaveLength(24);
    expect(dhcp_leases.find((l) => l.hostname === 'Kids-iPad')).toMatchObject({ ipaddr: '192.168.1.57' });
    const hints = unwrap(await b.hosts.hints());
    expect(hints['3C:22:FB:90:11:AE']).toMatchObject({ name: 'Kids-iPad', ipaddrs: ['192.168.1.57'] });
  });

  it('lists every feature installed except nlbwmon, ddns, openvpn, reflector, banip, dlna, extroot, ubi, terminal, email, map, dslite, relayd, mesh, vxlan, backups and mqtt, and installs it', async () => {
    const f = unwrap(await b.features.list());
    expect(f.filter((x) => !x.installed).map((x) => x.id)).toEqual([
      'nlbwmon',
      'ddns',
      'openvpn',
      'reflector', // casting and printers (#362)
      'banip', // banip (#364)
      'dlna', // storage (#77)
      'extroot', // install space (#251)
      'ubi',
      'terminal', // terminal (#202)
      'email', // notifications (#253)
      'map', // Free (#425)
      'dslite',
      'relayd', // bridge mode (#232)
      'mesh', // mesh (#250)
      'vxlan', // mesh networks (#367)
      'backup-crypt', // backups (#255)
      'backup-smb',
      'backup-sftp',
      'mqtt', // home assistant (#258)
      'mqtt_tls',
    ]);
    const job = unwrap(await b.features.install('nlbwmon'));
    expect(job.state).toBe('running');
    clock.advance(INSTALL_MS / 2);
    expect(unwrap(await b.features.job(job.id)).progress).toBe(0.5);
    clock.advance(INSTALL_MS);
    const done = unwrap(await b.features.job(job.id));
    expect(done.state).toBe('done');
    expect(done.log.at(-1)).toMatch(/^OK:/);
    expect(
      unwrap(await b.features.list())
        .filter((x) => !x.installed)
        .map((x) => x.id),
    ).toEqual([
      'ddns',
      'openvpn',
      'reflector',
      'banip',
      'dlna',
      'extroot',
      'ubi',
      'terminal',
      'email',
      'map',
      'dslite',
      'relayd',
      'mesh',
      'vxlan',
      'backup-crypt',
      'backup-smb',
      'backup-sftp',
      'mqtt',
      'mqtt_tls',
    ]); // storage (#77), install space (#251), terminal (#202), notifications (#253), bridge mode (#232), mesh (#250), backups (#255), home assistant (#258)
  });

  // internet (#42)
  it('brings the ddns config along when ddns-scripts is installed', async () => {
    expect((await b.uci.get('ddns')).ok).toBe(false);
    const job = unwrap(await b.features.install('ddns'));
    clock.advance(INSTALL_MS);
    expect(unwrap(await b.features.job(job.id)).state).toBe('done');
    expect(unwrap(await b.uci.get('ddns')).myddns_ipv4).toMatchObject({ '.type': 'service' });
  });
});

describe('live counters', () => {
  beforeEach(login);

  it('grow over time and are deterministic for a seed', async () => {
    const d0 = unwrap(await b.network.devices()).wan!.statistics!;
    const s0 = unwrap(await b.wireless.stations('phy1-ap0'));
    clock.advance(5000);
    const d1 = unwrap(await b.network.devices()).wan!.statistics!;
    const s1 = unwrap(await b.wireless.stations('phy1-ap0'));
    expect(d1.rx_bytes).toBeGreaterThan(d0.rx_bytes);
    expect(d1.tx_bytes).toBeGreaterThan(d0.tx_bytes);
    // ~312 Mbps down at the dashboard's "now", give or take the wobble.
    const mbit = ((d1.rx_bytes - d0.rx_bytes) * 8) / 5 / 1e6;
    expect(mbit).toBeGreaterThan(150);
    expect(mbit).toBeLessThan(600);
    expect(s1[0]!.tx.bytes!).toBeGreaterThan(s0[0]!.tx.bytes!);

    const twin = createMockBackend({ clock: manualClock(clock.now() - 5000) });
    unwrap(await twin.session.login('root', 'x'));
    twin.demo.fastForward(5);
    // Same seed and same time since start → same numbers.
    const t1 = unwrap(await twin.network.devices()).wan!.statistics!;
    expect(t1.rx_bytes).toBe(d1.rx_bytes);
  });

  it('a different seed gives different numbers', async () => {
    const other = createMockBackend({ clock, seed: 1 });
    unwrap(await other.session.login('root', 'x'));
    clock.advance(30_000);
    const a = unwrap(await b.network.devices()).wan!.statistics!.rx_bytes;
    const c = unwrap(await other.network.devices()).wan!.statistics!.rx_bytes;
    expect(a).not.toBe(c);
  });

  it('uptime moves with the clock and a reboot resets it', async () => {
    const u0 = unwrap(await b.system.info()).uptime;
    expect(u0).toBeGreaterThan(12 * 86_400);
    clock.advance(10_000);
    expect(unwrap(await b.system.info()).uptime).toBe(u0 + 10);
    unwrap(await b.system.reboot());
    const down = await b.system.info();
    expect(!down.ok && down.error.kind).toBe('network');
    clock.advance(61_000);
    const after = await b.system.info();
    expect(!after.ok && after.error.kind).toBe('session-expired');
    await login();
    expect(unwrap(await b.system.info()).uptime).toBe(1);
  });

  it('turning a Wi-Fi network off drops its stations once applied', async () => {
    unwrap(
      await b.apply.stage([
        { op: 'set', config: 'wireless', section: 'guest_5g', values: { disabled: '1' } },
      ]),
    );
    expect(unwrap(await b.wireless.stations('phy1-ap1'))).toHaveLength(2);
    unwrap(await b.apply.apply());
    expect((await b.wireless.stations('phy1-ap1')).ok).toBe(false);
    const leases = unwrap(await b.hosts.leases()).dhcp_leases;
    expect(leases.some((l) => l.hostname === 'guest-laptop')).toBe(false);
  });
});
