import { describe, expect, it } from 'vitest';
import type { NetworkInterface, UciSection, UpnpStatus } from '$api';
import { initialConfigs } from '../../mock/fixtures/uci';
import type { Configs } from '../firewall/model';
import { addressKind, analyse, type Report, type Sources } from './model';

type V = Record<string, string | string[]>;
type S = [type: string, name: string, values: V];

const sections = (defs: S[]) =>
  Object.fromEntries(
    defs.map(([type, name, v], i) => [
      name,
      { '.type': type, '.name': name, '.anonymous': false, '.index': i, ...v } as UciSection,
    ]),
  );

const iface = (name: string, over: Partial<NetworkInterface> = {}): NetworkInterface => ({
  interface: name,
  up: true,
  pending: false,
  available: true,
  autostart: true,
  dynamic: false,
  proto: 'dhcp',
  l3_device: name.replace(/_?6$/, ''),
  'ipv4-address': [],
  'ipv6-address': [],
  route: [],
  'dns-server': [],
  ...over,
});
const v4 = (name: string, address: string, over = {}) =>
  iface(name, { 'ipv4-address': [{ address, mask: 24 }], ...over });

/** OpenWrt's default zones, no rule. */
const ZONES: S[] = [
  ['defaults', 'defaults', { input: 'REJECT', output: 'ACCEPT', forward: 'REJECT' }],
  ['zone', 'z_lan', { name: 'lan', network: ['lan'], input: 'ACCEPT', output: 'ACCEPT', forward: 'ACCEPT' }],
  [
    'zone',
    'z_wan',
    {
      name: 'wan',
      network: ['wan', 'wan6'],
      input: 'REJECT',
      output: 'ACCEPT',
      forward: 'REJECT',
      masq: '1',
    },
  ],
  ['forwarding', 'f1', { src: 'lan', dest: 'wan' }],
];
const NET: S[] = [
  ['interface', 'lan', { device: 'br-lan', proto: 'static', ipaddr: '192.168.1.1/24' }],
  ['interface', 'wan', { device: 'eth0', proto: 'dhcp' }],
  ['interface', 'wan6', { device: '@wan', proto: 'dhcpv6' }],
];
const NO_UPNP: UpnpStatus = { installed: false, enabled: false, running: false, mappings: [] };

function sources(fw: S[] = [], net: S[] = [], over: Partial<Sources> = {}): Sources {
  return {
    cfg: {
      firewall: sections([...ZONES, ...fw]),
      network: sections([...NET, ...net]),
      dhcp: sections([['host', 'h1', { name: 'nas', mac: '00:11:22:33:44:55', ip: '192.168.1.10' }]]),
    },
    ifaces: [v4('wan', '84.12.53.201')],
    exposure: { firewall: 'on', custom: [] },
    upnp: NO_UPNP,
    tailscale: { installed: false, enabled: false, running: false, state: 'stopped' } as Sources['tailscale'],
    leases: [{ ipaddr: '192.168.1.30', macaddr: 'AA:BB:CC:00:00:01', hostname: 'console', expires: 1 }],
    hints: {},
    ...over,
  };
}
const run = (...a: Parameters<typeof sources>) => analyse(sources(...a));
const one = (r: Report) => {
  expect(r.items.map((i) => i.title)).toHaveLength(1);
  return r.items[0]!;
};
const rule = (v: V, name = 'r'): S => ['rule', name, { name: 'Rule', src: 'wan', target: 'ACCEPT', ...v }];
const redirect = (v: V, name = 'p'): S => [
  'redirect',
  name,
  { name: 'Forward', src: 'wan', dest: 'lan', target: 'DNAT', ...v },
];

describe('the demo router', () => {
  const r = analyse({
    ...sources(),
    cfg: initialConfigs() as Configs,
    upnp: {
      installed: true,
      enabled: true,
      running: true,
      mappings: [{ proto: 'UDP', ext_port: 3074, ip: '192.168.1.38', port: 3074, description: 'Xbox' }],
    },
  });

  it('lists the forwards, UPnP and the VPN server', () => {
    expect(r.items.map((i) => [i.title, i.verdict])).toEqual([
      ['Devices may open ports by themselves (UPnP)', 'check'],
      ['Minecraft server', 'fine'],
      ['NAS photos', 'fine'],
      ['Home VPN server (WireGuard)', 'fine'],
      ['Xbox', 'fine'],
    ]);
    expect(r.items.find((i) => i.kind === 'vpn')).toMatchObject({ close: undefined, link: { path: '/vpn' } });
    expect(r.unknown).toEqual([]);
  });

  it("keeps OpenWrt's default rules apart, and what is turned off", () => {
    expect(r.normal.map((i) => i.title)).toEqual([
      'Allow-DHCP-Renew',
      'Allow-Ping',
      'Allow-IGMP',
      'Allow-DHCPv6',
      'Allow-ICMPv6-Input',
    ]);
    expect(r.off.map((o) => o.name)).toEqual(['Old camera']);
  });
});

describe('unknown sources', () => {
  it('nothing open and everything read: nothing unknown', () => {
    const r = run();
    expect(r).toMatchObject({ applies: true, firewallOff: false, items: [], unknown: [] });
  });

  it('names each source that could not be read', () => {
    const none = { ifaces: undefined, exposure: undefined, upnp: undefined, tailscale: undefined };
    expect(run([], [], none).unknown).toEqual(['firewall', 'upnp', 'tailscale', 'lines']);
    expect(run([], [], { exposure: { firewall: 'unknown', custom: [] } }).unknown).toEqual(['firewall']);
    const files = run([], [], { exposure: { firewall: 'on', custom: ['/etc/nftables.d/20-mine.nft'] } });
    expect(files.unknown).toEqual(['files']);
    expect(files.files).toEqual(['/etc/nftables.d/20-mine.nft']);
  });

  it('a missing firewall config is unknown, not empty', () => {
    const s = sources();
    delete s.cfg.firewall;
    expect(analyse(s).unknown).toContain('firewall');
  });

  it('a stopped firewall is said', () => {
    expect(run([], [], { exposure: { firewall: 'off', custom: [] } }).firewallOff).toBe(true);
  });

  it('says that IPv6 ports of UPnP are not listed, on a line with IPv6', () => {
    const upnp = { ...NO_UPNP, installed: true, running: true };
    const six = iface('wan6', { 'ipv6-address': [{ address: '2a01:e0a::1', mask: 64 }] });
    expect(one(run([], [], { upnp, ifaces: [six] })).why).toMatch(/cannot list/);
    expect(one(run([], [], { upnp })).why).not.toMatch(/cannot list/);
  });

  it('an unknown device is only claimed with a device list', () => {
    const fw = [redirect({ proto: 'tcp', src_dport: '443', dest_ip: '192.168.1.99' })];
    expect(one(run(fw)).verdict).toBe('check');
    expect(one(run(fw, [], { leases: undefined, hints: undefined })).verdict).toBe('fine');
  });
});

describe('uplink zones', () => {
  it('covers wan2 and the Wi-Fi uplink, in their own zones or by protocol', () => {
    const fw: S[] = [
      ['zone', 'z2', { name: 'cable', network: ['starlink'], input: 'REJECT' }],
      ['zone', 'z3', { name: 'wwan', network: ['wwan'], input: 'ACCEPT', masq: '1' }],
      rule({ src: 'cable', proto: 'tcp', dest_port: '22' }),
    ];
    const net: S[] = [
      ['interface', 'starlink', { proto: 'dhcp', device: 'eth2' }],
      ['interface', 'wwan', { proto: 'dhcp' }],
    ];
    const r = run(fw, net);
    expect(r.items.map((i) => [i.id, i.verdict])).toEqual([
      ['z3', 'close'],
      ['r', 'close'],
    ]);
    expect(r.items[0]!.close).toEqual([
      { op: 'set', config: 'firewall', section: 'z3', values: { input: 'REJECT' } },
    ]);
  });

  it('finds a zone given by device, and never takes a VPN client or masqueraded LAN for an uplink', () => {
    const fw: S[] = [
      ['zone', 'z_dev', { name: 'fiber', device: ['eth5'], input: 'ACCEPT' }],
      ['zone', 'z_vpnc', { name: 'vpnc', network: ['tun'], input: 'ACCEPT', masq: '1' }],
      ['zone', 'z_iot', { name: 'iot', network: ['iot'], input: 'ACCEPT', masq: '1' }],
    ];
    const net: S[] = [
      ['interface', 'fiber', { proto: 'pppoe', device: 'eth5' }],
      ['interface', 'tun', { proto: 'wireguard' }],
      ['interface', 'iot', { proto: 'static', ipaddr: '192.168.30.1/24' }],
    ];
    expect(run(fw, net).items.map((i) => i.id)).toEqual(['z_dev']);
  });

  it('the input policy falls back to the global one', () => {
    const s = sources();
    delete s.cfg.firewall!.z_wan!.input;
    s.cfg.firewall!.defaults!.input = 'ACCEPT';
    expect(one(analyse(s))).toMatchObject({ id: 'z_wan', verdict: 'close' });
  });

  it('an uplink in no zone follows the global policy; wan6 on @wan is in wan’s zone', () => {
    const s = sources([], [['interface', 'wan2', { proto: 'dhcp', device: 'eth1' }]]);
    expect(analyse(s).items).toEqual([]);
    s.cfg.firewall!.defaults!.input = 'ACCEPT';
    s.cfg.firewall!.z_wan!.network = ['wan'];
    expect(one(analyse(s))).toMatchObject({ id: 'net.wan2', verdict: 'close' });
  });

  it('does not offer to close a zone that also holds the home network', () => {
    const s = sources();
    Object.assign(s.cfg.firewall!.z_wan!, { network: ['wan', 'lan'], input: 'ACCEPT' });
    expect(one(analyse(s))).toMatchObject({ verdict: 'close', close: undefined });
  });
});

describe('rules', () => {
  it('counts rules from any zone and says they serve home too', () => {
    const i = one(run([rule({ src: '*', proto: 'tcp', dest_port: '8889' })]));
    expect(i.verdict).toBe('close');
    expect(i.why).toMatch(/own networks/);
  });

  it('ignores blocking rules, other zones and rules towards an uplink', () => {
    const r = run([
      rule({ target: 'DROP', dest_port: '22' }, 'a'),
      rule({ src: 'lan', dest_port: '22' }, 'b'),
      rule({ dest: 'wan', dest_port: '22' }, 'c'),
      ['rule', 'd', { target: 'ACCEPT', dest_port: '22' }],
    ]);
    expect(r.items).toEqual([]);
  });

  it('a default name does not excuse an open rule', () => {
    expect(one(run([rule({ name: 'Allow-Ping', proto: 'all' })])).verdict).toBe('close');
  });

  it("OpenWrt's IPsec rules into the home are normal", () => {
    const r = run([
      rule({ dest: 'lan', proto: 'esp' }, 'a'),
      rule({ dest: 'lan', proto: 'udp', dest_port: '500' }, 'b'),
      rule({ dest: '*', proto: 'icmp', family: 'ipv6' }, 'c'),
    ]);
    expect([r.items.length, r.normal.length]).toEqual([0, 3]);
  });

  it('judges IPv6 rules into the home', () => {
    const v = (x: V) => one(run([rule({ dest: 'lan', family: 'ipv6', ...x })]));
    expect(v({ proto: 'tcp', dest_port: '443', dest_ip: '2a01::5' })).toMatchObject({
      verdict: 'fine',
      family: 'IPv6',
    });
    expect(v({ proto: 'tcp', dest_port: '443' }).verdict).toBe('check');
    expect(v({ proto: 'all', dest_ip: '2a01::5' }).verdict).toBe('close');
    expect(v({ proto: 'all' }).verdict).toBe('close');
    expect(v({ proto: 'tcp', dest_port: '445', dest_ip: '2a01::5' }).verdict).toBe('close');
  });

  it('a port list it cannot read counts as every port', () => {
    expect(one(run([rule({ proto: 'tcp', dest_port: '!22' })])).verdict).toBe('close');
  });

  it('who may use it matters', () => {
    const v = (x: V) => one(run([rule({ proto: 'tcp', dest_port: '22', ...x })])).verdict;
    expect(v({ src_ip: '203.0.113.4' })).toBe('fine');
    expect(v({ src_ip: '!203.0.113.4' })).toBe('close');
    expect(v({ src_ip: '0.0.0.0/0' })).toBe('close');
    expect(v({ ipset: 'office' })).toBe('check');
  });

  it('knows WireGuard by its port, other VPNs by theirs', () => {
    const wg: S[] = [['interface', 'wg7', { proto: 'wireguard', listen_port: '4433' }]];
    const fw = [rule({ proto: 'udp', dest_port: '4433' })];
    expect(one(run(fw, wg))).toMatchObject({ kind: 'vpn', verdict: 'fine' });
    expect(one(run(fw))).toMatchObject({ kind: 'rule', verdict: 'check' });
    expect(one(run([rule({ proto: 'udp', dest_port: '1194' })])).verdict).toBe('fine');
    expect(one(run([rule({ proto: 'gre' })])).verdict).toBe('check');
  });

  it('forwardings from the Internet, and an open global policy', () => {
    const fwd: S = ['forwarding', 'bad', { src: 'wan', dest: 'lan' }];
    expect(one(run([fwd]))).toMatchObject({ verdict: 'close', family: 'IPv6' });
    expect(one(run([['forwarding', 'any', { src: '*', dest: '*' }]])).verdict).toBe('close');
    const off = run([['forwarding', 'bad', { src: 'wan', dest: 'lan', enabled: '0' }]]);
    expect([off.items.length, off.off.length]).toEqual([0, 1]);
    const s = sources();
    s.cfg.firewall!.defaults!.forward = 'ACCEPT';
    expect(one(analyse(s)).id).toBe('defaults.forward');
  });
});

describe('port forwards', () => {
  const v = (x: V) => one(run([redirect({ proto: 'tcp', ...x })]));

  it('judges the port on the device, not the one outside', () => {
    expect(v({ src_dport: '13389', dest_port: '3389', dest_ip: '192.168.1.10' }).verdict).toBe('close');
    expect(v({ src_dport: '443', dest_ip: '192.168.1.10' })).toMatchObject({
      verdict: 'fine',
      target: 'nas (192.168.1.10)',
      ports: 'TCP port 443',
      close: [{ op: 'set', config: 'firewall', section: 'p', values: { enabled: '0' } }],
    });
  });

  it('checks SSH, plain pages, wide ranges and devices without a fixed address', () => {
    expect(v({ src_dport: '2222', dest_port: '22', dest_ip: '192.168.1.10' }).verdict).toBe('check');
    expect(v({ src_dport: '8080', dest_port: '80', dest_ip: '192.168.1.10' }).verdict).toBe('check');
    expect(v({ src_dport: '40000-41000', dest_ip: '192.168.1.10' }).verdict).toBe('check');
    expect(v({ src_dport: '443', dest_ip: '192.168.1.30' }).why).toMatch(/no fixed address/);
  });

  it('a DMZ, a port of the router, and what fw4 refuses', () => {
    expect(v({ proto: 'all', dest_ip: '192.168.1.10' })).toMatchObject({ kind: 'dmz', verdict: 'close' });
    expect(v({ src_dport: '8443', dest_port: '8889' }).verdict).toBe('close');
    expect(run([redirect({ src: '*', src_dport: '80', dest_ip: '192.168.1.10' })]).items).toEqual([]);
    expect(run([redirect({ target: 'SNAT', src_dport: '80' })]).items).toEqual([]);
  });
});

describe('UPnP and Tailscale', () => {
  it('closes UPnP itself, unless already staged off', () => {
    const upnp: UpnpStatus = {
      installed: true,
      enabled: true,
      running: true,
      mappings: [{ proto: 'TCP', ext_port: 9000, ip: '192.168.1.30', port: 445, description: '' }],
    };
    const s = sources([], [], { upnp });
    s.cfg.upnpd = sections([['upnpd', 'config', { enabled: '1' }]]);
    const r = analyse(s);
    expect(r.items.map((i) => [i.id, i.verdict])).toEqual([
      ['upnp.TCP.9000', 'close'],
      ['upnp', 'check'],
    ]);
    expect(r.items[1]!.close).toEqual([
      { op: 'set', config: 'upnpd', section: 'config', values: { enabled: '0' } },
    ]);
    s.cfg.upnpd.config!.enabled = '0';
    expect(analyse(s).items[1]!.close).toBeUndefined();
  });

  it('lists Tailscale while signed in', () => {
    const tailscale = { installed: true, enabled: true, running: true, state: 'running' };
    expect(one(run([], [], { tailscale: tailscale as Sources['tailscale'] }))).toMatchObject({
      kind: 'tailscale',
      verdict: 'fine',
    });
  });
});

describe('the line', () => {
  it('reads what the address says', () => {
    const kinds = {
      '100.64.0.1': 'cgnat',
      '100.127.255.254': 'cgnat',
      '100.63.1.1': 'public',
      '100.128.0.1': 'public',
      '192.0.0.2': 'cgnat',
      '10.1.2.3': 'private',
      '172.16.0.1': 'private',
      '172.32.0.1': 'public',
      '192.168.0.2': 'private',
      '169.254.3.3': 'none',
      '84.12.53.201': 'public',
    };
    for (const [ip, kind] of Object.entries(kinds)) expect(addressKind(ip), ip).toBe(kind);
    expect(addressKind(undefined)).toBe('none');
  });

  it('one line per uplink, with its IPv6 sibling and netifd’s children', () => {
    const lines = (ifaces: NetworkInterface[]) => run([], [], { ifaces }).lines;
    const six = { 'ipv6-prefix': [{ address: '2a01:e0a:1::', mask: 56 }] };
    expect(lines([v4('wan', '100.70.1.2'), iface('wan6', six)])).toEqual([
      { id: 'wan', name: 'Internet', state: 'cgnat', address: '100.70.1.2', ipv6: true },
    ]);
    expect(lines([iface('wan6', six), v4('wan6_4', '192.0.0.2', { proto: 'dslite' })])[0]!.state).toBe(
      'cgnat',
    );
    expect(lines([v4('wan6_4', '84.1.2.3', { proto: 'map' })])[0]!.state).toBe('cgnat');
    expect(lines([v4('wan', '84.1.2.3', { up: false })])[0]).toMatchObject({ state: 'none', ipv6: false });
    expect(lines([iface('wan', { 'ipv6-address': [{ address: 'fe80::1', mask: 64 }] })])[0]!.ipv6).toBe(
      false,
    );
  });
});

describe('a provider profile (#425)', () => {
  it('SFR: a private address is shared by the provider, not another router', () => {
    const s = sources();
    const line = () => analyse({ ...s, ifaces: [v4('wan', '10.12.0.3')] }).lines[0]!.state;
    expect(line()).toBe('private');
    s.cfg.orbo = {
      ...s.cfg.orbo,
      provider_wan: {
        '.type': 'provider',
        '.name': 'provider_wan',
        '.anonymous': false,
        '.index': 9,
        provider: 'sfr',
      },
    };
    expect(line()).toBe('cgnat');
  });
});

describe('the TV service on the Internet line (#425)', () => {
  it('multicast to the TV box is normal, the same rule for any address is not', () => {
    const rule = (dest_ip: string) => {
      const s = sources();
      s.cfg.firewall = {
        ...s.cfg.firewall,
        ...sections([
          ['zone', 'orbo_tv', { name: 'orbo_tv', input: 'REJECT' }],
          [
            'rule',
            'orbo_tvwan_streams',
            {
              name: 'Allow-TV-Streams',
              src: 'wan',
              dest: 'orbo_tv',
              proto: 'udp',
              dest_ip,
              target: 'ACCEPT',
            },
          ],
        ]),
      };
      const r = analyse(s);
      return [...r.normal, ...r.items].find((i) => i.id === 'orbo_tvwan_streams')?.verdict;
    };
    expect(rule('224.0.0.0/4')).toBe('normal');
    expect(rule('239.1.2.3')).toBe('normal');
    for (const ip of ['', '192.168.50.2', '224.0.0.0/3', '22.0.0.0/8']) expect(rule(ip)).not.toBe('normal');
  });
});

describe('a line Orange refuses (#425)', () => {
  it('has no Internet, and is not behind another router', () => {
    const s = sources();
    s.ifaces = [v4('wan', '172.19.3.4')];
    expect(analyse(s).lines[0]!.state).toBe('private');
    s.cfg.orbo = sections([['provider', 'provider_wan', { provider: 'orange' }]]);
    expect(analyse(s).lines[0]!.state).toBe('none');
    s.ifaces = [v4('wan', '90.0.0.77')];
    expect(analyse(s).lines[0]!.state).toBe('public');
  });
});

describe('where it does not apply', () => {
  it('access point, satellite and bridge mode; a device without an uplink', () => {
    const mode = (orbo: S[], net: S[] = []) => {
      const s = sources([], net);
      s.cfg.orbo = sections(orbo);
      return analyse(s);
    };
    expect(mode([['mesh', 'mesh', { role: 'ap' }]])).toMatchObject({ applies: false, mode: 'ap' });
    expect(mode([['mesh', 'mesh', { role: 'satellite' }]]).applies).toBe(false);
    // A switch (#401), even with the WAN section OpenWrt or LuCI left enabled.
    const wan: S[] = [
      ['interface', 'wan', { proto: 'dhcp', device: 'eth0' }],
      ['interface', 'satellite', { proto: 'dhcp', device: 'switch.1' }],
    ];
    expect(mode([['mesh', 'mesh', { role: 'switch' }]], wan)).toMatchObject({
      applies: false,
      mode: 'switch',
      items: [],
    });
    expect(mode([], [['interface', 'relay', { proto: 'relay' }]])).toMatchObject({
      applies: false,
      mode: 'bridge',
    });
    const s = sources();
    s.cfg.network = sections([['interface', 'lan', { proto: 'dhcp', device: 'br-lan' }]]);
    expect(analyse(s)).toMatchObject({ applies: false, mode: 'router' });
  });
});
