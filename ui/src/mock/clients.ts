// clients (#40): the mock `orbo.clients`, following router/lib/orbo/clients.uc. The inventory comes
// from the demo devices (fixtures/clients.ts) as the running config and the runtime views place
// them, so it agrees with leases, stations and port traffic: 25 devices, 24 online, 19 on Wi-Fi
// and 5 wired. Change sets are the same ops the router stages.
import type {
  ChangeOp,
  Client,
  ClientAp,
  ClientConnection,
  ClientDetail,
  UciConfig,
  UciSection,
} from '../api/types';
import { CLIENTS, type DemoClient } from './fixtures';
import * as rt from './runtime';

const LIMIT_DIR = '/etc/orbo/limits';
const MAX_NAME = 64;
const LIMIT_MAX = 10_000_000;

export type Fields = Record<string, string>;
export type Plan = { ops: ChangeOp[]; label: string } | { fields: Fields };

/** Orbo names set with `rename`; `null` clears the demo device's name. */
export type ClientNames = Record<string, string | null>;
/** access points (#346): the user's marks (`setAccessPoint`). */
export type ClientMarks = Record<string, boolean>;

/** access points (#346): makers of dedicated APs, as router/lib/orbo/clients.uc AP_VENDORS. */
export const AP_VENDORS = ['HPE Aruba', 'Ubiquiti', 'Ruckus', 'Meraki', 'EnGenius', 'Cambium'];

/** access points (#346): what makes a demo client an access point, as clients.uc ap_info(). */
export function apOf(
  c: DemoClient | undefined,
  mark: boolean | undefined,
  connection: ClientConnection,
): ClientAp | undefined {
  if (mark === false) return undefined;
  const link = connection.type === 'wired' ? { link: 'wired' as const } : {};
  if (c?.orbo) return { kind: 'orbo', role: c.orbo, ...link };
  if (c && AP_VENDORS.includes(c.vendor)) return { kind: 'vendor', ...link };
  return mark ? { kind: 'user', ...link } : undefined;
}

export function normMac(s: unknown): string | null {
  if (typeof s !== 'string') return null;
  const hex = s.trim().replace(/[:.-]/g, '').toUpperCase();
  if (!/^[0-9A-F]{12}$/.test(hex)) return null;
  const mac = hex.match(/../g)!.join(':');
  return mac === '00:00:00:00:00:00' || mac === 'FF:FF:FF:FF:FF:FF' ? null : mac;
}

export const mac12 = (mac: string) => mac.replace(/:/g, '').toLowerCase();
const isRandom = (mac: string) => (parseInt(mac.slice(0, 2), 16) & 2) !== 0;

function ip4(s: unknown): number | null {
  if (typeof s !== 'string') return null;
  const m = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(s);
  if (!m) return null;
  let n = 0;
  for (const p of m.slice(1)) {
    if (Number(p) > 255 || (p.length > 1 && p.startsWith('0'))) return null;
    n = n * 256 + Number(p);
  }
  return n;
}
const mask = (bits: number) => (bits <= 0 ? 0 : (0xffffffff << (32 - bits)) >>> 0);
const ip4Str = (n: number) => [24, 16, 8, 0].map((s) => (n >>> s) & 255).join('.');

interface Net {
  name: string;
  address: string;
  mask: number;
}

function networks(ctx: rt.RuntimeCtx): Net[] {
  return rt
    .interfaces(ctx)
    .filter((i) => i.proto === 'static' && i.interface !== 'loopback' && i.up)
    .flatMap((i) => i['ipv4-address'].map((a) => ({ name: i.interface, address: a.address, mask: a.mask })));
}

function networkOf(nets: Net[], ip: string | undefined): Net | undefined {
  const n = ip4(ip);
  if (n === null) return undefined;
  return nets.find((x) => (n & mask(x.mask)) >>> 0 === (ip4(x.address)! & mask(x.mask)) >>> 0);
}

export const broadcast = (net: Net) => ip4Str((ip4(net.address)! | (~mask(net.mask) >>> 0)) >>> 0);

const asList = (v: unknown): string[] =>
  Array.isArray(v) ? (v as string[]) : typeof v === 'string' ? v.trim().split(/\s+/).filter(Boolean) : [];
const sectionsOf = (cfg: UciConfig | undefined, type: string): UciSection[] =>
  Object.values(cfg ?? {}).filter((s) => s['.type'] === type);

interface Host {
  section: string;
  macs: string[];
  ip?: string;
  name?: string;
}
function hosts(dhcp: UciConfig | undefined): Host[] {
  return sectionsOf(dhcp, 'host')
    .map((s) => ({
      section: s['.name'],
      macs: asList(s.mac)
        .map(normMac)
        .filter((m): m is string => !!m),
      ip: ip4(s.ip) !== null ? (s.ip as string) : undefined,
      name: typeof s.name === 'string' ? s.name : undefined,
    }))
    .filter((h) => h.macs.length);
}

const isBlockRule = (s: UciSection) =>
  s.enabled !== '0' &&
  (s.target === 'REJECT' || s.target === 'DROP') &&
  s.src_mac !== undefined &&
  s.dest !== undefined &&
  [
    'dest_ip',
    'dest_port',
    'weekdays',
    'monthdays',
    'start_time',
    'stop_time',
    'start_date',
    'stop_date',
  ].every((k) => s[k] === undefined) &&
  (s.proto === undefined || s.proto === 'all');

function blocks(fw: UciConfig | undefined): Record<string, { section: string; macs: string[] }[]> {
  const out: Record<string, { section: string; macs: string[] }[]> = {};
  for (const s of sectionsOf(fw, 'rule').filter(isBlockRule)) {
    const macs = asList(s.src_mac)
      .map(normMac)
      .filter((m): m is string => !!m);
    for (const m of macs) (out[m] ??= []).push({ section: s['.name'], macs });
  }
  return out;
}

export function parseLimitPath(path: unknown): { mac12: string; down: number; up: number } | null {
  const m = /\/([0-9a-f]{12})-([0-9a-f]{8})-(\d+)-(\d+)\.nft$/.exec(typeof path === 'string' ? path : '');
  return m ? { mac12: m[1]!, down: Number(m[3]), up: Number(m[4]) } : null;
}

function limits(fw: UciConfig | undefined): Record<string, { section: string; down: number; up: number }> {
  const out: Record<string, { section: string; down: number; up: number }> = {};
  for (const s of sectionsOf(fw, 'include')) {
    if (!s['.name'].startsWith('orbo_limit_') || s.enabled === '0') continue;
    const l = parseLimitPath(s.path);
    if (l) out[l.mac12] = { section: s['.name'], down: l.down, up: l.up };
  }
  return out;
}

/** Where each station is, from the runtime views (same signal jitter as `iwinfo assoclist`). */
function connections(ctx: rt.RuntimeCtx): Map<string, ClientConnection> {
  const out = new Map<string, ClientConnection>();
  const status = rt.wirelessStatus(ctx);
  for (const radio of Object.values(status)) {
    for (const i of radio.interfaces) {
      if (i.config.mode !== 'ap' || !i.ifname) continue;
      for (const s of rt.stations(ctx, i.ifname) ?? []) {
        out.set(s.mac, {
          type: 'wifi',
          band: radio.config.band as '2g' | '5g' | '6g',
          ifname: i.ifname,
          ...(i.config.ssid ? { ssid: i.config.ssid } : {}),
          signal: s.signal,
          rx_rate: s.rx.rate,
          tx_rate: s.tx.rate,
          ...(s.rx.bytes !== undefined ? { rx_bytes: s.rx.bytes } : {}),
          ...(s.tx.bytes !== undefined ? { tx_bytes: s.tx.bytes } : {}),
          ...(s.connected_time !== undefined ? { connected_time: s.connected_time } : {}),
        });
      }
    }
  }
  return out;
}

function byName(a: Client, b: Client): number {
  if (a.online !== b.online) return a.online ? -1 : 1;
  const x = a.name.toLowerCase(),
    y = b.name.toLowerCase();
  return x < y ? -1 : x > y ? 1 : a.mac < b.mac ? -1 : 1;
}

/** `orbo.clients list` for the running config. */
export function list(ctx: rt.RuntimeCtx, names: ClientNames, marks: ClientMarks = {}): Client[] {
  const H = hosts(ctx.cfg.dhcp);
  const B = blocks(ctx.cfg.firewall);
  const L = limits(ctx.cfg.firewall);
  const nets = networks(ctx);
  const conn = connections(ctx);
  const leased = new Map(rt.leases(ctx).dhcp_leases.map((l) => [l.macaddr, l]));
  const v6 = new Map<string, string[]>();
  for (const l of rt.leases(ctx).dhcp6_leases) if (l.ip6addr) v6.set(l.macaddr, [l.ip6addr]);

  const build = (mac: string, c?: DemoClient): Client => {
    const host = H.find((h) => h.macs.includes(mac));
    const lease = leased.get(mac);
    const where = c ? rt.placement(ctx, c) : null;
    let connection: ClientConnection = conn.get(mac) ?? { type: 'unknown' };
    if (c && where === 'wired' && c.link.kind === 'wired')
      connection = { type: 'wired', device: c.link.device };
    const online = where !== null && where !== undefined;
    const custom = mac in names ? (names[mac] ?? undefined) : c?.name;
    const ipv4 = host?.ip ?? lease?.ipaddr ?? c?.ip;
    const vendor = c?.vendor;
    const sources: Client['sources'] = [];
    if (lease) sources.push('dhcp');
    if (online) sources.push('neigh');
    if (connection.type === 'wifi') sources.push('wifi');
    if (host) sources.push('static');
    const l = L[mac12(mac)];
    const limit = l ? { ...(l.down ? { down: l.down } : {}), ...(l.up ? { up: l.up } : {}) } : undefined;
    const ap = apOf(c, marks[mac], online ? connection : { type: 'unknown' });
    return {
      mac,
      name: custom || host?.name || c?.hostname || vendor || mac,
      ...(custom ? { custom_name: custom } : {}),
      ...(c ? { hostname: c.hostname } : {}),
      ...(vendor && !isRandom(mac) ? { vendor } : {}),
      random_mac: isRandom(mac),
      ...(ipv4 ? { ipv4 } : {}),
      ipv6: v6.get(mac) ?? [],
      ...((ipv4 && networkOf(nets, ipv4)?.name) || c?.network
        ? { network: (ipv4 && networkOf(nets, ipv4)?.name) || c!.network }
        : {}),
      online,
      connection: online ? connection : { type: 'unknown' },
      ...(lease ? { lease_expires: lease.expires === false ? -1 : lease.expires } : {}),
      ...(host?.ip ? { fixed_ip: host.ip } : {}),
      blocked: !!B[mac]?.length,
      ...(limit ? { limits: limit } : {}),
      ...(c ? { first_seen: c.firstSeen } : {}),
      sources,
      ...(ap ? { ap } : {}),
      ...(mac in marks ? { ap_mark: marks[mac] } : {}),
    };
  };

  const out = CLIENTS.map((c) => build(c.mac, c));
  const known = new Set(CLIENTS.map((c) => c.mac));
  const extra = new Set<string>([
    ...H.flatMap((h) => h.macs),
    ...Object.keys(B),
    ...Object.entries(names)
      .filter(([, n]) => n)
      .map(([m]) => m),
  ]);
  // access points (#346): a marked device stays listed, as clients.json keeps it.
  for (const m of Object.keys(marks)) extra.add(m);
  for (const k of Object.keys(L)) {
    const m = normMac(k);
    if (m) extra.add(m);
  }
  for (const m of extra) if (!known.has(m)) out.push(build(m));
  return out.sort(byName);
}

export function detail(
  ctx: rt.RuntimeCtx,
  names: ClientNames,
  mac: string,
  marks: ClientMarks = {},
): ClientDetail | null {
  const c = list(ctx, names, marks).find((x) => x.mac === mac);
  if (!c) return null;
  const host = hosts(ctx.cfg.dhcp).find((h) => h.macs.includes(mac));
  const b = blocks(ctx.cfg.firewall)[mac];
  const l = limits(ctx.cfg.firewall)[mac12(mac)];
  return {
    ...c,
    sections: {
      ...(host ? { host: host.section } : {}),
      ...(b?.length ? { block: b.map((x) => x.section) } : {}),
      ...(l ? { limit: l.section } : {}),
    },
  };
}

export function checkName(name: unknown): string | null {
  if (name === undefined || name === null || name === '') return null;
  if (typeof name !== 'string') return 'bad-value';
  if (name.length > MAX_NAME) return 'too-long';
  // eslint-disable-next-line no-control-regex
  return /[\x00-\x1f\x7f]/.test(name) ? 'bad-value' : null;
}

export function dnsName(name: string | undefined): string | null {
  const s = (name ?? '')
    .replace(/[^A-Za-z0-9-]+/g, '-')
    .replace(/^-+/, '')
    .replace(/-+$/, '');
  return s ? s.slice(0, 63) : null;
}

export function fixedIpPlan(ctx: rt.RuntimeCtx, names: ClientNames, mac: string, ip: string | null): Plan {
  const H = hosts(ctx.cfg.dhcp);
  const own = H.filter((h) => h.macs.includes(mac));
  const client = list(ctx, names).find((c) => c.mac === mac);
  const who = client?.name ?? mac;
  if (!ip) {
    const withIp = own.filter((h) => h.ip);
    if (!withIp.length) return { fields: { ip: 'none' } };
    return {
      ops: withIp.map((h) =>
        h.section.startsWith('orbo_') && h.macs.length === 1
          ? { op: 'delete', config: 'dhcp', section: h.section }
          : { op: 'delete', config: 'dhcp', section: h.section, options: ['ip'] },
      ),
      label: `Remove fixed IP for ${who}`,
    };
  }
  if (ip4(ip) === null) return { fields: { ip: 'bad-value' } };
  const nets = networks(ctx);
  const net = networkOf(nets, ip);
  if (!net) return { fields: { ip: 'out-of-range' } };
  const cur = networkOf(nets, client?.ipv4);
  if (cur && cur.name !== net.name) return { fields: { ip: 'out-of-range' } };
  const n = ip4(ip)!;
  const base = (ip4(net.address)! & mask(net.mask)) >>> 0;
  if (n === base || ip === broadcast(net) || ip === net.address) return { fields: { ip: 'not-allowed' } };
  if (H.some((h) => h.ip === ip && !h.macs.includes(mac))) return { fields: { ip: 'exists' } };
  if (rt.leases(ctx).dhcp_leases.some((l) => l.ipaddr === ip && normMac(l.macaddr) !== mac))
    return { fields: { ip: 'in-use' } };
  const label = `Fixed IP ${ip} for ${who}`;
  if (own.length)
    return { ops: [{ op: 'set', config: 'dhcp', section: own[0]!.section, values: { ip } }], label };
  const dns = dnsName(client?.custom_name ?? client?.hostname);
  return {
    ops: [
      {
        op: 'add',
        config: 'dhcp',
        type: 'host',
        name: `orbo_${mac12(mac)}`,
        values: { mac, ip, ...(dns ? { name: dns } : {}) },
      },
    ],
    label,
  };
}

function wanZone(fw: UciConfig | undefined): string {
  const zones = sectionsOf(fw, 'zone').filter((z) => {
    const n = asList(z.network);
    return n.includes('wan') || n.includes('wan6');
  });
  return zones.length === 1 ? String(zones[0]!.name ?? zones[0]!['.name']) : '*';
}

export function blockPlan(ctx: rt.RuntimeCtx, names: ClientNames, mac: string): Plan {
  if (blocks(ctx.cfg.firewall)[mac]?.length) return { fields: { mac: 'exists' } };
  const who = list(ctx, names).find((c) => c.mac === mac)?.name ?? mac;
  return {
    ops: [
      {
        op: 'add',
        config: 'firewall',
        type: 'rule',
        name: `orbo_block_${mac12(mac)}`,
        values: {
          name: `Orbo: block ${who}`,
          src: '*',
          dest: wanZone(ctx.cfg.firewall),
          src_mac: mac,
          proto: 'all',
          target: 'REJECT',
        },
      },
    ],
    label: `Block ${who}`,
  };
}

export function unblockPlan(ctx: rt.RuntimeCtx, names: ClientNames, mac: string): Plan {
  const rules = blocks(ctx.cfg.firewall)[mac] ?? [];
  if (!rules.length) return { fields: { mac: 'none' } };
  const who = list(ctx, names).find((c) => c.mac === mac)?.name ?? mac;
  return {
    ops: rules.map((r): ChangeOp => {
      const rest = asList(ctx.cfg.firewall?.[r.section]?.src_mac).filter((m) => normMac(m) !== mac);
      return rest.length
        ? { op: 'set', config: 'firewall', section: r.section, values: { src_mac: rest } }
        : { op: 'delete', config: 'firewall', section: r.section };
    }),
    label: `Unblock ${who}`,
  };
}

const kbit = (v: unknown): number | null =>
  v === undefined || v === null
    ? 0
    : Number.isInteger(v) && (v as number) >= 0 && (v as number) <= LIMIT_MAX
      ? (v as number)
      : null;

export function limitPlan(
  ctx: rt.RuntimeCtx,
  names: ClientNames,
  mac: string,
  down: unknown,
  up: unknown,
): Plan {
  const d = kbit(down),
    u = kbit(up);
  const fields: Fields = {};
  if (d === null) fields.down = 'out-of-range';
  if (u === null) fields.up = 'out-of-range';
  if (Object.keys(fields).length) return { fields };
  const client = list(ctx, names).find((c) => c.mac === mac);
  const who = client?.name ?? mac;
  const cur = limits(ctx.cfg.firewall)[mac12(mac)];
  if (!d && !u) {
    if (!cur) return { fields: { mac: 'none' } };
    return {
      ops: [{ op: 'delete', config: 'firewall', section: cur.section }],
      label: `Remove speed limit for ${who}`,
    };
  }
  const ip = client?.fixed_ip ?? client?.ipv4;
  if (d && ip4(ip) === null) return { fields: { mac: 'no-address' } };
  const hex = (ip4(ip ?? '0.0.0.0') ?? 0).toString(16).padStart(8, '0');
  const path = `${LIMIT_DIR}/${mac12(mac)}-${hex}-${d}-${u}.nft`;
  const values = { type: 'nftables', position: 'chain-prepend', chain: 'forward', path, enabled: '1' };
  const mbps = (k: number) => String(k / 1000);
  const label = `Speed limit for ${who}: ${d ? `${mbps(d!)} Mbps down` : 'no download limit'}, ${u ? `${mbps(u!)} Mbps up` : 'no upload limit'}`;
  return {
    ops: cur
      ? [{ op: 'set', config: 'firewall', section: cur.section, values }]
      : [{ op: 'add', config: 'firewall', type: 'include', name: `orbo_limit_${mac12(mac)}`, values }],
    label,
  };
}

/** Network and broadcast address for Wake-on-LAN. */
export function wakeTarget(
  ctx: rt.RuntimeCtx,
  names: ClientNames,
  mac: string,
): { network: string; address: string } | null {
  const nets = networks(ctx);
  const c = list(ctx, names).find((x) => x.mac === mac);
  const net = networkOf(nets, c?.ipv4) ?? nets.find((n) => n.name === (c?.network ?? 'lan')) ?? nets[0];
  return net ? { network: net.name, address: broadcast(net) } : null;
}
