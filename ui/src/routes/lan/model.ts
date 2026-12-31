// LAN & VLANs screen (#43): read the local networks, DHCP pools, fixed addresses and bridge VLANs from UCI and
// build the change ops that safe apply stages. Pure (no runes, no backend), so every generator is unit-tested.
//
// UCI mapping (the same layout `orbo.ports` writes, docs/api.md › orbo.ports):
// - a local network is a static `network` interface on the LAN bridge (`br-lan`, `br-lan.<vid>`, or an empty
//   `br-<id>` bridge), with its DHCP pool in the `dhcp` section whose `interface` is the network
//   (`start` = offset from the network address, `limit` = pool size, `leasetime`, `ignore 1` = off);
// - the local domain is `domain` and `local '/<domain>/'` of the first `dnsmasq` section;
// - a fixed address is a `dhcp` `host` section (`name`, `mac`, `ip`);
// - VLANs are the `bridge-vlan` sections of `br-lan`: `<port>:u*` untagged, `<port>:t` (or no flag) tagged.
//   Port roles (the editor) own the untagged entries; this screen edits the tagged ones and adds VLANs of
//   its own: `network.vlan<vid>` on `br-lan.<vid>`, `bridge-vlan orbo_vlan_<vid>`, `dhcp.vlan<vid>`, its name
//   in `orbo.vlan<vid>` (type `network`) and, when isolated, zone `orbo_vlan<vid>` like Guest's (internet
//   only, DNS and DHCP to the router). Adding the first VLAN turns VLAN filtering on the way `orbo.ports`
//   does: every bridge port goes untagged into VLAN 1 and `lan` moves from `br-lan` to `br-lan.1`.
import type { ChangeOp, DhcpLease, PortInfo, PortRole, UciSection } from '$api';
import { list, Ops, opt, type Configs } from '../internet/ops';
import { blockSize, hostRange, inSubnet, intToIp, ipToInt, isIpv4, netOf, overlaps } from '../setup/lan/ip';

export { uciText } from '../internet/ops';
export type { Configs };

export const BRIDGE = 'br-lan';
export const LEASES = ['1h', '2h', '12h', '24h', '7d'];
export const MASKS = [24, 23, 22, 16];
export const MIN_MASK = 16;
export const MAX_MASK = 30;

const MAC = /^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$/;
const DOMAIN = /^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$/;
const HOSTNAME = /^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/;

const sections = (cfg: Configs, config: string, type: string): UciSection[] =>
  Object.values(cfg[config] ?? {})
    .filter((s) => s['.type'] === type)
    .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));

/* ── reading ─────────────────────────────────────────────────────────── */

export interface Network {
  /** Interface name: `lan`, `guest`, `iot`, `vlan50`. */
  id: string;
  /** Port role behind it, for the tag; custom VLANs show as `lan`-coloured "VLAN". */
  role: PortRole;
  /** Name given in `orbo.<id>.name` (custom VLANs). The role networks use their role name. */
  name?: string;
  device: string;
  address: string;
  mask: number;
  /** Bridge VLAN id, when the network sits on `br-lan.<vid>` (or its own bridge has it as a port, #367). */
  vlan?: number;
  /** `dhcp` section serving it. */
  dhcpSection?: string;
  dhcp: boolean;
  start: string;
  end: string;
  leasetime: string;
  /** A VLAN this screen added (can be removed here). */
  custom: boolean;
}

function maskOf(s: UciSection): { address: string; mask: number } | null {
  const raw = opt(s, 'ipaddr')?.split(' ')[0] ?? '';
  const [address = '', bits] = raw.split('/');
  if (!isIpv4(address)) return null;
  if (bits) return { address, mask: +bits };
  const nm = opt(s, 'netmask');
  if (!nm || !isIpv4(nm)) return { address, mask: 24 };
  const n = ipToInt(nm);
  let m = 0;
  while (m < 32 && n & (2 ** (31 - m))) m++;
  return { address, mask: m };
}

const ROLES_BY_ID: Record<string, PortRole> = { lan: 'lan', guest: 'guest', iot: 'iot' };

/** Ports of a network's own bridge `br-<id>` (Wi-Fi only, or shared over the mesh link, #367), and its section. */
function ownBridge(cfg: Configs, id: string) {
  const s = sections(cfg, 'network', 'device').find((d) => opt(d, 'name') === `br-${id}`);
  return { section: s?.['.name'], ports: s ? list(s, 'ports') : [] };
}

/** Static local networks, Home first, then by VLAN id. */
export function readNetworks(cfg: Configs): Network[] {
  const out: Network[] = [];
  for (const s of sections(cfg, 'network', 'interface')) {
    const id = s['.name'];
    const device = opt(s, 'device') ?? '';
    if (id === 'orbo_tv') continue; // the TV box's (#425): Orbo sets all of it from the port roles
    if (opt(s, 'proto') !== 'static' || !/^br-/.test(device) || opt(s, 'disabled') === '1') continue;
    const ip = maskOf(s);
    if (!ip) continue;
    const own = device === `br-${id}` ? ownBridge(cfg, id).ports : [];
    const vm = /^br-lan\.(\d+)$/.exec(own.find((p) => p.startsWith(`${BRIDGE}.`)) ?? device);
    const pool = sections(cfg, 'dhcp', 'dhcp').find((d) => opt(d, 'interface') === id);
    const net = netOf(ip.address, ip.mask);
    const start = net + (Number(opt(pool, 'start') ?? 100) || 100);
    const limit = Number(opt(pool, 'limit') ?? 150) || 150;
    const { max } = hostRange(ip);
    out.push({
      id,
      role: ROLES_BY_ID[id] ?? 'lan',
      name: opt(cfg.orbo?.[id], 'name'),
      device,
      ...ip,
      vlan: vm ? +vm[1]! : undefined,
      dhcpSection: pool?.['.name'],
      dhcp: !!pool && opt(pool, 'ignore') !== '1',
      start: intToIp(Math.min(start, max)),
      end: intToIp(Math.min(start + limit - 1, max)),
      leasetime: opt(pool, 'leasetime') ?? '12h',
      custom: !ROLES_BY_ID[id] && !!cfg.network?.[`orbo_vlan_${vm?.[1]}`],
    });
  }
  const rank = (n: Network) => (n.id === 'lan' ? -1 : (n.vlan ?? 5000));
  return out.sort((a, b) => rank(a) - rank(b));
}

/** First `dnsmasq` section's domain ("home.lan"). */
export const domainOf = (cfg: Configs): string => opt(sections(cfg, 'dhcp', 'dnsmasq')[0], 'domain') ?? '';

export interface Vlan {
  section: string;
  vid: number;
  /** Network on `br-lan.<vid>`, when there is one. */
  network?: Network;
  /** Port devices. */
  untagged: string[];
  tagged: string[];
}

const portOf = (entry: string) => entry.split(':')[0]!;
const isUntagged = (entry: string) => (entry.split(':')[1] ?? '').includes('u');

export function readVlans(cfg: Configs, nets: Network[] = readNetworks(cfg)): Vlan[] {
  return sections(cfg, 'network', 'bridge-vlan')
    .filter((s) => opt(s, 'device') === BRIDGE)
    .map((s) => {
      const vid = Number(opt(s, 'vlan'));
      const entries = list(s, 'ports');
      return {
        section: s['.name'],
        vid,
        network: nets.find((n) => n.vlan === vid),
        untagged: entries.filter(isUntagged).map(portOf),
        tagged: entries.filter((e) => !isUntagged(e)).map(portOf),
      };
    })
    .sort((a, b) => a.vid - b.vid);
}

/** Bridge ports: the devices that can carry a VLAN (LAN-side roles). */
export const bridgePorts = (ports: PortInfo[]) =>
  ports.filter((p) => ['lan', 'guest', 'iot'].includes(p.role));

/** Ports of each network: the role ports, plus untagged ports of a custom VLAN. */
export function portsOf(n: Network, ports: PortInfo[], vlans: Vlan[]): PortInfo[] {
  if (ROLES_BY_ID[n.id]) return ports.filter((p) => p.role === n.role);
  const v = vlans.find((x) => x.vid === n.vlan);
  return ports.filter((p) => v?.untagged.includes(p.device));
}

/** Wi-Fi names (SSIDs) on the network, unique, in config order. */
export function ssidsOf(cfg: Configs, id: string): string[] {
  const out: string[] = [];
  for (const s of sections(cfg, 'wireless', 'wifi-iface')) {
    if (opt(s, 'mode') !== 'ap' || opt(s, 'disabled') === '1' || !list(s, 'network').includes(id)) continue;
    const ssid = opt(s, 'ssid');
    if (ssid && !out.includes(ssid)) out.push(ssid);
  }
  return out;
}

/** Devices with a current address in the network's subnet. */
export const devicesIn = (n: Network, leases: DhcpLease[]): number =>
  leases.filter((l) => l.ipaddr && isIpv4(l.ipaddr) && inSubnet(l.ipaddr, n)).length;

export interface Lease {
  section: string;
  name: string;
  mac: string;
  ip: string;
}

export const readLeases = (cfg: Configs): Lease[] =>
  sections(cfg, 'dhcp', 'host')
    .map((s) => ({
      section: s['.name'],
      name: opt(s, 'name') ?? '',
      mac: (list(s, 'mac')[0] ?? '').toUpperCase(),
      ip: opt(s, 'ip') ?? '',
    }))
    .filter((l) => l.mac && isIpv4(l.ip));

/** The network a fixed address belongs to. */
export const networkOfIp = (ip: string, nets: Network[]) =>
  isIpv4(ip) ? nets.find((n) => inSubnet(ip, n)) : undefined;

/* ── checks ──────────────────────────────────────────────────────────── */

export interface NetworkSettings {
  address: string;
  mask: number;
  dhcp: boolean;
  start: string;
  end: string;
  leasetime: string;
  /** Home only. */
  domain?: string;
}

/** Problems by field (`address`, `start`, `end`, `domain`), as `lan.error.<code>` codes with values. */
export type Errors = Record<string, { code: string; params?: Record<string, string | number> }>;

export function networkErrors(id: string, v: NetworkSettings, nets: Network[]): Errors {
  const out: Errors = {};
  const e = (f: string, code: string, params?: Record<string, string | number>) => {
    out[f] ??= params ? { code, params } : { code };
  };
  if (!isIpv4(v.address)) e('address', 'bad-value');
  else if (!(v.mask >= MIN_MASK && v.mask <= MAX_MASK)) e('mask', 'out-of-range');
  else {
    const { min, max } = hostRange(v);
    const range = { min: intToIp(min), max: intToIp(max) };
    if (!inSubnet(v.address, v)) e('address', 'not-host', range);
    for (const n of nets)
      if (n.id !== id && overlaps(v, n)) e('address', 'overlap', { name: n.name ?? n.id });
    if (v.dhcp) {
      for (const k of ['start', 'end'] as const) {
        if (!isIpv4(v[k])) e(k, 'bad-value');
        else if (!inSubnet(v[k], v)) e(k, 'outside-subnet', range);
      }
      if (isIpv4(v.start) && isIpv4(v.end) && !out.start && !out.end) {
        if (ipToInt(v.start) > ipToInt(v.end)) e('end', 'before-start', { start: v.start });
        const r = ipToInt(v.address);
        if (r >= ipToInt(v.start) && r <= ipToInt(v.end)) e('start', 'router-inside', { address: v.address });
      }
    }
  }
  if (v.domain !== undefined && v.domain !== '' && !DOMAIN.test(v.domain)) e('domain', 'bad-value');
  return out;
}

export function leaseErrors(v: Omit<Lease, 'section'>, nets: Network[], others: Lease[]): Errors {
  const out: Errors = {};
  if (v.name && !HOSTNAME.test(v.name)) out.name = { code: 'bad-name' };
  if (!MAC.test(v.mac)) out.mac = { code: 'bad-mac' };
  else if (others.some((l) => l.mac === v.mac.toUpperCase())) out.mac = { code: 'mac-taken' };
  if (!isIpv4(v.ip)) out.ip = { code: 'bad-value' };
  else {
    const n = networkOfIp(v.ip, nets);
    if (!n) out.ip = { code: 'no-network' };
    else if (v.ip === n.address) out.ip = { code: 'is-router' };
    else if (others.some((l) => l.ip === v.ip)) out.ip = { code: 'ip-taken' };
  }
  return out;
}

export interface VlanSettings {
  vid: number;
  name: string;
  address: string;
  mask: number;
  dhcp: boolean;
  isolated: boolean;
  /** Port devices that carry it tagged. */
  tagged: string[];
}

export function vlanErrors(v: VlanSettings, cfg: Configs, nets: Network[]): Errors {
  const out: Errors = {};
  if (!Number.isInteger(v.vid) || v.vid < 2 || v.vid > 4094) out.vid = { code: 'vid-range' };
  else if (readVlans(cfg, nets).some((x) => x.vid === v.vid) || cfg.network?.[`vlan${v.vid}`])
    out.vid = { code: 'vid-taken', params: { vid: v.vid } };
  if (!v.name.trim()) out.name = { code: 'required' };
  else if (v.name.trim().length > 32) out.name = { code: 'too-long' };
  const n = networkErrors('', { ...v, start: '', end: '', leasetime: '12h', dhcp: false }, nets);
  if (n.address) out.address = n.address;
  if (n.mask) out.mask = n.mask;
  return out;
}

/** Defaults for a new VLAN: the first free id from 50 in steps of 10, subnet 192.168.<vid>.1/24. */
export function vlanDefaults(cfg: Configs, nets: Network[]): VlanSettings {
  const used = new Set(readVlans(cfg, nets).map((v) => v.vid));
  let vid = 50;
  while ((used.has(vid) || cfg.network?.[`vlan${vid}`]) && vid < 4094) vid += 10;
  let third = vid % 256;
  while (nets.some((n) => overlaps(n, { address: `192.168.${third}.1`, mask: 24 })) && third < 255) third++;
  return { vid, name: '', address: `192.168.${third}.1`, mask: 24, dhcp: true, isolated: true, tagged: [] };
}

/* ── ops ─────────────────────────────────────────────────────────────── */

const CIDR = (a: string, m: number) => `${a}/${m}`;

/** Address, DHCP pool and (Home) domain of one network. */
export function networkOps(cfg: Configs, n: Network, v: NetworkSettings): ChangeOp[] {
  const o = new Ops(cfg);
  const s = cfg.network?.[n.id];
  if (s && (v.address !== n.address || v.mask !== n.mask))
    o.set('network', n.id, { ipaddr: CIDR(v.address, v.mask), netmask: '' });
  const net = netOf(v.address, v.mask);
  const pool: Record<string, string> = v.dhcp
    ? {
        ignore: '',
        start: String(ipToInt(v.start) - net),
        limit: String(ipToInt(v.end) - ipToInt(v.start) + 1),
        leasetime: v.leasetime,
      }
    : { ignore: '1' };
  if (n.dhcpSection) o.set('dhcp', n.dhcpSection, pool);
  else if (v.dhcp) {
    const name = cfg.dhcp?.[n.id] ? `orbo_${n.id}` : n.id;
    o.ensure('dhcp', 'dhcp', name, { interface: n.id, ...pool });
  }
  if (v.domain !== undefined) {
    const dns = sections(cfg, 'dhcp', 'dnsmasq')[0];
    const d = v.domain.trim().toLowerCase();
    if (dns && d !== (opt(dns, 'domain') ?? ''))
      o.set('dhcp', dns['.name'], { domain: d, local: d ? `/${d}/` : '' });
  }
  return o.ops;
}

/** Add (no `section`) or change a fixed address. */
export function leaseOps(cfg: Configs, l: Omit<Lease, 'section'> & { section?: string }): ChangeOp[] {
  const values = { name: l.name.trim(), mac: l.mac.toUpperCase(), ip: l.ip };
  if (!l.section) {
    const v = Object.fromEntries(Object.entries(values).filter(([, x]) => x !== ''));
    return [{ op: 'add', config: 'dhcp', type: 'host', values: v }];
  }
  const o = new Ops(cfg);
  o.set('dhcp', l.section, values);
  return o.ops;
}

export const removeLeaseOps = (cfg: Configs, section: string): ChangeOp[] =>
  cfg.dhcp?.[section] ? [{ op: 'delete', config: 'dhcp', section }] : [];

/** VLAN filtering on: every bridge port untagged in VLAN 1 and `lan` on `br-lan.1` (as `orbo.ports`). */
function filteringOn(o: Ops, cfg: Configs) {
  if (readVlans(cfg).length) return;
  const br = sections(cfg, 'network', 'device').find((d) => opt(d, 'name') === BRIDGE);
  const members = br ? list(br, 'ports') : [];
  o.ensure('network', 'bridge-vlan', 'orbo_vlan_lan', {
    device: BRIDGE,
    vlan: '1',
    ports: members.map((d) => `${d}:u*`),
  });
  if (opt(cfg.network?.lan, 'device') === BRIDGE) o.set('network', 'lan', { device: `${BRIDGE}.1` });
}

export function addVlanOps(cfg: Configs, v: VlanSettings): ChangeOp[] {
  const o = new Ops(cfg);
  const id = `vlan${v.vid}`;
  filteringOn(o, cfg);
  o.ensure('network', 'bridge-vlan', `orbo_vlan_${v.vid}`, {
    device: BRIDGE,
    vlan: String(v.vid),
    ports: v.tagged.map((d) => `${d}:t`),
  });
  o.ensure('network', 'interface', id, {
    device: `${BRIDGE}.${v.vid}`,
    proto: 'static',
    ipaddr: CIDR(v.address, v.mask),
  });
  o.ensure('orbo', 'network', id, { name: v.name.trim() });
  const size = blockSize(v.mask);
  const start = size >= 256 ? 100 : Math.max(2, Math.floor(size / 4));
  const limit = Math.max(1, Math.min(150, size - start - 2));
  o.ensure('dhcp', 'dhcp', id, {
    interface: id,
    start: String(start),
    limit: String(limit),
    leasetime: '12h',
    ...(v.dhcp ? {} : { ignore: '1' }),
  });
  if (v.isolated && cfg.firewall) {
    const zone = `orbo_${id}`;
    o.ensure('firewall', 'zone', zone, {
      name: id,
      network: [id],
      input: 'REJECT',
      output: 'ACCEPT',
      forward: 'REJECT',
    });
    o.ensure('firewall', 'forwarding', `${zone}_wan`, { src: id, dest: 'wan' });
    o.ensure('firewall', 'rule', `${zone}_dns`, {
      name: `Allow-${id}-DNS`,
      src: id,
      dest_port: '53',
      proto: ['tcp', 'udp'],
      target: 'ACCEPT',
    });
    o.ensure('firewall', 'rule', `${zone}_dhcp`, {
      name: `Allow-${id}-DHCP`,
      src: id,
      dest_port: '67',
      proto: 'udp',
      family: 'ipv4',
      target: 'ACCEPT',
    });
  }
  return o.ops;
}

/* ── access points (#353) ── */

const SIDE = { iot: 30, guest: 40 } as const;

/** Guest and Smart home networks of this router that access points can share, on Orbo's VLAN or not yet. */
export const sideNets = (nets: Network[]) =>
  nets.filter((n) => {
    const vid = SIDE[n.id as keyof typeof SIDE];
    return !!vid && (n.device === `br-${n.id}` || n.vlan === vid);
  });

/** LAN ports of the bridge: those untagged in VLAN 1, or all of them while VLANs are off. */
function lanMembers(cfg: Configs): string[] {
  const vlans = readVlans(cfg);
  if (vlans.length) return vlans.find((v) => v.vid === 1)?.untagged ?? [];
  const br = sections(cfg, 'network', 'device').find((d) => opt(d, 'name') === BRIDGE);
  return br ? list(br, 'ports') : [];
}

/** Every LAN port carries Guest and Smart home tagged: access points can serve them. */
export function isShared(cfg: Configs, nets: Network[]): boolean {
  const side = sideNets(nets);
  const ports = lanMembers(cfg);
  const vlans = readVlans(cfg, nets);
  return (
    side.length > 0 &&
    ports.length > 0 &&
    side.every((n) => {
      const v = vlans.find((x) => x.vid === SIDE[n.id as keyof typeof SIDE]);
      return n.vlan !== undefined && ports.every((d) => v?.tagged.includes(d));
    })
  );
}

/**
 * Guest and Smart home tagged on every LAN port, or no longer. A network that only had Wi-Fi moves from its
 * own empty bridge to its VLAN of the LAN bridge (where it stays); addresses and firewall do not change.
 */
export function shareOps(cfg: Configs, nets: Network[], on: boolean): ChangeOp[] {
  const o = new Ops(cfg);
  const ports = lanMembers(cfg);
  if (on) filteringOn(o, cfg);
  for (const n of sideNets(nets)) {
    const vid = SIDE[n.id as keyof typeof SIDE];
    const v = readVlans(cfg, nets).find((x) => x.vid === vid);
    const keep = v ? list(cfg.network![v.section]!, 'ports').filter((e) => !ports.includes(portOf(e))) : [];
    if (!on) {
      if (v) o.set('network', v.section, { ports: keep });
      continue;
    }
    o.ensure('network', 'bridge-vlan', v?.section ?? `orbo_vlan_${n.id}`, {
      device: BRIDGE,
      vlan: String(vid),
      ports: [...keep, ...ports.map((d) => `${d}:t`)],
    });
    if (n.vlan !== undefined) continue;
    const own = ownBridge(cfg, n.id);
    if (own.section && (own.ports.length || cfg.network?.[`orbo_vx_${n.id}`])) {
      // The mesh link carries it too (#367): its bridge stays and gets the VLAN as a port.
      o.set('network', own.section, { ports: [`${BRIDGE}.${vid}`, ...own.ports] });
      continue;
    }
    o.set('network', n.id, { device: `${BRIDGE}.${vid}` });
    o.remove('network', `orbo_br_${n.id}`);
  }
  return o.ops;
}

/** Ports that carry the VLAN tagged; untagged entries (port roles) are kept as they are. */
export function taggedOps(cfg: Configs, vlan: Vlan, tagged: string[]): ChangeOp[] {
  const s = cfg.network?.[vlan.section];
  if (!s) return [];
  const keep = list(s, 'ports').filter((e) => isUntagged(e) && !tagged.includes(portOf(e)));
  const o = new Ops(cfg);
  o.set('network', vlan.section, { ports: [...keep, ...tagged.map((d) => `${d}:t`)] });
  return o.ops;
}

/** Remove a VLAN this screen added, with its network, pool, name and zone. */
export function removeVlanOps(cfg: Configs, vid: number): ChangeOp[] {
  const o = new Ops(cfg);
  const id = `vlan${vid}`;
  o.remove('network', `orbo_vlan_${vid}`);
  o.remove('network', id);
  o.remove('orbo', id);
  for (const d of sections(cfg, 'dhcp', 'dhcp')) if (opt(d, 'interface') === id) o.remove('dhcp', d['.name']);
  for (const n of [`orbo_${id}`, `orbo_${id}_wan`, `orbo_${id}_dns`, `orbo_${id}_dhcp`])
    o.remove('firewall', n);
  // casting and printers (#362): it leaves the reflected networks too; Home alone means off.
  for (const n of [`orbo_mdns_${id}`, `orbo_mdns_${id}_fwd`]) o.remove('firewall', n);
  const cast = list(cfg.orbo?.mdns, 'network');
  if (cast.includes(id)) {
    const network = cast.filter((n) => n !== id);
    o.set('orbo', 'mdns', { network, ...(network.length < 2 ? { reflect: '0' } : {}) });
  }
  return o.ops;
}

/** Sections shown under "Advanced details". */
export function advancedSections(cfg: Configs) {
  const nets = readNetworks(cfg).map((n) => n.id);
  const net = Object.values(cfg.network ?? {}).filter(
    (s) =>
      (s['.type'] === 'device' && opt(s, 'type') === 'bridge') ||
      (s['.type'] === 'bridge-vlan' && opt(s, 'device') === BRIDGE) ||
      (s['.type'] === 'interface' && nets.includes(s['.name'])),
  );
  const dhcp = Object.values(cfg.dhcp ?? {}).filter(
    (s) =>
      s['.type'] === 'host' ||
      (s['.type'] === 'dhcp' && nets.includes(opt(s, 'interface') ?? '')) ||
      s === sections(cfg, 'dhcp', 'dnsmasq')[0],
  );
  const order = (a: UciSection, b: UciSection) => (a['.index'] ?? 0) - (b['.index'] ?? 0);
  const pick = (s: UciSection): UciSection => {
    if (s['.type'] !== 'dnsmasq') return s;
    const out: UciSection = { '.anonymous': true, '.type': 'dnsmasq', '.name': s['.name'] };
    for (const k of ['domain', 'local']) if (s[k] !== undefined) out[k] = s[k];
    return out;
  };
  return { network: net.sort(order), dhcp: dhcp.sort(order).map(pick) };
}
