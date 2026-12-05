import { describe, expect, it } from 'vitest';
import type { UciConfig } from '$api';
import { initialConfigs } from '../../mock/fixtures/uci';
import {
  browserZone,
  cellState,
  flows,
  inSubnet,
  matrix,
  policyRisk,
  readRules,
  readZones,
  subnetOf,
  type Configs,
} from './model';
import { forwardingOps, matrixOps, pairKey, policyOps } from './ops';
import { uciText } from '$lib/uci-text';

const demo = (): Configs => initialConfigs();

function fw(defs: [type: string, name: string, values: Record<string, string | string[]>][]): UciConfig {
  return Object.fromEntries(
    defs.map(([type, name, values], i) => [
      name,
      { '.anonymous': name.startsWith('cfg'), '.type': type, '.name': name, '.index': i, ...values },
    ]),
  );
}

describe('zones', () => {
  it('maps the demo zones to Internet, Home, Guest and Smart home', () => {
    const z = readZones(demo());
    expect(z.map((x) => [x.name, x.label, x.role, x.internet])).toEqual([
      ['wan', 'Internet', 'wan', true],
      ['lan', 'Home', 'lan', false],
      ['guest', 'Guest', 'guest', false],
      ['iot', 'Smart home', 'iot', false],
      ['vpn', 'VPN', 'off', false],
      ['vpnc', 'VPN client', 'off', true],
    ]);
    expect(z.find((x) => x.name === 'lan')).toMatchObject({
      subnets: ['192.168.1.0/24'],
      input: 'ACCEPT',
      forward: 'ACCEPT',
    });
    expect(z.find((x) => x.name === 'guest')).toMatchObject({ input: 'REJECT', forward: 'REJECT' });
  });

  it("reads Orbo's orbo_ zone sections by name and inherits the defaults' policies", () => {
    const z = readZones({
      firewall: fw([
        ['defaults', 'cfg01', { input: 'DROP', forward: 'REJECT' }],
        ['zone', 'cfg02', { name: 'lan', network: ['lan'], input: 'ACCEPT' }],
        ['zone', 'orbo_iot', { name: 'iot', network: ['iot'], input: 'reject' }],
        ['zone', 'cfg03', { name: 'vpn', network: 'wg0', masq: '1' }],
        ['zone', 'cfg04', { name: 'old', enabled: '0' }],
      ]),
      network: fw([['interface', 'iot', { ipaddr: '192.168.30.1', netmask: '255.255.255.0' }]]),
    });
    expect(z.map((x) => [x.name, x.section, x.label, x.internet])).toEqual([
      ['lan', 'cfg02', 'Home', false],
      ['iot', 'orbo_iot', 'Smart home', false],
      ['vpn', 'cfg03', 'VPN', true],
    ]);
    expect(z[1]).toMatchObject({ input: 'REJECT', forward: 'REJECT', subnets: ['192.168.30.0/24'] });
    expect(z[0]!.forward).toBe('REJECT');
  });

  it('computes subnets', () => {
    expect(subnetOf({ '.anonymous': false, '.type': 'interface', '.name': 'x', ipaddr: '10.1.2.3/16' })).toBe(
      '10.1.0.0/16',
    );
    expect(inSubnet('192.168.40.12', '192.168.40.0/24')).toBe(true);
    expect(inSubnet('192.168.41.12', '192.168.40.0/24')).toBe(false);
    expect(inSubnet('orbo.lan', '192.168.40.0/24')).toBe(false);
  });
});

describe('matrix and reachability', () => {
  it('matches the board', () => {
    const c = demo();
    const z = readZones(c);
    const m = matrix(c, z);
    // vpn (#54): the demo's VPN server and VPN client zones come after the board's four.
    expect(m.rows.map((r) => r.name)).toEqual(['lan', 'guest', 'iot', 'vpn', 'wan', 'vpnc']);
    expect(m.cols.map((r) => r.name)).toEqual(['wan', 'vpnc', 'lan', 'guest', 'iot', 'vpn']);
    const s = (a: string, b: string) => cellState(m.get(a, b));
    expect([s('lan', 'wan'), s('lan', 'guest'), s('lan', 'iot')]).toEqual(['allowed', 'blocked', 'allowed']);
    expect([s('guest', 'wan'), s('guest', 'lan'), s('iot', 'lan')]).toEqual([
      'allowed',
      'blocked',
      'blocked',
    ]);
    // Two enabled port forwards (the third is off) go to Home.
    expect(m.get('wan', 'lan')).toMatchObject({ forwards: 2, allowed: false });
    expect([s('wan', 'lan'), s('wan', 'guest')]).toEqual(['forwards', 'blocked']);
  });

  it('says it in plain words', () => {
    const c = demo();
    const f = flows(c, readZones(c));
    expect(f.map((x) => `${x.verdict} ${x.why}`)).toEqual([
      'Home → Internet: allowed. Your devices can browse freely. 3 custom rules block some traffic.',
      'Home → Smart home: allowed. You can control your smart devices.',
      'Guest → Home: blocked. Visitors get internet only.',
      'Smart home → Home: blocked. Gadgets cannot see your computers.',
      'VPN → Home: allowed. Your devices on the VPN reach home as if they were here.',
      'Internet → Home: blocked. Only your 2 port forwards get in.',
    ]);
    expect(f.map((x) => x.tone)).toEqual(['success', 'success', 'success', 'success', 'success', 'success']);
  });

  it('flags an open path from the internet and a wildcard forwarding', () => {
    const c: Configs = {
      firewall: fw([
        ['zone', 'cfg01', { name: 'lan', network: 'lan' }],
        ['zone', 'cfg02', { name: 'wan', network: 'wan' }],
        ['forwarding', 'cfg03', { src: 'wan', dest: 'lan' }],
        ['forwarding', 'cfg04', { src: 'lan', dest: '*' }],
      ]),
    };
    const z = readZones(c);
    const m = matrix(c, z);
    expect(m.get('lan', 'wan')).toMatchObject({ allowed: true, locked: true });
    const inbound = flows(c, z).find((x) => x.from.name === 'wan')!;
    expect([inbound.why, inbound.tone]).toEqual(['Anything on the internet can reach Home.', 'danger']);
  });
});

describe('lockout', () => {
  it('finds the zone of the browser from the URL', () => {
    const z = readZones(demo());
    expect(browserZone(z, '192.168.40.1')?.name).toBe('guest');
    expect(browserZone(z, 'orbo.lan')?.name).toBe('lan');
  });

  it('warns before blocking router access from the zone the browser is in, or opening the router', () => {
    const z = readZones(demo());
    const lan = z.find((x) => x.name === 'lan')!;
    const wan = z.find((x) => x.name === 'wan')!;
    expect(policyRisk(lan, 'REJECT', lan)).toBe('lockout');
    expect(policyRisk(lan, 'DROP', lan)).toBe('lockout');
    expect(policyRisk(lan, 'ACCEPT', lan)).toBeNull();
    expect(
      policyRisk(
        lan,
        'REJECT',
        z.find((x) => x.name === 'guest'),
      ),
    ).toBeNull();
    expect(policyRisk(wan, 'ACCEPT', lan)).toBe('exposed');
  });
});

describe('rules', () => {
  it('lists the rules read-only with plain summaries', () => {
    const c = demo();
    const r = readRules(c, readZones(c));
    expect(r.find((x) => x.name === 'Allow-Ping')).toMatchObject({ origin: 'builtin', action: 'allow' });
    expect(r.find((x) => x.name === 'Guest-DNS-DHCP')).toMatchObject({
      origin: 'custom',
      summary: 'Guest → Router · TCP/UDP port 53 67',
    });
    expect(r.find((x) => x.name === 'Kids school nights')).toMatchObject({
      action: 'block',
      summary: 'Home → Internet · on a schedule · 2 devices',
    });
    expect(r.filter((x) => x.origin === 'custom')).toHaveLength(5);
  });

  it('prints sections as /etc/config text', () => {
    const c = demo();
    const lan = Object.values(c.firewall!).find((x) => x['.type'] === 'zone' && x.name === 'lan');
    expect(uciText([lan, undefined])).toBe(
      "config zone\n\toption name 'lan'\n\tlist network 'lan'\n\toption input 'ACCEPT'\n\toption output 'ACCEPT'\n\toption forward 'ACCEPT'",
    );
  });
});

describe('ops', () => {
  it('adds an orbo_ forwarding, re-enables a disabled one, deletes exact ones', () => {
    const c: Configs = {
      firewall: fw([
        ['forwarding', 'cfg01', { src: 'lan', dest: 'wan' }],
        ['forwarding', 'cfg02', { src: 'guest', dest: 'lan', enabled: '0' }],
      ]),
    };
    expect(forwardingOps(c, 'lan', 'wan', true)).toEqual([]);
    expect(forwardingOps(c, 'lan', 'wan', false)).toEqual([
      { op: 'delete', config: 'firewall', section: 'cfg01' },
    ]);
    expect(forwardingOps(c, 'guest', 'lan', true)).toEqual([
      { op: 'delete', config: 'firewall', section: 'cfg02', options: ['enabled'] },
    ]);
    expect(forwardingOps(c, 'iot', 'lan', true)).toEqual([
      {
        op: 'add',
        config: 'firewall',
        type: 'forwarding',
        name: 'orbo_fwd_iot_lan',
        values: { src: 'iot', dest: 'lan' },
      },
    ]);
    expect(forwardingOps(c, 'iot', 'lan', false)).toEqual([]);
    expect(matrixOps(c, { [pairKey('lan', 'wan')]: false, [pairKey('guest', 'lan')]: false })).toHaveLength(
      1,
    );
  });

  it('sets only the changed policies on the zone section', () => {
    const lan = readZones(demo()).find((x) => x.name === 'lan')!;
    expect(policyOps(lan, { input: 'ACCEPT', forward: 'ACCEPT' })).toEqual([]);
    expect(policyOps(lan, { input: 'REJECT', forward: 'ACCEPT' })).toEqual([
      { op: 'set', config: 'firewall', section: lan.section, values: { input: 'REJECT' } },
    ]);
  });
});

/* ── one Internet zone (#293) ─────────────────────────────────────────── */

describe('one Internet zone in router mode (#293)', () => {
  /** A router with a wired uplink and a Wi-Fi uplink as backup (wan.uc wwan_ops: zone orbo_wwan, NAT). */
  const routed = (): Configs => ({
    firewall: fw([
      ['defaults', 'cfg01', { input: 'REJECT', output: 'ACCEPT', forward: 'REJECT' }],
      [
        'zone',
        'cfg02',
        { name: 'lan', network: ['lan'], input: 'ACCEPT', output: 'ACCEPT', forward: 'ACCEPT' },
      ],
      [
        'zone',
        'cfg03',
        { name: 'wan', network: ['wan', 'wan6'], input: 'REJECT', forward: 'REJECT', masq: '1' },
      ],
      ['forwarding', 'cfg04', { src: 'lan', dest: 'wan' }],
      [
        'zone',
        'orbo_wwan',
        { name: 'wwan', network: ['wwan'], input: 'REJECT', forward: 'REJECT', masq: '1' },
      ],
      ['forwarding', 'orbo_lan_wwan', { src: 'lan', dest: 'wwan' }],
      ['rule', 'cfg05', { name: 'Allow-Ping', src: 'wan', proto: 'icmp', target: 'ACCEPT' }],
      [
        'rule',
        'cfg06',
        { name: 'Allow-SSH-wwan', src: 'wwan', dest_port: '22', proto: 'tcp', target: 'ACCEPT' },
      ],
      [
        'redirect',
        'cfg07',
        { name: 'NAS', src: 'wwan', src_dport: '443', dest_ip: '192.168.1.10', target: 'DNAT' },
      ],
    ]),
    network: fw([
      ['interface', 'lan', { proto: 'static', ipaddr: '192.168.1.1/24' }],
      ['interface', 'wan', { proto: 'dhcp' }],
      ['interface', 'wwan', { proto: 'dhcp' }],
    ]),
    wireless: fw([['wifi-iface', 'wwan', { mode: 'sta', network: 'wwan', ssid: 'Livebox-1234' }]]),
  });
  /** Bridge mode (#232, wan.uc bridge_ops): relayd, the wwan zone open both ways, no NAT. */
  const bridged = (): Configs => {
    const c = routed();
    c.network!.relay = {
      '.anonymous': false,
      '.type': 'interface',
      '.name': 'relay',
      proto: 'relay',
      network: ['lan', 'wwan'],
    };
    c.network!.wan = { ...c.network!.wan!, disabled: '1' };
    c.firewall!.orbo_wwan = { ...c.firewall!.orbo_wwan!, input: 'ACCEPT', forward: 'ACCEPT', masq: '' };
    c.firewall!.orbo_wwan_lan = {
      '.anonymous': false,
      '.type': 'forwarding',
      '.name': 'orbo_wwan_lan',
      '.index': 20,
      src: 'wwan',
      dest: 'lan',
    };
    return c;
  };
  /** Repeater mode (#182): the Wi-Fi uplink is the only uplink, the wired one is disabled. */
  const repeater = (): Configs => {
    const c = routed();
    c.network!.wan = { ...c.network!.wan!, disabled: '1' };
    return c;
  };

  it('router mode: wan and wwan are one Internet zone with both uplinks', () => {
    const z = readZones(routed());
    expect(z.map((x) => [x.name, x.label, x.internet])).toEqual([
      ['wan', 'Internet', true],
      ['lan', 'Home', false],
    ]);
    expect(z[0]).toMatchObject({
      section: 'cfg03',
      networks: ['wan', 'wan6', 'wwan'],
      input: 'REJECT',
      forward: 'REJECT',
    });
    expect(z[0]!.members.map((m) => [m.name, m.section])).toEqual([
      ['wan', 'cfg03'],
      ['wwan', 'orbo_wwan'],
    ]);
  });

  it('bridge mode and repeater mode keep the zones apart, as before', () => {
    for (const c of [bridged(), repeater()]) {
      const z = readZones(c);
      expect(z.map((x) => [x.name, x.label])).toEqual([
        ['wan', 'Internet'],
        ['wwan', 'Wi-Fi uplink'],
        ['lan', 'Home'],
      ]);
      expect(z.every((x) => x.members.length === 1)).toBe(true);
    }
    // Bridge mode: the Wi-Fi uplink reaches Home (open both ways), the wired Internet does not.
    const c = bridged();
    const m = matrix(c, readZones(c));
    expect(m.get('wwan', 'lan').allowed).toBe(true);
    expect(m.get('wan', 'lan').allowed).toBe(false);
  });

  it('back to router mode merges them again', () => {
    const c = bridged();
    delete c.network!.relay;
    c.network!.wan = { ...c.network!.wan!, disabled: '' };
    expect(readZones(c).map((x) => x.name)).toEqual(['wan', 'lan']);
  });

  it('a single uplink zone (wan with wan2) is unchanged', () => {
    const z = readZones(demo());
    expect(z.filter((x) => x.members.length > 1)).toEqual([]);
  });

  it('the matrix, rules and port forwards count every member once', () => {
    const c = routed();
    const z = readZones(c);
    const m = matrix(c, z);
    expect(m.cols.map((x) => x.name)).toEqual(['wan', 'lan']);
    expect(m.get('lan', 'wan')).toMatchObject({ allowed: true, locked: false });
    expect(m.get('wan', 'lan')).toMatchObject({ allowed: false, forwards: 1 });
    expect(readRules(c, z).map((r) => r.summary.split(' · ')[0])).toEqual([
      'Internet → Router',
      'Internet → Router',
    ]);
  });

  it('an open member opens the Internet zone (Internet → Home allowed by wwan → lan)', () => {
    const c = routed();
    c.firewall!.x = {
      '.anonymous': false,
      '.type': 'forwarding',
      '.name': 'x',
      '.index': 30,
      src: 'wwan',
      dest: 'lan',
    };
    const z = readZones(c);
    expect(matrix(c, z).get('wan', 'lan').allowed).toBe(true);
    expect(flows(c, z).find((f) => f.from.name === 'wan' && f.to.name === 'lan')?.tone).toBe('danger');
  });

  it('zone rule edits go to every member pair', () => {
    const c = routed();
    const z = readZones(c);
    expect(matrixOps(c, { [pairKey('lan', 'wan')]: false }, z)).toEqual([
      { op: 'delete', config: 'firewall', section: 'cfg04' },
      { op: 'delete', config: 'firewall', section: 'orbo_lan_wwan' },
    ]);
    delete c.firewall!.orbo_lan_wwan;
    // Allowing again adds the missing member pair only.
    expect(matrixOps(c, { [pairKey('lan', 'wan')]: true }, readZones(c))).toEqual([
      {
        op: 'add',
        config: 'firewall',
        type: 'forwarding',
        name: 'orbo_fwd_lan_wwan',
        values: { src: 'lan', dest: 'wwan' },
      },
    ]);
  });

  it('a policy change is set on every member zone that differs, an unchanged one on none', () => {
    const c = routed();
    c.firewall!.orbo_wwan = { ...c.firewall!.orbo_wwan!, forward: 'DROP' };
    const wan = readZones(c)[0]!;
    expect(wan.forward).toBe('REJECT');
    expect(policyOps(wan, { input: 'REJECT', forward: 'REJECT' })).toEqual([]);
    expect(policyOps(wan, { input: 'DROP', forward: 'REJECT' })).toEqual([
      { op: 'set', config: 'firewall', section: 'cfg03', values: { input: 'DROP' } },
      { op: 'set', config: 'firewall', section: 'orbo_wwan', values: { input: 'DROP' } },
    ]);
    expect(policyOps(wan, { input: 'REJECT', forward: 'DROP' })).toEqual([
      { op: 'set', config: 'firewall', section: 'cfg03', values: { forward: 'DROP' } },
    ]);
  });
});
