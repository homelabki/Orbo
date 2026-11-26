// Port forwarding (#50): fw4 `redirect` sections from an internet zone with target DNAT, the devices they
// can point at, conflict checks and the UCI ops. Pure (no runes, no backend), unit-tested.
//
// - A port forward is a `redirect` whose `src` is an internet zone (wan, wwan, a masquerading zone),
//   target DNAT (the default) and with an external port (`src_dport`). One without `src_dport` sends every
//   port: that is a DMZ (#51), not listed here.
// - Sections LuCI made are kept intact: an edit sets only the options this screen manages and that changed
//   (name, proto, src_dport, dest, dest_ip, dest_port), never touches the others (src_ip, reflection, …).
// - New forwards are `orbo_pf_<name>` sections, so a user's own are never clobbered.
// - Turning one on deletes `enabled` (fw4's default is on), turning it off sets `enabled '0'`, as LuCI does.
import type { ChangeOp, DhcpLease, HostHints, UciSection, UciValue } from '$api';
import { t } from '$i18n';
import { enabled, inSubnet, list, opt, sectionsOf, type Configs, type Zone } from './model';

export type Proto = 'tcp' | 'udp' | 'tcpudp';
export const PROTOS: Proto[] = ['tcp', 'udp', 'tcpudp'];

export interface Forward {
  section: string;
  name: string;
  enabled: boolean;
  /** Protocols as fw4 lists them (`tcp`, `udp`, …), lower case. */
  protos: string[];
  /** One of the three this screen edits, or null for anything else (e.g. `icmp`), which edits keep. */
  proto: Proto | null;
  /** Zone the traffic comes from (`src`). */
  src: string;
  /** External port or range as written, `8000-8010`. */
  ext: string;
  destIp: string;
  /** Internal port; defaults to the external one. */
  destPort: string;
}

/** fw4 protocol lists: `tcp udp`, `tcpudp`, `all`, absent (= tcp udp for redirects). */
export function protosOf(s: UciSection | undefined, option = 'proto'): string[] {
  const raw = list(s, option).map((p) => p.toLowerCase());
  const out = new Set<string>();
  for (const p of raw.length ? raw : ['tcp', 'udp']) {
    if (p === 'tcpudp') out.add('tcp').add('udp');
    else out.add(p);
  }
  return [...out];
}

export function protoOf(protos: string[]): Proto | null {
  const k = [...protos].sort().join(' ');
  return k === 'tcp' ? 'tcp' : k === 'udp' ? 'udp' : k === 'tcp udp' ? 'tcpudp' : null;
}

const PROTO_LIST: Record<Proto, string[]> = { tcp: ['tcp'], udp: ['udp'], tcpudp: ['tcp', 'udp'] };

export function protoLabel(protos: string[]): string {
  const p = protoOf(protos);
  return p === 'tcpudp' ? 'TCP/UDP' : protos.map((x) => x.toUpperCase()).join('/');
}

const isDnat = (s: UciSection) => (opt(s, 'target') ?? 'DNAT').toUpperCase() === 'DNAT';

/** Port forwards in section order (what the table lists). */
export function readForwards(cfg: Configs, zones: Zone[]): Forward[] {
  const internet = new Set(zones.filter((z) => z.internet).map((z) => z.name));
  return sectionsOf(cfg.firewall, 'redirect')
    .filter((s) => isDnat(s) && internet.has(opt(s, 'src') ?? '') && !!opt(s, 'src_dport'))
    .map((s) => {
      const protos = protosOf(s);
      const ext = opt(s, 'src_dport')!;
      return {
        section: s['.name'],
        name: opt(s, 'name') ?? s['.name'],
        enabled: enabled(s),
        protos,
        proto: protoOf(protos),
        src: opt(s, 'src')!,
        ext,
        destIp: opt(s, 'dest_ip') ?? '',
        destPort: opt(s, 'dest_port') ?? ext,
      };
    });
}

/* ── ports ─────────────────────────────────────────────────────────────── */

export type Range = [number, number];

/** `80`, `8000-8010` (or `8000:8010`) → [from, to]; null when not a valid port or range. */
export function parsePorts(v: string): Range | null {
  const m = /^\s*(\d{1,5})\s*(?:[-:]\s*(\d{1,5})\s*)?$/.exec(v);
  if (!m) return null;
  const a = +m[1]!;
  const b = m[2] === undefined ? a : +m[2];
  return a >= 1 && b <= 65535 && a <= b ? [a, b] : null;
}

/** Every port and range in a fw4 port list (`53 67`, `8000-8010`); invalid entries are skipped. */
export function portList(v: string | undefined): Range[] {
  return (v ?? '')
    .split(/[\s,]+/)
    .filter(Boolean)
    .map(parsePorts)
    .filter((r): r is Range => !!r);
}

const overlaps = (a: Range, b: Range) => a[0] <= b[1] && b[0] <= a[1];
const fmt = (r: Range) => (r[0] === r[1] ? `${r[0]}` : `${r[0]}-${r[1]}`);

/* ── devices ───────────────────────────────────────────────────────────── */

export interface Device {
  ip: string;
  name: string;
  mac?: string;
  /** Seen in the DHCP leases or host hints now. */
  online: boolean;
  /** Has a fixed address (a dhcp `host` section). */
  fixed: boolean;
}

/**
 * Devices a forward can point at: DHCP leases, host hints and fixed addresses, IPv4 in a local zone,
 * sorted by name. Names: the fixed address's name, else the lease host name, else the hint.
 */
export function readDevices(
  cfg: Configs,
  zones: Zone[],
  leases: DhcpLease[] = [],
  hints: HostHints = {},
): Device[] {
  const local = zones.filter((z) => !z.internet).flatMap((z) => z.subnets);
  const byIp = new Map<string, Device>();
  const put = (ip: string | undefined, d: Omit<Device, 'ip'>) => {
    if (!ip || !local.some((n) => inSubnet(ip, n))) return;
    const cur = byIp.get(ip);
    byIp.set(ip, {
      ip,
      name: cur?.name || d.name,
      mac: cur?.mac ?? d.mac,
      online: !!cur?.online || d.online,
      fixed: !!cur?.fixed || d.fixed,
    });
  };
  for (const h of sectionsOf(cfg.dhcp, 'host'))
    put(opt(h, 'ip'), { name: opt(h, 'name') ?? '', mac: list(h, 'mac')[0], online: false, fixed: true });
  for (const l of leases)
    put(l.ipaddr, { name: l.hostname ?? '', mac: l.macaddr, online: true, fixed: false });
  for (const [mac, h] of Object.entries(hints))
    for (const ip of h.ipaddrs ?? []) put(ip, { name: h.name ?? '', mac, online: true, fixed: false });
  return [...byIp.values()]
    .map((d) => ({ ...d, name: d.name || d.ip }))
    .sort((a, b) => a.name.localeCompare(b.name) || a.ip.localeCompare(b.ip, undefined, { numeric: true }));
}

/* ── the add / edit dialog ─────────────────────────────────────────────── */

export interface Draft {
  name: string;
  proto: Proto;
  ext: string;
  destIp: string;
  /** Blank: the same as the external port. */
  destPort: string;
  enabled: boolean;
}

export interface Preset {
  id: string;
  name: string;
  proto: Proto;
  port: string;
}

/** Common services; the label key is `firewall.pf.preset.<id>`. */
export const PRESETS: Preset[] = [
  { id: 'web', name: 'Web server', proto: 'tcp', port: '80' },
  { id: 'https', name: 'Secure web server', proto: 'tcp', port: '443' },
  { id: 'ssh', name: 'SSH', proto: 'tcp', port: '22' },
  { id: 'minecraft', name: 'Minecraft server', proto: 'tcp', port: '25565' },
  { id: 'plex', name: 'Plex', proto: 'tcp', port: '32400' },
  { id: 'rdp', name: 'Remote desktop', proto: 'tcp', port: '3389' },
];

export const draftOf = (f: Forward): Draft => ({
  name: f.name,
  proto: f.proto ?? 'tcpudp',
  ext: f.ext,
  destIp: f.destIp,
  destPort: f.destPort === f.ext ? '' : f.destPort,
  enabled: f.enabled,
});

export const IPV4 = /^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/;

/** Field errors keyed `name`, `ext`, `destIp`, `destPort` (values are `firewall.pf.err.<code>`). */
export function validate(d: Draft, zones: Zone[]): Record<string, string> {
  const e: Record<string, string> = {};
  if (!d.name.trim()) e.name = 'required';
  else if (d.name.trim().length > 64) e.name = 'tooLong';
  const ext = d.ext.trim() ? parsePorts(d.ext) : null;
  if (!d.ext.trim()) e.ext = 'required';
  else if (!ext) e.ext = 'port';
  if (!d.destIp.trim()) e.destIp = 'device';
  else if (!IPV4.test(d.destIp.trim())) e.destIp = 'ip';
  else if (!zoneOfIp(zones, d.destIp.trim())) e.destIp = 'local';
  if (d.destPort.trim()) {
    const p = parsePorts(d.destPort);
    if (!p) e.destPort = 'port';
    else if (ext && p[0] !== p[1] && p[1] - p[0] !== ext[1] - ext[0]) e.destPort = 'range';
  }
  return e;
}

/** The local zone whose subnet holds `ip`. */
export function zoneOfIp(zones: Zone[], ip: string): Zone | undefined {
  return zones.find((z) => !z.internet && z.subnets.some((n) => inSubnet(ip, n)));
}

/* ── conflicts ─────────────────────────────────────────────────────────── */

export type Conflict =
  | { kind: 'forward'; name: string; proto: string; ports: string }
  | { kind: 'service'; name: string; proto: string; ports: string };

/**
 * Why `want` cannot be on: another enabled forward from the same zone with a shared protocol and an
 * overlapping external port, or a port the router itself answers from that zone (an enabled ACCEPT
 * `rule` with `src` and no `dest`, e.g. WireGuard's listen port or Orbo opened to the internet), which
 * the forward would take away. `self` is the section being edited.
 */
export function conflict(
  cfg: Configs,
  zones: Zone[],
  want: { src: string; protos: string[]; ext: string },
  self?: string,
): Conflict | null {
  const range = parsePorts(want.ext);
  if (!range) return null;
  const shared = (protos: string[]) => protos.filter((p) => want.protos.includes(p));
  for (const f of readForwards(cfg, zones)) {
    if (f.section === self || !f.enabled || f.src !== want.src) continue;
    const p = shared(f.protos);
    const hit = portList(f.ext).find((r) => overlaps(r, range));
    if (p.length && hit) return { kind: 'forward', name: f.name, proto: protoLabel(p), ports: fmt(hit) };
  }
  for (const s of sectionsOf(cfg.firewall, 'rule')) {
    if (!enabled(s) || opt(s, 'src') !== want.src || opt(s, 'dest')) continue;
    // A port forward is IPv4 DNAT: rules for IPv6 only never meet it (upnp (#51)).
    if (opt(s, 'family') === 'ipv6') continue;
    if ((opt(s, 'target') ?? 'DROP').toUpperCase() !== 'ACCEPT') continue;
    const p = shared(protosOf(s).filter((x) => x === 'tcp' || x === 'udp' || x === 'all'));
    const all = protosOf(s).includes('all');
    const hit = portList(opt(s, 'dest_port')).find((r) => overlaps(r, range));
    if ((p.length || all) && hit)
      return {
        kind: 'service',
        name: opt(s, 'name') ?? s['.name'],
        proto: protoLabel(p.length ? p : want.protos),
        ports: fmt(hit),
      };
  }
  return null;
}

/** The fix-it message for a conflict. */
export function conflictText(c: Conflict): string {
  return t(c.kind === 'forward' ? 'firewall.pf.conflict.forward' : 'firewall.pf.conflict.service', c);
}

/* ── ops ───────────────────────────────────────────────────────────────── */

const slug = (s: string) =>
  s
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '_')
    .replace(/^_+|_+$/g, '')
    .slice(0, 24) || 'forward';

/** A free `orbo_pf_<name>` section name. */
export function sectionName(cfg: Configs, name: string): string {
  const fw = cfg.firewall ?? {};
  const base = `orbo_pf_${slug(name)}`;
  if (!fw[base]) return base;
  for (let i = 2; ; i++) if (!fw[`${base}_${i}`]) return `${base}_${i}`;
}

function values(d: Draft, zones: Zone[]): Record<string, UciValue> {
  const ip = d.destIp.trim();
  const ext = d.ext.trim().replace(':', '-');
  const p = PROTO_LIST[d.proto];
  return {
    name: d.name.trim(),
    proto: p.length === 1 ? p[0]! : p,
    src_dport: ext,
    dest: zoneOfIp(zones, ip)?.name ?? 'lan',
    dest_ip: ip,
    dest_port: d.destPort.trim().replace(':', '-') || ext,
  };
}

/** Ops that add a new port forward from `src` (default `wan`). */
export function addOps(cfg: Configs, zones: Zone[], d: Draft, src = 'wan'): ChangeOp[] {
  const v: Record<string, UciValue> = { ...values(d, zones), src, target: 'DNAT' };
  if (!d.enabled) v.enabled = '0';
  return [{ op: 'add', config: 'firewall', type: 'redirect', name: sectionName(cfg, d.name), values: v }];
}

const same = (a: UciValue | undefined, b: UciValue) =>
  (Array.isArray(a) ? a.join(' ') : a) === (Array.isArray(b) ? b.join(' ') : b);

/** Ops that change only what differs; the proto is kept when it is one this screen cannot show. */
export function editOps(cfg: Configs, zones: Zone[], f: Forward, d: Draft): ChangeOp[] {
  const s = cfg.firewall?.[f.section];
  if (!s) return [];
  const next = values(d, zones);
  if (f.proto === null || f.proto === d.proto) delete next.proto;
  else if (s.proto === undefined && d.proto === 'tcpudp') delete next.proto;
  // Keep what LuCI wrote when it means the same: dest_port absent = the external port.
  if (s.dest_port === undefined && next.dest_port === next.src_dport) delete next.dest_port;
  if (s.dest === undefined && zoneOfIp(zones, d.destIp.trim()) === zoneOfIp(zones, f.destIp))
    delete next.dest;
  const changed = Object.fromEntries(
    Object.entries(next).filter(([k, v]) => !same(s[k] as UciValue | undefined, v)),
  );
  const ops: ChangeOp[] = [];
  if (Object.keys(changed).length)
    ops.push({ op: 'set', config: 'firewall', section: f.section, values: changed });
  if (d.enabled !== f.enabled) ops.push(...toggleOps(f, d.enabled));
  return ops;
}

export function toggleOps(f: Forward, on: boolean): ChangeOp[] {
  if (on === f.enabled) return [];
  return on
    ? [{ op: 'delete', config: 'firewall', section: f.section, options: ['enabled'] }]
    : [{ op: 'set', config: 'firewall', section: f.section, values: { enabled: '0' } }];
}

export const removeOps = (f: Forward): ChangeOp[] => [
  { op: 'delete', config: 'firewall', section: f.section },
];
