// Firewall screen (#49): read fw4 zones, forwardings, policies and rules from UCI into what the screen shows.
// Pure (no runes, no backend), so every reader is unit-tested; the edits are in ops.ts.
//
// Zones are matched by their `name` option, never by section name: OpenWrt's defaults are anonymous
// sections, Orbo's own are `orbo_<role>` (router/lib/orbo/ports.uc). Known names get friendly labels:
// wan → Internet, lan → Home, guest → Guest, iot → Smart home, wwan → Wi-Fi uplink, vpn → VPN (the WireGuard server),
// vpnc → VPN client.
//
// One "Internet" zone (#293): in router mode, every uplink zone (wan with wan2, wwan, any zone of an uplink
// network) is shown as one zone. Presentation only: the fw4 zones stay as they are, the edits go to every
// member zone (forwardings for each pair, the policy on each zone). In bridge mode (#232) and repeater mode
// (#182) the wwan zone is different in nature (open both ways, or the only uplink), so the zones stay apart.
import type { UciConfig, UciSection } from '$api';
import { t } from '$i18n';
import type { Role } from '$lib/components/RoleTag.svelte';
import type { IconName } from '$lib/icons';
import { isBridge, isRepeater } from '../internet/ops';

export type Configs = Partial<Record<string, UciConfig>>;
export type Policy = 'ACCEPT' | 'REJECT' | 'DROP';
export const POLICIES: Policy[] = ['ACCEPT', 'REJECT', 'DROP'];

export const opt = (s: UciSection | undefined, o: string): string | undefined => {
  const v = s?.[o];
  return typeof v === 'string' ? v : Array.isArray(v) ? v.join(' ') : undefined;
};
export const list = (s: UciSection | undefined, o: string): string[] => {
  const v = s?.[o];
  return Array.isArray(v) ? v.map(String) : typeof v === 'string' && v ? v.split(/\s+/) : [];
};
export const sectionsOf = (cfg: UciConfig | undefined, type?: string): UciSection[] =>
  Object.values(cfg ?? {})
    .filter((s) => !type || s['.type'] === type)
    .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));
export const enabled = (s: UciSection) => opt(s, 'enabled') !== '0';

const KNOWN: Record<string, { label: string; role: Role; icon: IconName; order: number }> = {
  wan: { label: 'firewall.zone.wan', role: 'wan', icon: 'internet', order: 0 },
  wwan: { label: 'firewall.zone.wwan', role: 'wan2', icon: 'wifi', order: 1 },
  lan: { label: 'firewall.zone.lan', role: 'lan', icon: 'home', order: 2 },
  guest: { label: 'firewall.zone.guest', role: 'guest', icon: 'guest', order: 3 },
  iot: { label: 'firewall.zone.iot', role: 'iot', icon: 'smart-home', order: 4 },
  // vpn (#54): the WireGuard server's zone and the VPN client tunnels' zone (router/lib/orbo/vpn.uc).
  vpn: { label: 'firewall.zone.vpn', role: 'off', icon: 'vpn', order: 5 },
  vpnc: { label: 'firewall.zone.vpnc', role: 'off', icon: 'vpn', order: 6 },
};

/** One fw4 zone behind a zone of this screen. */
export interface Member {
  name: string;
  section: string;
  input: Policy;
  output: Policy;
  forward: Policy;
}

export interface Zone {
  /** fw4 zone name (`option name`), what forwardings and rules refer to; the first member's when merged. */
  name: string;
  /** UCI section, what the ops edit. */
  section: string;
  label: string;
  role: Role;
  icon: IconName;
  /** Faces the internet (masquerading, or the wan/wwan zone). */
  internet: boolean;
  networks: string[];
  /** IPv4 subnets of its networks, e.g. `192.168.1.0/24`. */
  subnets: string[];
  input: Policy;
  output: Policy;
  forward: Policy;
  /** The fw4 zones it stands for: itself, or every uplink zone of the merged Internet zone (#293). */
  members: Member[];
}

/** The fw4 zone names a zone of this screen stands for (`name` itself when it is not one of `zones`). */
export function membersOf(zones: Zone[], name: string): string[] {
  return zones.find((z) => z.name === name)?.members.map((m) => m.name) ?? [name];
}

/** The zone of this screen that holds fw4 zone `name`. */
export const zoneOf = (zones: Zone[], name: string | undefined): Zone | undefined =>
  zones.find((z) => z.members.some((m) => m.name === name));

/** Every fw4 zone name of the internet zones (port forwards and the DMZ come from one of them). */
export const internetNames = (zones: Zone[]): Set<string> =>
  new Set(zones.filter((z) => z.internet).flatMap((z) => z.members.map((m) => m.name)));

/** Uplink networks: a zone holding one of them faces the internet through the router's own uplink. */
const UPLINK_NETS = new Set(['wan', 'wan6', 'wan2', 'wwan']);
const isUplink = (z: Zone) =>
  z.name === 'wan' || z.name === 'wwan' || z.networks.some((n) => UPLINK_NETS.has(n));

/** Router mode: neither bridge mode (#232) nor repeater mode (#182, the Wi-Fi uplink alone). */
export const routerMode = (cfg: Configs) => !isBridge(cfg) && !isRepeater(cfg);

const OPEN: Policy[] = ['DROP', 'REJECT', 'ACCEPT'];
/** The most open policy of the members: what can get through some uplink. */
const loosest = (ps: Policy[]): Policy => ps.reduce((a, b) => (OPEN.indexOf(b) > OPEN.indexOf(a) ? b : a));

export function policyOf(v: string | undefined, fallback: Policy): Policy {
  const p = v?.toUpperCase();
  return p === 'ACCEPT' || p === 'REJECT' || p === 'DROP' ? p : fallback;
}

/** `192.168.1.1/24` (or ipaddr + netmask) → `192.168.1.0/24`. */
export function subnetOf(s: UciSection | undefined): string | undefined {
  const raw = list(s, 'ipaddr')[0];
  if (!raw) return undefined;
  const [ip, bitsText] = raw.split('/');
  const mask = opt(s, 'netmask');
  const bits = bitsText
    ? +bitsText
    : mask
      ? mask.split('.').reduce((n, o) => n + (+o).toString(2).replace(/0/g, '').length, 0)
      : 32;
  const n = toInt(ip);
  if (n === undefined || !(bits >= 0 && bits <= 32)) return undefined;
  const net = bits === 0 ? 0 : (n & (~0 << (32 - bits))) >>> 0;
  return `${fromInt(net)}/${bits}`;
}

function toInt(ip: string | undefined): number | undefined {
  const p = ip?.split('.').map(Number);
  if (!p || p.length !== 4 || p.some((o) => !Number.isInteger(o) || o < 0 || o > 255)) return undefined;
  return ((p[0]! << 24) | (p[1]! << 16) | (p[2]! << 8) | p[3]!) >>> 0;
}
const fromInt = (n: number) => [24, 16, 8, 0].map((s) => (n >>> s) & 255).join('.');

export function inSubnet(ip: string, subnet: string): boolean {
  const [net, bits] = subnet.split('/');
  const a = toInt(ip);
  const b = toInt(net);
  if (a === undefined || b === undefined) return false;
  const m = +bits! === 0 ? 0 : ~0 << (32 - +bits!);
  return (a & m) >>> 0 === (b & m) >>> 0;
}

/** The zones in display order: Internet first, then Home, Guest, Smart home, then any other. */
export function readZones(cfg: Configs): Zone[] {
  const fw = cfg.firewall;
  const defaults = sectionsOf(fw, 'defaults')[0];
  const seen = new Set<string>();
  const zones: (Zone & { order: number })[] = [];
  for (const s of sectionsOf(fw, 'zone')) {
    const name = opt(s, 'name');
    if (!name || seen.has(name) || !enabled(s)) continue;
    seen.add(name);
    const k = KNOWN[name];
    const networks = list(s, 'network');
    zones.push({
      name,
      section: s['.name'],
      label: k ? t(k.label) : name,
      role: k?.role ?? 'off',
      icon: k?.icon ?? 'firewall',
      internet: name === 'wan' || name === 'wwan' || opt(s, 'masq') === '1',
      networks,
      subnets: networks.map((n) => subnetOf(cfg.network?.[n])).filter((x): x is string => !!x),
      input: policyOf(opt(s, 'input'), policyOf(opt(defaults, 'input'), 'DROP')),
      output: policyOf(opt(s, 'output'), policyOf(opt(defaults, 'output'), 'ACCEPT')),
      forward: policyOf(opt(s, 'forward'), policyOf(opt(defaults, 'forward'), 'DROP')),
      members: [],
      order: k?.order ?? 10 + zones.length,
    });
  }
  for (const z of zones)
    z.members = [{ name: z.name, section: z.section, input: z.input, output: z.output, forward: z.forward }];
  const sorted = zones.sort((a, b) => a.order - b.order);
  const uplinks = routerMode(cfg) ? sorted.filter(isUplink) : [];
  const merged = uplinks.length > 1 ? mergeUplinks(uplinks) : null;
  return sorted
    .filter((z) => !merged || !uplinks.includes(z) || z === uplinks[0])
    .map((z) => (merged && z === uplinks[0] ? merged : z))
    .map(({ order: _, ...z }) => z);
}

/** The uplink zones as one Internet zone (#293), named after the first (`wan` when there is one). */
function mergeUplinks(zs: (Zone & { order: number })[]): Zone & { order: number } {
  const first = zs[0]!;
  const members = zs.flatMap((z) => z.members);
  const uniq = (xs: string[]) => [...new Set(xs)];
  return {
    ...first,
    label: t('firewall.zone.wan'),
    role: 'wan',
    icon: 'internet',
    internet: true,
    networks: uniq(zs.flatMap((z) => z.networks)),
    subnets: uniq(zs.flatMap((z) => z.subnets)),
    input: loosest(members.map((m) => m.input)),
    output: loosest(members.map((m) => m.output)),
    forward: loosest(members.map((m) => m.forward)),
    members,
    order: 0,
  };
}

/* ── From × To ────────────────────────────────────────────────────────── */

export interface Reach {
  from: string;
  to: string;
  /** A forwarding lets every connection through. */
  allowed: boolean;
  /** Allowed by a wildcard (`*`) forwarding that this screen does not edit. */
  locked: boolean;
  /** Enabled `redirect` (port forward) sections from → to. */
  forwards: number;
  /** Enabled rules that let some traffic through (ACCEPT) or stop some (REJECT/DROP). */
  accepts: number;
  blocks: number;
}

export type CellState = 'allowed' | 'blocked' | 'forwards' | 'partial';

const matches = (v: string | undefined, zone: string) => v === zone || v === '*';

/** Zone a redirect goes to: its `dest`, else the zone whose subnet holds `dest_ip`. */
function redirectDest(s: UciSection, zones: Zone[]): string | undefined {
  const dest = opt(s, 'dest');
  if (dest) return dest;
  const ip = opt(s, 'dest_ip');
  return ip ? zones.find((z) => z.subnets.some((n) => inSubnet(ip, n)))?.name : undefined;
}

/**
 * From → To, both zones of this screen. For the merged Internet zone (#293) every member counts: allowed
 * when a forwarding lets some uplink through (the risky reading for Internet → Home).
 */
export function reach(cfg: Configs, zones: Zone[], from: string, to: string): Reach {
  const fw = cfg.firewall;
  const F = membersOf(zones, from);
  const T = membersOf(zones, to);
  const inF = (v: string | undefined) => F.some((n) => matches(v, n));
  const inT = (v: string | undefined) => T.some((n) => matches(v, n));
  const fwd = sectionsOf(fw, 'forwarding').filter(
    (s) => enabled(s) && inF(opt(s, 'src')) && inT(opt(s, 'dest')),
  );
  const exact = fwd.some((s) => F.includes(opt(s, 'src') ?? '') && T.includes(opt(s, 'dest') ?? ''));
  const forwards = sectionsOf(fw, 'redirect').filter((s) => {
    const dest = redirectDest(s, zones);
    return (
      enabled(s) &&
      (opt(s, 'target') ?? 'DNAT').toUpperCase() === 'DNAT' &&
      F.includes(opt(s, 'src') ?? 'wan') &&
      dest !== undefined &&
      T.includes(dest)
    );
  }).length;
  const rules = sectionsOf(fw, 'rule').filter((s) => enabled(s) && inF(opt(s, 'src')) && inT(opt(s, 'dest')));
  const target = (s: UciSection) => (opt(s, 'target') ?? 'DROP').toUpperCase();
  return {
    from,
    to,
    allowed: fwd.length > 0,
    locked: fwd.length > 0 && !exact,
    forwards,
    accepts: rules.filter((s) => target(s) === 'ACCEPT').length,
    blocks: rules.filter((s) => target(s) === 'REJECT' || target(s) === 'DROP').length,
  };
}

export function cellState(r: Reach): CellState {
  if (r.allowed) return 'allowed';
  if (r.forwards) return 'forwards';
  if (r.accepts) return 'partial';
  return 'blocked';
}

export interface Matrix {
  /** Rows: local zones first, then the internet ones (as on the board). */
  rows: Zone[];
  /** Columns: internet zones first, then the local ones. */
  cols: Zone[];
  get(from: string, to: string): Reach;
}

export function matrix(cfg: Configs, zones: Zone[]): Matrix {
  const local = zones.filter((z) => !z.internet);
  const net = zones.filter((z) => z.internet);
  const cache = new Map<string, Reach>();
  return {
    rows: [...local, ...net],
    cols: [...net, ...local],
    get(from, to) {
      const k = `${from}>${to}`;
      let r = cache.get(k);
      if (!r) cache.set(k, (r = reach(cfg, zones, from, to)));
      return r;
    },
  };
}

/* ── plain-language reachability ──────────────────────────────────────── */

export interface Flow {
  from: Zone;
  to: Zone;
  state: CellState;
  verdict: string;
  why: string;
  tone: 'success' | 'warning' | 'danger' | 'neutral';
}

/**
 * The sentences under the zone tiles: what Home can reach, who can reach Home, and side networks
 * that are cut off from the internet. Without a `lan` zone, every pair.
 */
export function flows(cfg: Configs, zones: Zone[]): Flow[] {
  const m = matrix(cfg, zones);
  const home = zones.find((z) => z.name === 'lan');
  const wan = zones.find((z) => z.name === 'wan') ?? zones.find((z) => z.internet);
  const pairs: [Zone, Zone][] = [];
  const add = (a?: Zone, b?: Zone) => {
    if (a && b && a !== b && !pairs.some(([x, y]) => x === a && y === b)) pairs.push([a, b]);
  };
  if (home) {
    add(home, wan);
    for (const z of zones) if (!z.internet && m.get(home.name, z.name).allowed) add(home, z);
    for (const z of zones) if (!z.internet) add(z, home);
    for (const z of zones) if (!z.internet && wan && !m.get(z.name, wan.name).allowed) add(z, wan);
    add(wan, home);
  } else {
    for (const a of zones) for (const b of zones) add(a, b);
  }
  return pairs.map(([from, to]) => describe(from, to, m.get(from.name, to.name)));
}

function describe(from: Zone, to: Zone, r: Reach): Flow {
  const p = { from: from.label, to: to.label, count: r.forwards || r.accepts };
  const state = cellState(r);
  const allowed = state === 'allowed';
  const verdict = t(allowed ? 'firewall.flow.allowed' : 'firewall.flow.blocked', p);
  let why: string;
  let tone: Flow['tone'] = allowed ? 'success' : 'danger';
  if (from.internet && !to.internet) {
    // Into the home from the internet: allowed is the risky case.
    tone = allowed ? 'danger' : 'success';
    why = allowed
      ? t('firewall.why.inOpen', p)
      : t(
          r.forwards === 1
            ? 'firewall.why.inForward'
            : r.forwards
              ? 'firewall.why.inForwards'
              : 'firewall.why.inClosed',
          p,
        );
  } else if (to.internet) {
    why = allowed
      ? t(from.name === 'lan' ? 'firewall.why.lanOut' : 'firewall.why.out', p)
      : t('firewall.why.offline', p);
    if (!allowed) tone = 'warning';
  } else if (from.name === 'lan') {
    why = t(
      allowed ? (to.name === 'iot' ? 'firewall.why.lanIot' : 'firewall.why.lanTo') : 'firewall.why.lanNot',
      p,
    );
    if (!allowed) tone = 'neutral';
  } else if (to.name === 'lan' && from.name === 'vpn' && allowed) {
    // vpn (#54): the WireGuard server exists to let your own devices reach home from outside.
    why = t('firewall.why.vpnLan', p);
  } else if (to.name === 'lan') {
    why = allowed
      ? t('firewall.why.toLan', p)
      : t(
          from.name === 'guest'
            ? 'firewall.why.guestLan'
            : from.name === 'iot'
              ? 'firewall.why.iotLan'
              : 'firewall.why.notLan',
          p,
        );
    if (allowed) tone = 'warning';
    else tone = 'success';
  } else {
    why = t(allowed ? 'firewall.why.can' : 'firewall.why.cannot', p);
    if (!allowed) tone = 'neutral';
  }
  if (!allowed && !from.internet && r.accepts)
    why += ` ${t(r.accepts === 1 ? 'firewall.why.exceptRule' : 'firewall.why.exceptRules', { count: r.accepts })}`;
  if (allowed && r.blocks)
    why += ` ${t(r.blocks === 1 ? 'firewall.why.blockRule' : 'firewall.why.blockRules', { count: r.blocks })}`;
  return { from, to, state, verdict, why, tone };
}

/* ── lockout and exposure ─────────────────────────────────────────────── */

/**
 * The zone this browser reaches the router through: the zone of the network whose subnet holds the
 * address in the URL. A host name (or anything else) is assumed to come from Home (`lan`).
 */
export function browserZone(zones: Zone[], hostname: string): Zone | undefined {
  const byIp = zones.find((z) => z.subnets.some((n) => inSubnet(hostname, n)));
  return byIp ?? zones.find((z) => z.name === 'lan');
}

export type Risk = 'lockout' | 'exposed' | null;

/** What a new policy for `zone` could do: cut this browser off, or open the router to the internet. */
export function policyRisk(zone: Zone, input: Policy, browser: Zone | undefined): Risk {
  if (browser?.name === zone.name && zone.input === 'ACCEPT' && input !== 'ACCEPT') return 'lockout';
  if (zone.internet && zone.input !== 'ACCEPT' && input === 'ACCEPT') return 'exposed';
  return null;
}

/* ── rules managed in LuCI ────────────────────────────────────────────── */

/** Rules from OpenWrt's default /etc/config/firewall. */
export const BUILTIN = new Set([
  'Allow-DHCP-Renew',
  'Allow-Ping',
  'Allow-IGMP',
  'Allow-DHCPv6',
  'Allow-MLD',
  'Allow-ICMPv6-Input',
  'Allow-ICMPv6-Forward',
  'Allow-IPSec-ESP',
  'Allow-ISAKMP',
]);

export interface RuleRow {
  /** UCI section name (the search entry's `rule-<section>` field). */
  section: string;
  name: string;
  enabled: boolean;
  origin: 'builtin' | 'orbo' | 'custom';
  action: 'allow' | 'block' | 'other';
  /** "Guest → Router · TCP/UDP port 53 67 · on a schedule · 2 devices" */
  summary: string;
}

const zoneLabel = (zones: Zone[], name: string | undefined) =>
  name === '*' ? t('firewall.rule.anyZone') : (zoneOf(zones, name)?.label ?? name);

export function readRules(cfg: Configs, zones: Zone[]): RuleRow[] {
  return sectionsOf(cfg.firewall, 'rule').map((s) => {
    const name = opt(s, 'name') ?? s['.name'];
    const target = (opt(s, 'target') ?? 'DROP').toUpperCase();
    const src = opt(s, 'src');
    const dest = opt(s, 'dest');
    const parts: string[] = [];
    const from = src ? zoneLabel(zones, src) : t('firewall.rule.router');
    const to = dest ? zoneLabel(zones, dest) : t('firewall.rule.router');
    parts.push(`${from} → ${to}`);
    const proto = list(s, 'proto')
      .filter((p) => p !== 'all')
      .map((p) => (p === 'icmp' && opt(s, 'family') === 'ipv6' ? 'ICMPv6' : p.toUpperCase()));
    const port = opt(s, 'dest_port');
    if (proto.length || port)
      parts.push([proto.join('/'), port ? t('firewall.rule.port', { port }) : ''].filter(Boolean).join(' '));
    if (opt(s, 'weekdays') || opt(s, 'start_time') || opt(s, 'monthdays'))
      parts.push(t('firewall.rule.schedule'));
    const macs = list(s, 'src_mac').length;
    const ips = list(s, 'src_ip').length;
    if (macs + ips)
      parts.push(
        t(macs + ips === 1 ? 'firewall.rule.device' : 'firewall.rule.devices', { count: macs + ips }),
      );
    return {
      section: s['.name'],
      name,
      enabled: enabled(s),
      origin: s['.name'].startsWith('orbo_') ? 'orbo' : BUILTIN.has(name) ? 'builtin' : 'custom',
      action: target === 'ACCEPT' ? 'allow' : target === 'REJECT' || target === 'DROP' ? 'block' : 'other',
      summary: parts.join(' · '),
    };
  });
}

/** Other things only LuCI edits, for the note under the rules. */
export function luciOnly(cfg: Configs): { nat: number; ipsets: number; includes: number } {
  const n = (type: string) => sectionsOf(cfg.firewall, type).length;
  return { nat: n('nat'), ipsets: n('ipset'), includes: n('include') };
}

/* ── advanced details ─────────────────────────────────────────────────── */

const quote = (v: string) => `'${v.replace(/'/g, `'\\''`)}'`;

/** Sections as /etc/config text (anonymous sections without a name). */
export function uciText(sections: (UciSection | undefined)[]): string {
  return sections
    .filter((s): s is UciSection => !!s)
    .map((s) => {
      const head = `config ${s['.type']}${s['.anonymous'] ? '' : ` ${quote(s['.name'])}`}`;
      const lines = Object.entries(s)
        .filter(([k]) => !k.startsWith('.'))
        .flatMap(([k, v]) =>
          Array.isArray(v) ? v.map((x) => `\tlist ${k} ${quote(x)}`) : [`\toption ${k} ${quote(String(v))}`],
        );
      return [head, ...lines].join('\n');
    })
    .join('\n\n');
}
