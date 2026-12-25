import { describe, expect, it } from 'vitest';
import type { ChangeOp, UciConfig } from '$api';
import { initialConfigs } from '../../mock/fixtures';
import { freshAnonName, replay, stageOps } from '../../mock/uci';
import { howText, leaseLabel, netTitle } from './format';
import {
  addVlanOps,
  isShared,
  shareOps,
  advancedSections,
  devicesIn,
  domainOf,
  leaseErrors,
  leaseOps,
  networkErrors,
  networkOps,
  readLeases,
  readNetworks,
  readVlans,
  removeLeaseOps,
  removeVlanOps,
  ssidsOf,
  taggedOps,
  uciText,
  vlanDefaults,
  vlanErrors,
  type Configs,
} from './model';

const cfg = (): Configs => initialConfigs();
let n = 0;
function run(c: Configs, ops: ChangeOp[]): Configs {
  const base = c as Record<string, UciConfig>;
  const r = stageOps(base, ops, (config, type) => freshAnonName(base[config], type, n++));
  if (!r.ok) throw new Error(JSON.stringify(r.fields));
  return replay(base, [{ ops: r.ops }]) as Configs;
}

describe('reading the demo LAN', () => {
  it('lists Home, Smart home and Guests with their pools', () => {
    const nets = readNetworks(cfg());
    expect(nets.map((n) => [n.id, n.address, n.mask, n.vlan, n.start, n.end, n.leasetime])).toEqual([
      ['lan', '192.168.1.1', 24, 1, '192.168.1.100', '192.168.1.250', '12h'],
      ['iot', '192.168.30.1', 24, 30, '192.168.30.10', '192.168.30.99', '12h'],
      ['guest', '192.168.40.1', 24, 40, '192.168.40.100', '192.168.40.149', '2h'],
    ]);
    expect(nets.map(netTitle)).toEqual(['Home', 'Smart home', 'Guests']);
    expect(howText(nets[0]!)).toBe('DHCP .100–.250 · 12 h leases');
    expect(howText(nets[2]!)).toBe('VLAN 40 · DHCP .100–.149 · 2 h leases');
  });

  it('reads VLANs, SSIDs, fixed addresses and the domain', () => {
    const c = cfg();
    expect(readVlans(c).map((v) => [v.vid, v.untagged, v.tagged, v.network?.id])).toEqual([
      [1, ['lan2', 'lan3'], [], 'lan'],
      [30, ['lan4'], [], 'iot'],
      [40, ['lan5'], [], 'guest'],
    ]);
    expect(ssidsOf(c, 'lan')).toEqual(['Orbo-Home']);
    expect(ssidsOf(c, 'guest')).toEqual(['Orbo-Guest']);
    expect(readLeases(c).find((l) => l.name === 'nas')).toMatchObject({ ip: '192.168.1.10' });
    expect(domainOf(c)).toBe('home.lan');
    const home = readNetworks(c)[0]!;
    expect(
      devicesIn(home, [
        { macaddr: 'a', ipaddr: '192.168.1.20', expires: 1 },
        { macaddr: 'b', ipaddr: '10.0.0.2', expires: 1 },
      ]),
    ).toBe(1);
  });

  it('labels lease times in plain words', () => {
    expect(leaseLabel('12h')).toBe('12 h');
    expect(leaseLabel('7d')).toBe('1 week');
    expect(leaseLabel('1d')).toBe('1 day');
    expect(leaseLabel('45m')).toBe('45 min');
  });
});

describe('network settings', () => {
  const home = () => readNetworks(cfg())[0]!;
  const base = () => ({
    address: '192.168.1.1',
    mask: 24,
    dhcp: true,
    start: '192.168.1.100',
    end: '192.168.1.250',
    leasetime: '12h',
    domain: 'home.lan',
  });

  it('stages only what changes', () => {
    expect(networkOps(cfg(), home(), base())).toEqual([]);
    expect(networkOps(cfg(), home(), { ...base(), leasetime: '24h' })).toEqual([
      { op: 'set', config: 'dhcp', section: 'lan', values: { leasetime: '24h' } },
    ]);
  });

  it('moves the subnet, the pool and the domain', () => {
    const c = cfg();
    const ops = networkOps(c, home(), {
      ...base(),
      address: '10.0.0.1',
      start: '10.0.0.50',
      end: '10.0.0.99',
      domain: 'house.lan',
    });
    const after = run(c, ops);
    const n = readNetworks(after)[0]!;
    expect([n.address, n.start, n.end]).toEqual(['10.0.0.1', '10.0.0.50', '10.0.0.99']);
    expect(after.network?.lan?.ipaddr).toBe('10.0.0.1/24');
    expect(domainOf(after)).toBe('house.lan');
  });

  it('turns DHCP off with ignore', () => {
    const ops = networkOps(cfg(), home(), { ...base(), dhcp: false });
    expect(ops).toEqual([{ op: 'set', config: 'dhcp', section: 'lan', values: { ignore: '1' } }]);
  });

  it('checks addresses, ranges and overlaps', () => {
    const nets = readNetworks(cfg());
    expect(networkErrors('lan', base(), nets)).toEqual({});
    expect(networkErrors('lan', { ...base(), address: '192.168.30.1' }, nets).address?.code).toBe('overlap');
    expect(networkErrors('lan', { ...base(), start: '192.168.2.1' }, nets).start?.code).toBe(
      'outside-subnet',
    );
    expect(
      networkErrors('lan', { ...base(), start: '192.168.1.200', end: '192.168.1.100' }, nets).end?.code,
    ).toBe('before-start');
    expect(networkErrors('lan', { ...base(), start: '192.168.1.1' }, nets).start?.code).toBe('router-inside');
    expect(networkErrors('lan', { ...base(), domain: 'bad domain' }, nets).domain?.code).toBe('bad-value');
  });
});

describe('fixed addresses', () => {
  it('adds, changes and removes a lease', () => {
    const c = cfg();
    const nets = readNetworks(c);
    const v = { name: 'printer', mac: 'aa:bb:cc:dd:ee:ff', ip: '192.168.1.30' };
    expect(leaseErrors(v, nets, readLeases(c))).toEqual({});
    const added = run(c, leaseOps(c, v));
    const l = readLeases(added).find((x) => x.name === 'printer')!;
    expect(l.mac).toBe('AA:BB:CC:DD:EE:FF');
    const moved = run(added, leaseOps(added, { ...l, ip: '192.168.1.31' }));
    expect(readLeases(moved).find((x) => x.name === 'printer')?.ip).toBe('192.168.1.31');
    expect(readLeases(run(moved, removeLeaseOps(moved, l.section))).some((x) => x.name === 'printer')).toBe(
      false,
    );
  });

  it('refuses taken, foreign and malformed values', () => {
    const c = cfg();
    const nets = readNetworks(c);
    const others = readLeases(c);
    expect(
      leaseErrors({ name: 'x', mac: '00:11:32:8E:4F:02', ip: '192.168.1.40' }, nets, others).mac?.code,
    ).toBe('mac-taken');
    expect(
      leaseErrors({ name: 'x', mac: 'aa:bb:cc:dd:ee:01', ip: '192.168.1.10' }, nets, others).ip?.code,
    ).toBe('ip-taken');
    expect(leaseErrors({ name: 'x', mac: 'aa:bb:cc:dd:ee:01', ip: '10.9.9.9' }, nets, others).ip?.code).toBe(
      'no-network',
    );
    expect(
      leaseErrors({ name: 'x', mac: 'aa:bb:cc:dd:ee:01', ip: '192.168.1.1' }, nets, others).ip?.code,
    ).toBe('is-router');
    expect(leaseErrors({ name: 'a b', mac: 'nope', ip: '1' }, nets, others)).toMatchObject({
      name: { code: 'bad-name' },
      mac: { code: 'bad-mac' },
      ip: { code: 'bad-value' },
    });
  });
});

describe('VLANs', () => {
  it('suggests a free id and subnet', () => {
    const c = cfg();
    expect(vlanDefaults(c, readNetworks(c))).toMatchObject({ vid: 50, address: '192.168.50.1', mask: 24 });
  });

  it('adds a tagged VLAN with its network, pool and zone, then removes it', () => {
    const c = cfg();
    const nets = readNetworks(c);
    const v = { ...vlanDefaults(c, nets), name: 'Cameras', tagged: ['lan3'] };
    expect(vlanErrors(v, c, nets)).toEqual({});
    const after = run(c, addVlanOps(c, v));
    const n = readNetworks(after).find((x) => x.id === 'vlan50')!;
    expect(n).toMatchObject({ name: 'Cameras', vlan: 50, custom: true, dhcp: true, start: '192.168.50.100' });
    expect(readVlans(after).find((x) => x.vid === 50)).toMatchObject({ tagged: ['lan3'], untagged: [] });
    expect(after.firewall?.orbo_vlan50).toMatchObject({ name: 'vlan50', network: ['vlan50'] });
    expect(after.firewall?.orbo_vlan50_wan).toMatchObject({ src: 'vlan50', dest: 'wan' });
    expect(vlanErrors(v, after, readNetworks(after)).vid?.code).toBe('vid-taken');

    const gone = run(after, removeVlanOps(after, 50));
    expect(readNetworks(gone).some((x) => x.id === 'vlan50')).toBe(false);
    expect(gone.firewall?.orbo_vlan50).toBeUndefined();
    expect(readVlans(gone).map((x) => x.vid)).toEqual([1, 30, 40]);
  });

  it('turns VLAN filtering on for the first VLAN', () => {
    const c = cfg();
    for (const [k, s] of Object.entries(c.network!)) if (s['.type'] === 'bridge-vlan') delete c.network![k];
    c.network!.lan = { ...c.network!.lan!, device: 'br-lan' };
    const after = run(c, addVlanOps(c, { ...vlanDefaults(c, readNetworks(c)), name: 'Work', tagged: [] }));
    expect(after.network?.lan?.device).toBe('br-lan.1');
    expect(after.network?.orbo_vlan_lan?.ports).toEqual(['lan2:u*', 'lan3:u*', 'lan4:u*', 'lan5:u*']);
  });

  it('changes tagged ports and keeps the untagged ones', () => {
    const c = cfg();
    const guest = readVlans(c).find((v) => v.vid === 40)!;
    const after = run(c, taggedOps(c, guest, ['lan3']));
    expect(readVlans(after).find((v) => v.vid === 40)).toMatchObject({
      untagged: ['lan5'],
      tagged: ['lan3'],
    });
  });

  it('shares Guest and Smart home with access points and stops (#353)', () => {
    const c = cfg();
    const nets = readNetworks(c);
    expect(isShared(c, nets)).toBe(false);
    const on = run(c, shareOps(c, nets, true));
    const tagged = (x: typeof c) => readVlans(x).map((v) => [v.vid, v.untagged, v.tagged]);
    expect(tagged(on)).toEqual([
      [1, ['lan2', 'lan3'], []],
      [30, ['lan4'], ['lan2', 'lan3']],
      [40, ['lan5'], ['lan2', 'lan3']],
    ]);
    expect(isShared(on, readNetworks(on))).toBe(true);
    expect(shareOps(on, readNetworks(on), true)).toEqual([]);
    const off = run(on, shareOps(on, readNetworks(on), false));
    expect(tagged(off)).toEqual(tagged(c));
  });

  it('moves a Wi-Fi only Guest network to its VLAN when VLANs were off (#353)', () => {
    const c = cfg();
    for (const [k, s] of Object.entries(c.network!)) if (s['.type'] === 'bridge-vlan') delete c.network![k];
    delete c.network!.iot;
    c.network!.lan = { ...c.network!.lan!, device: 'br-lan' };
    c.network!.guest = { ...c.network!.guest!, device: 'br-guest' };
    c.network!.orbo_br_guest = {
      '.type': 'device',
      '.name': 'orbo_br_guest',
      '.anonymous': false,
      '.index': 90,
      name: 'br-guest',
      type: 'bridge',
      bridge_empty: '1',
    };
    const address = c.network!.guest.ipaddr;
    const on = run(c, shareOps(c, readNetworks(c), true));
    expect(on.network!.lan!.device).toBe('br-lan.1');
    expect(on.network!.guest).toMatchObject({ device: 'br-lan.40', ipaddr: address, proto: 'static' });
    expect(on.network!.orbo_br_guest).toBeUndefined();
    expect(on.network!.orbo_vlan_guest!.ports).toEqual(['lan2:t', 'lan3:t', 'lan4:t', 'lan5:t']);
    expect(isShared(on, readNetworks(on))).toBe(true);

    // Over the mesh link too (#367): its bridge stays, with the VLAN as a port.
    c.network!.orbo_br_guest = { ...c.network!.orbo_br_guest!, ports: ['orbo_vx_guest'] };
    const both = run(c, shareOps(c, readNetworks(c), true));
    expect(both.network!.guest!.device).toBe('br-guest');
    expect(both.network!.orbo_br_guest!.ports).toEqual(['br-lan.40', 'orbo_vx_guest']);
    expect(isShared(both, readNetworks(both))).toBe(true);
    expect(shareOps(both, readNetworks(both), true)).toEqual([]);
  });

  it('checks the id and the name', () => {
    const c = cfg();
    const nets = readNetworks(c);
    const v = vlanDefaults(c, nets);
    expect(vlanErrors({ ...v, vid: 1, name: '' }, c, nets)).toMatchObject({
      vid: { code: 'vid-range' },
      name: { code: 'required' },
    });
    expect(vlanErrors({ ...v, vid: 30, name: 'x' }, c, nets).vid?.code).toBe('vid-taken');
  });
});

it('shows the bridge, VLANs, networks and pools under Advanced details', () => {
  const a = advancedSections(cfg());
  const net = uciText(a.network);
  expect(net).toContain("option name 'br-lan'");
  expect(net).toContain("list ports 'lan4:u*'");
  expect(net).not.toContain("config interface 'wan'");
  const dhcp = uciText(a.dhcp);
  expect(dhcp).toContain("option domain 'home.lan'");
  expect(dhcp).not.toContain('cachesize');
  expect(dhcp).toContain("option ip '192.168.1.10'");
});
