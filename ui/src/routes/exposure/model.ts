// What's open (#396): everything reachable from the Internet, read from the router's own configuration and
// live state, with an opinion on each. Pure (no runes, no backend), unit-tested. Nothing outside is asked.
//
// How fw4 decides, and so what is looked at (firewall4 ruleset.uc and fw4.uc):
// - a connection from an uplink goes through the rules of its zone, then the rules from any zone (`src *`),
//   then the zone's `input` policy (to the router) or the global `forward` policy (to a device);
// - `redirect` sections (port forwards, DMZ) are IPv4 in practice; one from `*` is refused by fw4;
// - IPv6 devices have public addresses: a rule or a `forwarding` from an uplink zone to a local zone is
//   enough to reach them. Over IPv4 the same rule reaches nothing (masquerading).
// Blocking rules are not subtracted: an entry can be less open than it says, never more.
// A source that could not be read is in `unknown`, so the screen never says "nothing" on half the facts.
import type {
  ChangeOp,
  DhcpLease,
  ExposureStatus,
  HostHints,
  NetworkInterface,
  TailscaleStatus,
  UciSection,
  UpnpStatus,
} from '$api';
import { t } from '$i18n';
import { portList, protoLabel, protosOf, readDevices, type Range } from '../firewall/forwards';
import { BUILTIN, list, opt, policyOf, readZones, sectionsOf, zoneOf, type Configs } from '../firewall/model';
import { modeOf, type RouterMode } from '../internet/mode';

export interface Sources {
  /** `firewall`, `network`, `orbo`, `wireless`, `dhcp`, `upnpd`, staged changes included. */
  cfg: Configs;
  /** The live sources: undefined when they could not be read. */
  ifaces?: NetworkInterface[];
  exposure?: ExposureStatus;
  upnp?: UpnpStatus;
  tailscale?: TailscaleStatus;
  leases?: DhcpLease[];
  hints?: HostHints;
}

/** `close`: close it; `check`: look at it; `fine`; `normal`: OpenWrt needs it, opens nothing. */
export type Verdict = 'close' | 'check' | 'fine' | 'normal';
export type Kind = 'policy' | 'forward' | 'dmz' | 'upnp' | 'rule' | 'vpn' | 'tailscale';

export interface Item {
  id: string;
  kind: Kind;
  title: string;
  /** "TCP port 443", or empty for everything. */
  ports: string;
  /** Where it leads: a device, the router, every device of a zone. */
  target: string;
  /** Who opened it. */
  who: string;
  family?: 'IPv4' | 'IPv6';
  verdict: Verdict;
  why: string;
  /** Closing it through safe apply. */
  close?: ChangeOp[];
  /** The screen that manages it. */
  link?: { path: string; label: string };
}

export type LineState = 'public' | 'cgnat' | 'private' | 'none';
export interface Line {
  id: string;
  name: string;
  state: LineState;
  address?: string;
  ipv6: boolean;
}

export type Unknown = 'firewall' | 'files' | 'upnp' | 'tailscale' | 'lines';

export interface Report {
  mode: RouterMode;
  /** False: this device does not stand between the Internet and the home (mode, or no uplink). */
  applies: boolean;
  /** fw4's rules are not loaded: everything is open, whatever the list says. */
  firewallOff: boolean;
  lines: Line[];
  /** Close it first, then check, then fine. */
  items: Item[];
  normal: Item[];
  /** Entries that are turned off. */
  off: { id: string; name: string }[];
  unknown: Unknown[];
  /** Firewall files Orbo does not read. */
  files: string[];
}

/* ── uplinks ───────────────────────────────────────────────────────────── */

const UPLINK_NAME = /^w?wan\d*(_?6)?$/;
/** Protocols only an uplink uses; plain `dhcp` too, except on the LAN itself. */
const UPLINK_PROTO =
  /^(dhcp|dhcpv6|ppp|pppoe|pppoa|pptp|l2tp|3g|qmi|mbim|ncm|wwan|modemmanager|dslite|map|464xlat|6in4|6to4|6rd)$/;
const NOT_UPLINK = new Set(['lan', 'guest', 'iot', 'satellite', 'loopback']);

const isOn = (s: UciSection) => !['0', 'off', 'false', 'no'].includes(opt(s, 'enabled') ?? '1');
const isUplink = (name: string, s?: UciSection) =>
  UPLINK_NAME.test(name) || (!NOT_UPLINK.has(name) && UPLINK_PROTO.test(opt(s, 'proto') ?? ''));

/** The configured uplink networks that are not turned off. */
function uplinkNets(cfg: Configs): string[] {
  return sectionsOf(cfg.network, 'interface')
    .filter((s) => opt(s, 'disabled') !== '1' && isUplink(s['.name'], s))
    .map((s) => s['.name']);
}

const deviceOf = (cfg: Configs, ifaces: NetworkInterface[] | undefined, net: string): string | undefined => {
  const live = ifaces?.find((i) => i.interface === net)?.l3_device;
  if (live) return live;
  const d = opt(cfg.network?.[net], 'device');
  return d?.startsWith('@') ? deviceOf(cfg, ifaces, d.slice(1)) : d;
};

const ipv4 = (ip: string): number[] | null => {
  const p = ip.split('.').map(Number);
  return p.length === 4 && p.every((n) => Number.isInteger(n) && n >= 0 && n <= 255) ? p : null;
};

/**
 * What an uplink's own IPv4 address says: 100.64.0.0/10 is carrier-grade NAT (RFC 6598), 192.0.0.0/24 the
 * router's end of DS-Lite or 464XLAT (the provider's NAT too); a private address means another router in
 * front, the provider's box or the provider itself.
 */
export function addressKind(ip: string | undefined): LineState {
  const p = ip ? ipv4(ip) : null;
  if (!p) return 'none';
  const [a, b, c] = p as [number, number, number, number];
  if ((a === 100 && b >= 64 && b < 128) || (a === 192 && b === 0 && c === 0)) return 'cgnat';
  if (a === 10 || (a === 172 && b >= 16 && b < 32) || (a === 192 && b === 168)) return 'private';
  return a === 0 || a === 127 || (a === 169 && b === 254) ? 'none' : 'public';
}

const isGlobal6 = (a: string) => /^[23][0-9a-f]{3}:/i.test(a);

/** One line per uplink; its IPv6 sibling (`wan6`) and netifd's own children (`wan_4`) count with it. */
function readLines(cfg: Configs, nets: string[], ifaces: NetworkInterface[]): Line[] {
  const base = (n: string) => {
    const b = n.replace(/_?6$/, '');
    return nets.includes(b) ? b : n;
  };
  const ids = [...new Set(nets.map(base))];
  return ids.map((id) => {
    const mine = ifaces.filter(
      (i) =>
        i.up && nets.some((n) => base(n) === id && (i.interface === n || i.interface.startsWith(`${n}_`))),
    );
    // MAP gives a public address shared between homes: only some ports are this line's.
    const v4 = mine.flatMap((i) =>
      i['ipv4-address'].map((a) => ({
        address: a.address,
        state: i.proto === 'map' ? ('cgnat' as const) : addressKind(a.address),
      })),
    );
    const best = v4.find((a) => a.state === 'public') ??
      v4.find((a) => a.state !== 'none') ?? { state: 'none' as const };
    return {
      id,
      name:
        opt(cfg.orbo?.[id], 'name') ??
        (['wan', 'wan2', 'wwan'].includes(id) ? t(`internet.uplink.${id}`) : id),
      ...best,
      ipv6: mine.some((i) =>
        [...i['ipv6-address'], ...(i['ipv6-prefix'] ?? [])].some((a) => isGlobal6(a.address)),
      ),
    };
  });
}

/* ── opinions ──────────────────────────────────────────────────────────── */

const ALL: Range = [1, 65535];
const WIDE = 100;

/** Services that must not face the Internet: attacked all the time, or without any sign-in. */
const DANGER: [string, number[]][] = [
  ['Telnet', [23, 2323]],
  ['Windows file sharing (SMB)', [135, 137, 138, 139, 445]],
  ['NFS', [111, 2049]],
  ['Remote Desktop (RDP)', [3389]],
  ['VNC', [5900, 5901, 5902]],
  ['Android debugging (ADB)', [5555]],
  ['Docker', [2375]],
  ['MySQL', [3306]],
  ['PostgreSQL', [5432]],
  ['SQL Server', [1433]],
  ['Redis', [6379]],
  ['MongoDB', [27017]],
  ['Elasticsearch', [9200]],
  ['Memcached', [11211]],
  ['SNMP', [161]],
  ['UPnP', [1900]],
  ['Printer', [515, 631, 9100]],
];
/** Fine in good hands: a sign-in that is guessed at all day, or an unencrypted page. */
const CAUTION: [string, number[]][] = [
  ['SSH', [22, 2222]],
  ['FTP', [21]],
];
const PLAIN = [80, 8000, 8080, 554];
/** The router's own services: sign-in pages, SSH, terminal, DNS. */
const ROUTER = [22, 53, 80, 443, 7681, 8080, 8443, 8888, 8889];
/** WireGuard's usual port, OpenVPN, IPsec, Tailscale. */
const VPN = [51820, 1194, 500, 4500, 41641];

const holds = (rs: Range[], p: number) => rs.some(([a, b]) => a <= p && p <= b);
const named = (rs: Range[], table: [string, number[]][]) =>
  table.find(([, ps]) => ps.some((p) => holds(rs, p)))?.[0];
const within = (rs: Range[], ports: number[]) =>
  rs.length > 0 && rs.every(([a, b]) => a === b && ports.includes(a));
const isAll = (rs: Range[]) => !rs.length || rs.some(([a, b]) => a <= ALL[0] && b >= ALL[1]);

type Opinion = [Verdict, string];
interface Facts {
  ports: Range[];
  target: string;
  router: boolean;
  /** One device, not a whole network. */
  single: boolean;
  /** False: no device with that address was seen. Undefined: cannot tell. */
  known?: boolean;
  fixed?: boolean;
  /** Only these addresses may use it. */
  from?: string;
  /** Narrowed by an address list (ipset) whose content Orbo does not read. */
  set?: boolean;
  /** Only protocols without ports (GRE, ESP…): never "every port". */
  portless?: boolean;
}

function judge(f: Facts): Opinion {
  const p = { target: f.target, from: f.from ?? '' };
  if (f.from) return ['fine', t('exposure.why.onlyFrom', p)];
  if (f.set) return ['check', t('exposure.why.ipset')];
  if (f.portless) return ['check', t('exposure.why.proto')];
  if (isAll(f.ports))
    return [
      'close',
      t(
        f.router ? 'exposure.why.routerAll' : f.single ? 'exposure.why.deviceAll' : 'exposure.why.zoneAll',
        p,
      ),
    ];
  const danger = named(f.ports, DANGER);
  if (danger) return ['close', t('exposure.why.danger', { service: danger })];
  if (f.router) {
    if (within(f.ports, VPN)) return ['fine', t('exposure.why.vpnPort')];
    if (ROUTER.some((x) => holds(f.ports, x))) return ['close', t('exposure.why.routerAdmin')];
    return ['check', t('exposure.why.routerPort')];
  }
  if (!f.single) return ['check', t('exposure.why.zonePort', p)];
  if (f.known === false) return ['check', t('exposure.why.unknownDevice')];
  const count = f.ports.reduce((n, [a, b]) => n + b - a + 1, 0);
  if (count > WIDE) return ['check', t('exposure.why.wide', { count })];
  const caution = named(f.ports, CAUTION);
  if (caution) return ['check', t('exposure.why.caution', { service: caution })];
  if (PLAIN.some((x) => holds(f.ports, x))) return ['check', t('exposure.why.plain')];
  if (f.known && !f.fixed) return ['check', t('exposure.why.notFixed', p)];
  return ['fine', t('exposure.why.device', p)];
}

/* ── the report ────────────────────────────────────────────────────────── */

const ANY_IP = new Set(['0.0.0.0/0', '::/0', '*', 'any']);
/** The addresses a section is limited to; a negated or "any" one limits nothing. */
function limitedTo(s: UciSection): string | undefined {
  const ips = list(s, 'src_ip');
  return ips.length && !ips.some((x) => x.startsWith('!') || ANY_IP.has(x)) ? ips.join(', ') : undefined;
}
const hasSchedule = (s: UciSection) =>
  ['start_time', 'stop_time', 'start_date', 'stop_date', 'weekdays', 'monthdays'].some((o) => opt(s, o));
const upper = (s: UciSection, o: string, d: string) => (opt(s, o) ?? d).toUpperCase();

/** Ports of an option; a list Orbo cannot read (negated, malformed) counts as every port. */
function ports(s: UciSection, o: string): Range[] {
  const raw = opt(s, o)?.trim();
  if (!raw) return [];
  const rs = portList(raw);
  return rs.length === raw.split(/[\s,]+/).length ? rs : [ALL];
}

/** A section's own family; into the home, IPv6 when it has none (IPv4 devices are behind the NAT). */
function familyOf(s: UciSection, inward: boolean): Item['family'] {
  const f = opt(s, 'family') ?? '';
  return f.includes('4') ? 'IPv4' : inward || f.includes('6') ? 'IPv6' : undefined;
}

const isEcho = (p: string) => /^(icmp|icmpv6|ipv6-icmp|igmp|1|2|58)$/.test(p);
const anyProto = (ps: string[]) => ps.some((p) => /^(all|any|\*|0)$/.test(p) || p.startsWith('!'));

const noPorts = (ps: string[]) =>
  !anyProto(ps) && !ps.some((p) => /^(tcp|udp|6|17|udplite|sctp|dccp)$/.test(p));
/** An address list narrows a section, unless negated ("everyone but"). */
const setOf = (s: UciSection) => list(s, 'ipset').some((x) => !x.startsWith('!'));

const disable = (section: string): ChangeOp[] => [
  { op: 'set', config: 'firewall', section, values: { enabled: '0' } },
];
const at = (field: string, label: 'firewall' | 'vpn' | 'tailscale' = 'firewall') => ({
  path: field ? `/${label}?focus=${field}` : `/${label}`,
  label: t(`nav.${label}`),
});

export function analyse(src: Sources): Report {
  const { cfg, ifaces } = src;
  const mode = modeOf(cfg);
  const nets = uplinkNets(cfg);
  const applies = (mode === 'router' || mode === 'repeater') && nets.length > 0;
  const out: Report = {
    mode,
    applies,
    firewallOff: src.exposure?.firewall === 'off',
    lines: ifaces ? readLines(cfg, nets, ifaces) : [],
    items: [],
    normal: [],
    off: [],
    unknown: [],
    files: src.exposure?.custom ?? [],
  };
  if (!applies) return out;

  const fw = cfg.firewall;
  if (!src.exposure || src.exposure.firewall === 'unknown' || !fw) out.unknown.push('firewall');
  if (out.files.length) out.unknown.push('files');
  if (!src.upnp) out.unknown.push('upnp');
  if (!src.tailscale) out.unknown.push('tailscale');
  if (!ifaces) out.unknown.push('lines');

  const zones = readZones(cfg);
  const devices = readDevices(cfg, zones, src.leases, src.hints);
  /** Without leases and hints, "never seen" cannot be told. */
  const seen = !!src.leases || !!src.hints;
  const add = (i: Item) => (i.verdict === 'normal' ? out.normal : out.items).push(i);

  /* zones */
  const uplinkDevs = new Set(nets.map((n) => deviceOf(cfg, ifaces, n)).filter(Boolean));
  const fwZones = sectionsOf(fw, 'zone').filter((s) => isOn(s) && opt(s, 'name'));
  const facing = fwZones.filter(
    (s) =>
      UPLINK_NAME.test(opt(s, 'name')!) ||
      list(s, 'network').some((n) => nets.includes(n)) ||
      list(s, 'device').some((d) => uplinkDevs.has(d)),
  );
  const wan = new Set(facing.map((s) => opt(s, 'name')!));
  const local = fwZones.map((s) => opt(s, 'name')!).filter((n) => !wan.has(n));
  const isWan = (v: string | undefined) => v === '*' || (v !== undefined && wan.has(v));
  const isLocal = (v: string | undefined) => v === '*' || (v !== undefined && local.includes(v));
  const zoneLabel = (v: string | undefined) =>
    v === '*' ? t('exposure.target.home') : (zoneOf(zones, v)?.label ?? v ?? '');
  const router = t('exposure.target.router');

  const who = (s: UciSection) =>
    t(
      s['.name'].startsWith('orbo_')
        ? 'exposure.who.orbo'
        : BUILTIN.has(opt(s, 'name') ?? '')
          ? 'exposure.who.builtin'
          : 'exposure.who.hand',
    );

  function device(ip: string): { name: string; known?: boolean; fixed?: boolean } {
    const d = devices.find((x) => x.ip === ip);
    if (d) return { name: d.name === ip ? ip : `${d.name} (${ip})`, known: true, fixed: d.fixed };
    const six = Object.values(src.hints ?? {}).find((h) => h.ip6addrs?.includes(ip.replace(/\/128$/, '')));
    if (six?.name) return { name: `${six.name} (${ip})`, known: true, fixed: true };
    // An IPv6 address or a whole subnet: nothing lists them all, so no "never seen".
    return { name: ip, known: seen && ipv4(ip) ? false : undefined };
  }

  /* policies */
  const defaults = sectionsOf(fw, 'defaults')[0];
  const input = policyOf(opt(defaults, 'input'), 'DROP');
  const everything = { ports: '', who: t('exposure.who.hand'), verdict: 'close' as const };
  for (const s of facing) {
    if (policyOf(opt(s, 'input'), input) !== 'ACCEPT') continue;
    // A zone that also holds a local network: closing it would cut that network off.
    const mixed = list(s, 'network').some((n) => !nets.includes(n) && cfg.network?.[n]);
    add({
      ...everything,
      id: s['.name'],
      kind: 'policy',
      title: t('exposure.policy.input', { zone: opt(s, 'name')! }),
      target: router,
      why: t('exposure.why.routerAll'),
      close: mixed
        ? undefined
        : [{ op: 'set', config: 'firewall', section: s['.name'], values: { input: 'REJECT' } }],
      link: at('firewall-zones'),
    });
  }
  if (defaults && policyOf(opt(defaults, 'forward'), 'DROP') === 'ACCEPT')
    add({
      ...everything,
      id: `${defaults['.name']}.forward`,
      kind: 'policy',
      title: t('exposure.policy.forward'),
      target: t('exposure.target.home'),
      family: 'IPv6',
      why: t('exposure.why.zoneAll', { target: t('exposure.target.home') }),
      close: [{ op: 'set', config: 'firewall', section: defaults['.name'], values: { forward: 'REJECT' } }],
    });
  // An uplink in no zone gets the global policy. fw4 matches devices: `wan6` on `@wan` is in wan's zone.
  const zoned = new Set(
    facing.flatMap((s) => [...list(s, 'network').map((n) => deviceOf(cfg, ifaces, n)), ...list(s, 'device')]),
  );
  if (input === 'ACCEPT')
    for (const n of nets) {
      const dev = deviceOf(cfg, ifaces, n);
      if (facing.some((s) => list(s, 'network').includes(n)) || (dev && zoned.has(dev))) continue;
      add({
        ...everything,
        id: `net.${n}`,
        kind: 'policy',
        title: t('exposure.policy.unzoned', { name: n }),
        target: router,
        why: t('exposure.why.routerAll'),
        link: at('firewall-zones'),
      });
    }

  for (const s of sectionsOf(fw, 'forwarding')) {
    const to = opt(s, 'dest');
    if (!isWan(opt(s, 'src')) || !isLocal(to)) continue;
    const title = t('exposure.policy.forwarding', { zone: zoneLabel(to) });
    if (!isOn(s)) out.off.push({ id: s['.name'], name: title });
    else
      add({
        ...everything,
        id: s['.name'],
        kind: 'policy',
        title,
        target: zoneLabel(to),
        who: who(s),
        family: familyOf(s, true),
        why: t('exposure.why.zoneAll', { target: zoneLabel(to) }),
        close: disable(s['.name']),
        link: at('firewall-reach'),
      });
  }

  /* port forwards and DMZ */
  for (const s of sectionsOf(fw, 'redirect')) {
    if (upper(s, 'target', 'DNAT') !== 'DNAT' || !wan.has(opt(s, 'src') ?? '')) continue;
    const title = opt(s, 'name') ?? s['.name'];
    if (!isOn(s)) {
      out.off.push({ id: s['.name'], name: title });
      continue;
    }
    const ext = ports(s, 'src_dport');
    const ip = opt(s, 'dest_ip');
    const d = ip ? device(ip) : { name: router };
    const protos = protosOf(s);
    const inner = ports(s, 'dest_port');
    const [verdict, why] = judge({
      // Without an external port, everything goes there: a DMZ.
      ports: ext.length && inner.length ? inner : ext,
      target: d.name,
      router: !ip,
      single: true,
      ...d,
      from: limitedTo(s),
      set: setOf(s),
      portless: noPorts(protos),
    });
    const dmz = !ext.length && !noPorts(protos);
    add({
      id: s['.name'],
      kind: dmz ? 'dmz' : 'forward',
      title,
      ports: portText(protos, opt(s, 'src_dport')),
      target: d.name,
      who: who(s),
      family: ip?.includes(':') ? 'IPv6' : 'IPv4',
      verdict,
      why: why + extra(s),
      close: disable(s['.name']),
      link: at(dmz ? 'dmz' : 'port-forwards'),
    });
  }

  /* traffic rules */
  const wg = sectionsOf(cfg.network, 'interface').filter(
    (s) => opt(s, 'proto') === 'wireguard' && opt(s, 'disabled') !== '1' && opt(s, 'listen_port'),
  );
  for (const s of sectionsOf(fw, 'rule')) {
    const to = opt(s, 'dest');
    if (upper(s, 'target', 'REJECT') !== 'ACCEPT' || !isWan(opt(s, 'src')) || (to && !isLocal(to))) continue;
    const title = opt(s, 'name') ?? s['.name'];
    const protos = protosOf(s);
    const rs = ports(s, 'dest_port');
    const udp = protos.length === 1 && protos[0] === 'udp';
    const normal = protos.every(isEcho)
      ? 'echo'
      : !to && udp && within(rs, [68, 546])
        ? 'lease'
        : to && (protos.every((p) => p === 'esp') || (udp && within(rs, [500])))
          ? 'ipsec'
          : null;
    if (!isOn(s)) {
      // OpenWrt's own, turned off, are no news.
      if (!normal) out.off.push({ id: s['.name'], name: title });
      continue;
    }
    const ip = to ? opt(s, 'dest_ip') : undefined;
    const negated = ip?.includes('!');
    const d = ip && !negated && !/\s/.test(ip) ? device(ip) : { name: to ? ip || zoneLabel(to) : router };
    const base = {
      id: s['.name'],
      title,
      ports: portText(protos, opt(s, 'dest_port')),
      target: d.name,
      who: who(s),
      family: familyOf(s, !!to),
    };
    if (normal) {
      add({ ...base, kind: 'rule', verdict: 'normal', why: t(`exposure.normal.${normal}`) });
      continue;
    }
    // WireGuard: the rule that lets devices in from outside.
    const tunnel =
      !to && protos.includes('udp') && rs.length === 1 && rs[0]![0] === rs[0]![1]
        ? wg.find((w) => +opt(w, 'listen_port')! === rs[0]![0])
        : undefined;
    if (tunnel) {
      const orbo = s['.name'] === 'orbo_vpn_in';
      add({
        ...base,
        kind: 'vpn',
        title: orbo ? t('exposure.vpn.server') : title,
        verdict: 'fine',
        why: t('exposure.why.wireguard') + extra(s),
        // Orbo's server is turned off on its own screen, with its rule.
        close: orbo ? undefined : disable(s['.name']),
        link: at('', 'vpn'),
      });
      continue;
    }
    const [verdict, why]: Opinion =
      !to && protos.every((p) => /^(esp|ah|50|51)$/.test(p))
        ? ['fine', t('exposure.why.vpnPort')]
        : judge({
            ports: rs,
            target: d.name,
            router: !to,
            single: !!ip && !negated && !/[\s/]/.test(ip.replace(/\/(32|128)$/, '')),
            ...d,
            from: limitedTo(s),
            set: setOf(s),
            portless: noPorts(protos),
          });
    add({
      ...base,
      kind: 'rule',
      verdict,
      why: why + extra(s) + (opt(s, 'src') === '*' ? ` ${t('exposure.why.anyZone')}` : ''),
      close: disable(s['.name']),
      link: at('firewall-rules'),
    });
  }

  /* UPnP */
  if (src.upnp?.running) {
    for (const m of src.upnp.mappings) {
      const d = device(m.ip);
      const danger = named([[m.port, m.port]], DANGER);
      add({
        id: `upnp.${m.proto}.${m.ext_port}`,
        kind: 'upnp',
        title: m.description || t('exposure.upnp.mapping'),
        ports: portText([m.proto.toLowerCase()], String(m.ext_port)),
        target: d.name,
        who: t('exposure.who.device'),
        family: 'IPv4',
        verdict: danger ? 'close' : 'fine',
        why: danger ? t('exposure.why.danger', { service: danger }) : t('exposure.why.upnp'),
        link: at('upnp'),
      });
    }
    const s = sectionsOf(cfg.upnpd, 'upnpd')[0];
    add({
      id: 'upnp',
      kind: 'upnp',
      title: t('exposure.upnp.service'),
      ports: '',
      target: t('exposure.target.home'),
      who: t('exposure.who.admin'),
      verdict: 'check',
      // miniupnpd's lease file, as Orbo reads it, holds IPv4 only.
      why:
        t('exposure.why.upnpOn') +
        (opt(s, 'ipv6_disable') !== '1' && (!ifaces || out.lines.some((l) => l.ipv6))
          ? ` ${t('exposure.why.upnp6')}`
          : ''),
      // Already off in the staged changes: nothing left to close here.
      close:
        s && opt(s, 'enabled') === '1'
          ? [{ op: 'set', config: 'upnpd', section: s['.name'], values: { enabled: '0' } }]
          : undefined,
      link: at('upnp'),
    });
  }

  /* Tailscale */
  if (src.tailscale?.running && src.tailscale.state === 'running')
    add({
      id: 'tailscale',
      kind: 'tailscale',
      title: t('nav.tailscale'),
      ports: '',
      target: src.tailscale.options?.lan_routes ? t('exposure.target.home') : router,
      who: t('exposure.who.admin'),
      verdict: 'fine',
      why: t('exposure.why.tailscale'),
      link: at('', 'tailscale'),
    });

  const rank: Verdict[] = ['close', 'check', 'fine', 'normal'];
  out.items.sort((a, b) => rank.indexOf(a.verdict) - rank.indexOf(b.verdict));
  return out;
}

const extra = (s: UciSection) => (hasSchedule(s) ? ` ${t('exposure.why.schedule')}` : '');

function portText(protos: string[], port: string | undefined): string {
  if (anyProto(protos))
    return port ? t('exposure.ports', { proto: '', port }).trim() : t('exposure.ports.all');
  const proto = protoLabel(protos);
  return port ? t('exposure.ports', { proto, port }) : proto;
}
