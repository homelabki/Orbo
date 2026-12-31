// mesh (#250): `orbo.mesh` in the demo, following router/ucode/orbo-mesh.uc and router/lib/orbo/mesh.uc
// (the source of truth, unit-tested there). The demo home has the stock wpad-basic-mbedtls (802.11r and
// k, no 802.11v, no mesh) until the `mesh` feature is installed; every radio's driver can mesh next to its
// access points.
import type {
  MeshBackhaul,
  MeshPeer,
  MeshStatus,
  UciSection,
  UciValue,
  WifiBand,
  WpadFeatures,
} from '../api/types';
import type { BridgeBuilder, Cidr } from './bridge';
import { overlapsCidr, parseCidr } from './bridge';
import type { Configs } from './uci';
import { bridgeName } from './switch';

type Values = Record<string, UciValue>;

export const MESH_PACKAGE = 'wpad-mesh-mbedtls';
export const MESH_LABEL = {
  hostOn: 'Mesh for satellites',
  hostOff: 'Mesh off',
  satOn: 'Satellite mode',
  satOff: 'Router mode',
  apOn: 'Access point mode', // #345
  switchOn: 'Switch mode', // #401
} as const;
const MESH_BANDS: WifiBand[] = ['2g', '5g'];
const DEFAULT_CHANNEL: Record<string, number> = { '2g': 6, '5g': 36 };
const FALLBACKS: Cidr[] = [
  { address: '192.168.254.1', mask: 24 },
  { address: '10.254.254.1', mask: 24 },
];
const DHCP = ['ignore', 'dhcpv4', 'dhcpv6', 'ra', 'ndp'] as const;
const STOCK_DHCP: Record<string, string> = {
  ignore: '',
  dhcpv4: 'server',
  dhcpv6: 'server',
  ra: 'server',
  ndp: '',
};
const ENC = ['sae-mixed', 'sae', 'psk2'];
const PREFIX = 'ORBO1-';

const opt = (s: UciSection | undefined, o: string) =>
  typeof s?.[o] === 'string' ? (s[o] as string) : undefined;
const sections = (cfg: Configs, config: string, type: string) =>
  Object.values(cfg[config] ?? {})
    .filter((s) => s['.type'] === type)
    .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));
const net0 = (s: UciSection) => {
  const n = s.network;
  return Array.isArray(n) ? n[0] : typeof n === 'string' ? n.split(/\s+/)[0] : undefined;
};
const apsOf = (cfg: Configs, network: string) =>
  sections(cfg, 'wireless', 'wifi-iface').filter(
    (s) => (opt(s, 'mode') ?? 'ap') === 'ap' && net0(s) === network,
  );

export function wpad(meshInstalled: boolean): WpadFeatures {
  return meshInstalled
    ? { ft: true, rrm: true, wnm: true, mesh: true, package: MESH_PACKAGE, variant: 'mesh' }
    : { ft: true, rrm: true, wnm: false, mesh: false, package: 'wpad-basic-mbedtls', variant: 'basic' };
}

export const roleOf = (cfg: Configs): MeshStatus['role'] => {
  const r = opt(cfg.orbo?.mesh, 'role');
  return r === 'main' || r === 'satellite' || r === 'ap' || r === 'switch' ? r : 'off';
};
/** Guest and Smart home networks an access point takes from the cable (#353). */
export const sideOf = (cfg: Configs): string[] => {
  const v = cfg.orbo?.mesh?.side;
  return Array.isArray(v) ? v : [];
};
/** The router-mode address of a carried side network (#353). */
export const sideCidr = (cfg: Configs, net: string) =>
  sideOf(cfg).includes(net) ? parseCidr(opt(cfg.orbo?.mesh, `${net}_ipaddr`)) : undefined;
/** A satellite, an access point (#345) or a switch (#401): the LAN is the upstream router's. */
export const isClient = (cfg: Configs) => ['satellite', 'ap', 'switch'].includes(roleOf(cfg));

const widthOf = (htmode?: string) => +(/^(?:HT|VHT|HE|EHT)(20|40|80|160|320)/.exec(htmode ?? '')?.[1] ?? 20);
const htmodeFor = (htmode: string | undefined, band: string, width: number) => {
  const fam = /^(HT|VHT|HE|EHT)/.exec(htmode ?? '')?.[1] ?? (band === '2g' ? 'HT' : 'VHT');
  return `${fam}${fam === 'HT' && width > 40 ? 40 : width}`;
};
const isDfs = (band: string, ch: number) => band === '5g' && ch >= 52 && ch <= 144;

export function backhaulChannel(radio: UciSection | undefined): { channel: number; width: number } {
  const band = opt(radio, 'band') ?? '5g';
  const ch = Number(opt(radio, 'channel'));
  let width = widthOf(opt(radio, 'htmode'));
  if (band === '5g' && width > 80) width = 80;
  if (band === '2g' && width > 20) width = 20;
  const fixed = Number.isInteger(ch) && ch > 0 && !isDfs(band, ch);
  return { channel: fixed ? ch : (DEFAULT_CHANNEL[band] ?? 36), width };
}

export function roamingValues(wnm: boolean, enc?: string): Values {
  return {
    ieee80211r: '1',
    ft_over_ds: '0',
    ft_psk_generate_local: enc === 'psk2' ? '1' : '',
    ieee80211k: '1',
    bss_transition: wnm ? '1' : '',
  };
}

/* ── pairing code ──────────────────────────────────────────────────── */

export interface Pair {
  v: 1;
  id: string;
  k: string;
  b: string;
  c: number;
  w: number;
  s: string;
  e: string;
  p: string;
  l?: string;
  h?: string;
  /** Side networks the main router's LAN ports carry (#353). */
  n?: Record<string, SideWifi>;
  /** Side networks its mesh link carries (#367); `true`: as in `n`. */
  m?: Record<string, SideWifi | true>;
}

interface SideWifi {
  s: string;
  e: string;
  p?: string;
  b: string[];
}

const SIDE_VLAN: Record<string, string> = { guest: '40', iot: '30' };

/** mesh.uc `pair_side`: the code's side networks for the cable (#353) or the mesh link (#367). */
export const pairSide = (pair: Pair | null, backhaul?: MeshBackhaul): string[] =>
  Object.keys(SIDE_VLAN).filter((n) => (backhaul === 'wired' ? pair?.n : pair?.m)?.[n]);

/* Guest and Smart home over the mesh link (#367): mesh.uc `vx_attach`, `vx_detach`, `host_side_ops`. */
const VX = {
  proto: 'vxlan6',
  peer6addr: 'ff12::4f72:626f',
  tunlink: 'lan',
  port: '4789',
  mtu: '1430',
};
const vxOf = (net: string) => `orbo_vx_${net}`;
const vxNets = (cfg: Configs) => Object.keys(SIDE_VLAN).filter((n) => cfg.network?.[vxOf(n)]);
const vxAble = (cfg: Configs) =>
  Object.keys(SIDE_VLAN).filter((n) =>
    [`br-${n}`, `br-lan.${SIDE_VLAN[n]}`].includes(opt(cfg.network?.[n], 'device') ?? ''),
  );
const sideBridge = (cfg: Configs, net: string) =>
  sections(cfg, 'network', 'device').find((s) => opt(s, 'name') === `br-${net}`);
const portsOf = (s: UciSection | undefined): string[] => (Array.isArray(s?.ports) ? s.ports : []);
/** ports.uc `on_vlan`. */
const onVlan = (cfg: Configs, net: string) => {
  const dev = opt(cfg.network?.[net], 'device');
  const vlan = `br-lan.${SIDE_VLAN[net]}`;
  return dev === vlan || (dev === `br-${net}` && portsOf(sideBridge(cfg, net)).includes(vlan));
};

function vxAttach(o: BridgeBuilder, cfg: Configs, net: string, client = false) {
  const vlan = `br-lan.${SIDE_VLAN[net]}`;
  const br = sideBridge(cfg, net);
  o.ensure('network', 'device', br?.['.name'] ?? `orbo_br_${net}`, {
    name: `br-${net}`,
    type: 'bridge',
    bridge_empty: '1',
    ports: [...portsOf(br).filter((p) => p !== vlan), ...(!client && onVlan(cfg, net) ? [vlan] : [])],
  });
  o.ensure('network', 'interface', vxOf(net), { ...VX, vid: SIDE_VLAN[net]! });
  o.set('network', net, { device: `br-${net}` });
}

function vxDetach(o: BridgeBuilder, cfg: Configs, net: string) {
  if (!cfg.network?.[vxOf(net)]) return;
  const br = sideBridge(cfg, net);
  o.remove('network', vxOf(net));
  if (br && onVlan(cfg, net)) {
    o.set('network', net, { device: `br-lan.${SIDE_VLAN[net]}` });
    o.remove('network', br['.name']);
  }
}

function hostSideOps(o: BridgeBuilder, cfg: Configs, on: boolean) {
  for (const n of on ? vxAble(cfg) : vxNets(cfg)) {
    const pool = sections(cfg, 'dhcp', 'dhcp').find((s) => opt(s, 'interface') === n);
    const opts = Array.isArray(pool?.dhcp_option) ? pool.dhcp_option.filter((x) => x !== '26,1430') : [];
    if (on) vxAttach(o, cfg, n);
    else vxDetach(o, cfg, n);
    if (pool) o.set('dhcp', pool['.name'], { dhcp_option: on ? [...opts, '26,1430'] : opts });
  }
}

/** ports.uc `carried`: the side networks tagged on every LAN port. */
function carried(cfg: Configs): string[] {
  const ports = (vid: string) => {
    const v = sections(cfg, 'network', 'bridge-vlan').find((s) => opt(s, 'vlan') === vid)?.ports;
    return Array.isArray(v) ? v : [];
  };
  const lans = ports('1').map((e) => e.split(':')[0]);
  return Object.keys(SIDE_VLAN).filter((n) => {
    const vid = SIDE_VLAN[n]!;
    return lans.length > 0 && onVlan(cfg, n) && lans.every((d) => ports(vid).includes(`${d}:t`));
  });
}

function sideWifi(cfg: Configs, nets: string[]): Record<string, SideWifi> {
  const n: Record<string, SideWifi> = {};
  for (const net of nets) {
    const on = apsOf(cfg, net).filter((s) => opt(s, 'disabled') !== '1');
    const main = on[0];
    if (!main) continue;
    const e = opt(main, 'encryption') ?? 'none';
    n[net] = {
      s: opt(main, 'ssid') ?? '',
      e,
      ...(e === 'none' ? {} : { p: opt(main, 'key') ?? '' }),
      b: on.map((s) => opt(cfg.wireless?.[opt(s, 'device') ?? ''], 'band') ?? '2g'),
    };
  }
  return n;
}

/** The code's `n` (cable, #353) and `m` (mesh link, #367). */
function sidePair(cfg: Configs): Pick<Pair, 'n' | 'm'> {
  const n = sideWifi(cfg, carried(cfg));
  const m = Object.fromEntries(
    Object.entries(sideWifi(cfg, vxNets(cfg))).map(([k, w]) => [k, n[k] ? (true as const) : w]),
  );
  return { ...(Object.keys(n).length ? { n } : {}), ...(Object.keys(m).length ? { m } : {}) };
}

const b64url = (s: string) =>
  btoa(String.fromCharCode(...new TextEncoder().encode(s)))
    .replace(/\+/g, '-')
    .replace(/\//g, '_')
    .replace(/=+$/, '');

export const encodeCode = (p: Pair) => PREFIX + b64url(JSON.stringify(p));

export function decodeCode(code: unknown): Pair | null {
  if (typeof code !== 'string') return null;
  const c = code.trim();
  if (!c.startsWith(PREFIX) || c.length > 1024) return null;
  let p: Pair;
  try {
    const raw = atob(c.slice(PREFIX.length).replace(/-/g, '+').replace(/_/g, '/'));
    p = JSON.parse(new TextDecoder().decode(Uint8Array.from(raw, (ch) => ch.charCodeAt(0)))) as Pair;
  } catch {
    return null;
  }
  const str = (v: unknown, min: number, max: number) =>
    typeof v === 'string' && v.length >= min && v.length <= max;
  if (!p || typeof p !== 'object' || p.v !== 1) return null;
  if (!str(p.id, 1, 32) || !/^[A-Za-z0-9_.-]+$/.test(p.id) || !str(p.k, 8, 63)) return null;
  if (!MESH_BANDS.includes(p.b as WifiBand) || !Number.isInteger(p.c) || ![20, 40, 80].includes(p.w))
    return null;
  if (!str(p.s, 1, 32) || !ENC.includes(p.e) || !str(p.p, 8, 64)) return null;
  if (p.l !== undefined && !parseCidr(p.l)) return null;
  return p;
}

export function pairOf(cfg: Configs): Pair | null {
  const m = cfg.wireless?.orbo_mesh;
  if (roleOf(cfg) !== 'main' || !m) return null;
  const radio = cfg.wireless?.[opt(m, 'device') ?? ''];
  const homes = apsOf(cfg, 'lan');
  const home = homes.find((s) => opt(cfg.wireless?.[opt(s, 'device') ?? ''], 'band') !== '6g') ?? homes[0];
  const lan = parseCidr(opt(cfg.network?.lan, 'ipaddr'));
  const host = sections(cfg, 'system', 'system')[0];
  const enc = opt(home, 'encryption') ?? 'sae-mixed';
  return {
    v: 1,
    id: opt(m, 'mesh_id') ?? '',
    k: opt(m, 'key') ?? '',
    b: opt(radio, 'band') ?? '5g',
    c: Number(opt(radio, 'channel') ?? 0),
    w: widthOf(opt(radio, 'htmode')),
    s: opt(home, 'ssid') ?? '',
    e: ENC.includes(enc) ? enc : 'sae-mixed',
    p: opt(home, 'key') ?? '',
    ...(lan ? { l: `${lan.address}/${lan.mask}` } : {}),
    ...(opt(host, 'hostname') ? { h: opt(host, 'hostname') } : {}),
    ...sidePair(cfg),
  };
}

export const fallbackOf = (pair: Pair | null): Cidr => {
  const main = parseCidr(pair?.l);
  return { ...(FALLBACKS.find((c) => !main || !overlapsCidr(c, main)) ?? FALLBACKS[0]!) };
};

/* ── status ────────────────────────────────────────────────────────── */

/** The satellites of `meshScenario`: the attic one direct, the garden one through it. */
export const SCENARIO_PEERS: MeshPeer[] = [
  {
    mac: '94:83:C4:2A:10:07',
    signal: -61,
    rx_rate: 650,
    tx_rate: 866.7,
    expected: 412,
    plink: 'ESTAB',
    inactive: 40,
    connected: 86_400,
    hops: 1,
  },
  { mac: '94:83:C4:2A:3F:51', hops: 2, via: '94:83:C4:2A:10:07', metric: 820 },
];

/** access point mode (#345): the demo's upstream lease (the box hands out 192.168.1.x). */
const UPSTREAM = { address: '192.168.1.57', gateway: '192.168.1.1' };

export function status(
  cfg: Configs,
  meshInstalled: boolean,
  peers: MeshPeer[] = [],
  vxlan = false,
): MeshStatus {
  const radios = sections(cfg, 'wireless', 'wifi-device').map((s) => ({
    radio: s['.name'],
    ...(typeof s.band === 'string' ? { band: s.band as WifiBand } : {}),
    mesh: true,
    mesh_ap: true,
  }));
  const role = roleOf(cfg);
  const out: MeshStatus = { wpad: wpad(meshInstalled), radios, package: MESH_PACKAGE, role };
  if (role === 'main') {
    const m = cfg.wireless?.orbo_mesh;
    const radio = opt(m, 'device') ?? '';
    const rs = cfg.wireless?.[radio];
    const pair = pairOf(cfg);
    out.host = {
      radio,
      band: (opt(rs, 'band') ?? '5g') as WifiBand,
      channel: Number(opt(rs, 'channel') ?? 0),
      width: widthOf(opt(rs, 'htmode')),
      mesh_id: opt(m, 'mesh_id') ?? '',
      ...(pair && pair.s && pair.p.length >= 8 ? { code: encodeCode(pair) } : {}),
    };
  } else if (role === 'satellite') {
    const st = cfg.orbo?.mesh;
    const pair = decodeCode(opt(st, 'code'));
    out.satellite = {
      backhaul: opt(st, 'backhaul') === 'wired' ? 'wired' : 'wireless',
      ...(pair?.h ? { main: pair.h } : {}),
      ...(pair?.s ? { ssid: pair.s } : {}),
      ...(opt(st, 'radio') ? { radio: opt(st, 'radio') } : {}),
    };
  }
  if (cfg.wireless?.orbo_mesh) out.peers = role === 'main' ? peers.map((p) => ({ ...p })) : [];
  if (isClient(cfg)) out.upstream = { ...UPSTREAM };
  if (role === 'main') Object.assign(out, { vxlan, side_nets: vxAble(cfg) }); // #367
  if (vxNets(cfg).length) out.side = vxNets(cfg).map((network) => ({ network, up: true }));
  return out;
}

/* ── checks and ops ────────────────────────────────────────────────── */

export function hostErrors(
  cfg: Configs,
  enabled: unknown,
  radio: string | undefined,
  meshWpad: boolean,
  over: { side?: boolean; vxlan?: boolean } = {},
): Record<string, string> | null {
  const e: Record<string, string> = {};
  if (typeof enabled !== 'boolean') e.enabled = 'bad-value';
  else if (enabled) {
    if (isClient(cfg)) e.role = 'not-allowed';
    if (!meshWpad) e.package = 'not-found';
    const s = radio ? cfg.wireless?.[radio] : undefined;
    if (!radio) e.radio = 'required';
    else if (s?.['.type'] !== 'wifi-device') e.radio = 'not-found';
    else if (!MESH_BANDS.includes(opt(s, 'band') as WifiBand)) e.radio = 'bad-value';
    else if (opt(s, 'disabled') === '1') e.radio = 'disabled';
    if (over.side && !over.vxlan) e.vxlan = 'not-found'; // #367
    if (over.side && !vxAble(cfg).length) e.side = 'not-found';
  }
  return Object.keys(e).length ? e : null;
}

export function hostOps(
  o: BridgeBuilder,
  cfg: Configs,
  on: boolean,
  opts: { radio?: string; meshId?: string; key?: string; wnm?: boolean; side?: boolean } = {},
) {
  const cur = cfg.wireless?.orbo_mesh;
  const st = cfg.orbo?.mesh;
  if (!on) {
    if (roleOf(cfg) !== 'main' && !cur) return;
    const was = opt(st, 'radio');
    if (was && cfg.wireless?.[was])
      o.set('wireless', was, {
        channel: opt(st, 'channel') ?? 'auto',
        htmode: opt(st, 'htmode') ?? opt(cfg.wireless[was], 'htmode') ?? '',
      });
    hostSideOps(o, cfg, false);
    o.remove('wireless', 'orbo_mesh');
    o.remove('orbo', 'mesh');
    return;
  }
  const r = opts.radio!;
  const radio = cfg.wireless?.[r];
  const old = roleOf(cfg) === 'main' ? opt(st, 'radio') : undefined;
  if (old && old !== r && cfg.wireless?.[old])
    o.set('wireless', old, { channel: opt(st, 'channel') ?? 'auto', htmode: opt(st, 'htmode') ?? '' });
  if (old !== r)
    o.ensure('orbo', 'mesh', 'mesh', {
      role: 'main',
      radio: r,
      channel: opt(radio, 'channel') ?? 'auto',
      htmode: opt(radio, 'htmode') ?? '',
    });
  const band = opt(radio, 'band') ?? '5g';
  const bh = backhaulChannel(radio);
  o.set('wireless', r, {
    channel: `${bh.channel}`,
    htmode: htmodeFor(opt(radio, 'htmode'), band, bh.width),
    disabled: '',
  });
  o.ensure('wireless', 'wifi-iface', 'orbo_mesh', {
    device: r,
    mode: 'mesh',
    mesh_id: opt(cur, 'mesh_id') ?? opts.meshId ?? 'orbo-mesh',
    encryption: 'sae',
    key: opt(cur, 'key') ?? opts.key ?? '',
    network: 'lan',
    mesh_fwding: '1',
  });
  for (const s of apsOf(cfg, 'lan'))
    o.set('wireless', s['.name'], roamingValues(!!opts.wnm, opt(s, 'encryption')));
  if (opts.side !== undefined) hostSideOps(o, cfg, opts.side);
}

export function satelliteErrors(
  cfg: Configs,
  args: { enabled: unknown; code?: string; backhaul?: string },
  facts: { meshWpad: boolean; bridge?: boolean; vxlan?: boolean },
): Record<string, string> | null {
  const e: Record<string, string> = {};
  if (typeof args.enabled !== 'boolean') e.enabled = 'bad-value';
  else if (args.enabled) {
    if (roleOf(cfg) === 'main') e.role = 'not-allowed';
    if (facts.bridge) e.bridge = 'not-allowed';
    const pair = decodeCode(args.code);
    if (!args.code?.trim()) e.code = 'required';
    else if (!pair) e.code = 'bad-value';
    if (args.backhaul !== 'wireless' && args.backhaul !== 'wired') e.backhaul = 'bad-value';
    else if (args.backhaul === 'wireless') {
      if (!facts.meshWpad) e.package = 'not-found';
      if (pair && !satelliteRadio(cfg, pair)) e.radio = 'not-found';
      if (pairSide(pair, 'wireless').length && !facts.vxlan) e.vxlan = 'not-found'; // #367
    }
  }
  return Object.keys(e).length ? e : null;
}

export const satelliteRadio = (cfg: Configs, pair: Pair | null) =>
  sections(cfg, 'wireless', 'wifi-device').find((s) => opt(s, 'band') === pair?.b)?.['.name'];

/** Satellite mode on or off (see mesh.uc `satellite_ops`). The ports are the caller's. */
export function satelliteOps(
  o: BridgeBuilder,
  cfg: Configs,
  on: boolean,
  opts: {
    pair?: Pair | null;
    backhaul?: MeshBackhaul;
    wnm?: boolean;
    fallback?: Cidr;
    ap?: boolean;
    /** switch mode (#401): `ap` too, saved as this role. */
    role?: 'switch';
    side?: string[];
  } = {},
) {
  const lan = cfg.network?.lan;
  const pool = cfg.dhcp?.lan;
  const st = cfg.orbo?.mesh;
  const isSat = isClient(cfg);
  const ap = !!opts.ap; // access point mode (#345): no pair, the Home Wi-Fi kept
  if (!on) {
    if (!isSat) return;
    const routed = parseCidr(opt(st, 'lan_ipaddr')) ?? { address: '192.168.1.1', mask: 24 };
    if (lan) o.set('network', 'lan', { ipaddr: `${routed.address}/${routed.mask}`, netmask: '' });
    o.remove('network', 'satellite');
    for (const n of sideOf(cfg)) {
      vxDetach(o, cfg, n);
      o.set('network', n, { proto: 'static', ipaddr: opt(st, `${n}_ipaddr`) ?? '' });
    }
    if (pool)
      o.set('dhcp', 'lan', Object.fromEntries(DHCP.map((k) => [k, opt(st, `dhcp_${k}`) ?? STOCK_DHCP[k]!])));
    const off = st?.aps_off;
    for (const n of Array.isArray(off) ? off : [])
      if (cfg.wireless?.[n]) o.set('wireless', n, { disabled: '' });
    const r = opt(st, 'radio');
    if (r && cfg.wireless?.[r])
      o.set('wireless', r, { channel: opt(st, 'channel') ?? 'auto', htmode: opt(st, 'htmode') ?? '' });
    o.remove('wireless', 'orbo_mesh');
    o.remove('orbo', 'mesh');
    return;
  }
  const pair = ap ? null : opts.pair!;
  const fb = opts.fallback ?? fallbackOf(pair);
  const radio = !ap && opts.backhaul === 'wireless' ? satelliteRadio(cfg, pair) : undefined;
  if (!isSat) {
    const c = parseCidr(opt(lan, 'ipaddr')) ?? { address: '192.168.1.1', mask: 24 };
    const saved: Values = {
      role: opts.role ?? (ap ? 'ap' : 'satellite'),
      lan_ipaddr: `${c.address}/${c.mask}`,
    };
    for (const k of DHCP) saved[`dhcp_${k}`] = opt(pool, k) ?? '';
    o.ensure('orbo', 'mesh', 'mesh', saved);
  }
  const wasRadio = isSat ? opt(st, 'radio') : undefined;
  if (radio && radio !== wasRadio) {
    const rs = cfg.wireless?.[radio];
    o.set('orbo', 'mesh', { radio, channel: opt(rs, 'channel') ?? 'auto', htmode: opt(rs, 'htmode') ?? '' });
  } else if (!radio && wasRadio) o.set('orbo', 'mesh', { radio: '', channel: '', htmode: '' });
  if (wasRadio && wasRadio !== radio && cfg.wireless?.[wasRadio])
    o.set('wireless', wasRadio, { channel: opt(st, 'channel') ?? 'auto', htmode: opt(st, 'htmode') ?? '' });
  o.set('orbo', 'mesh', {
    role: opts.role ?? (ap ? 'ap' : 'satellite'),
    backhaul: ap ? 'wired' : (opts.backhaul ?? 'wireless'),
    code: pair ? encodeCode(pair) : '',
  });
  if (lan) {
    o.set('network', 'lan', {
      proto: 'static',
      ipaddr: `${fb.address}/${fb.mask}`,
      netmask: '',
      gateway: '',
    });
    o.ensure('network', 'interface', 'satellite', { device: opt(lan, 'device') ?? 'br-lan', proto: 'dhcp' });
  }
  if (pool)
    o.set('dhcp', 'lan', {
      ignore: '1',
      dhcpv4: 'disabled',
      dhcpv6: 'disabled',
      ra: 'disabled',
      ndp: 'disabled',
    });
  const homes = apsOf(cfg, 'lan');
  if (ap)
    for (const s of homes) o.set('wireless', s['.name'], roamingValues(!!opts.wnm, opt(s, 'encryption')));
  for (const r of pair ? sections(cfg, 'wireless', 'wifi-device') : []) {
    const band = opt(r, 'band');
    if (band !== '2g' && band !== '5g' && band !== '6g') continue;
    const enc = band === '6g' ? 'sae' : pair!.e;
    const v: Values = {
      ssid: pair!.s,
      encryption: enc,
      key: pair!.p,
      disabled: '',
      hidden: '',
      ...roamingValues(!!opts.wnm, enc),
    };
    const mine = homes.filter((s) => opt(s, 'device') === r['.name']);
    if (mine.length) for (const s of mine) o.set('wireless', s['.name'], v);
    else
      o.ensure('wireless', 'wifi-iface', cfg.wireless?.[`lan_${band}`] ? `orbo_lan_${band}` : `lan_${band}`, {
        device: r['.name'],
        mode: 'ap',
        network: 'lan',
        ...v,
      });
    o.set('wireless', r['.name'], { disabled: '' });
  }
  const side = ap ? (opts.side ?? []) : pairSide(pair, opts.backhaul); // from the cable (#353) or the mesh link (#367)
  const overMesh = !!radio;
  const was = sideOf(cfg);
  const wasOff = Array.isArray(st?.aps_off) ? st.aps_off : [];
  const off: string[] = [];
  for (const n of ['guest', 'iot']) {
    if (side.includes(n)) {
      if (!was.includes(n)) o.set('orbo', 'mesh', { [`${n}_ipaddr`]: opt(cfg.network?.[n], 'ipaddr') ?? '' });
      if (!overMesh) vxDetach(o, cfg, n);
      const device = overMesh ? `br-${n}` : `${bridgeName(cfg)}.${SIDE_VLAN[n]}`;
      o.ensure('network', 'interface', n, { device, proto: 'none', ipaddr: '' });
      if (overMesh) vxAttach(o, cfg, n, true);
      const over = overMesh ? pair?.m?.[n] : undefined;
      const w = typeof over === 'object' ? over : pair?.n?.[n]; // a satellite: the main router's network, on the same bands
      const v: Values = w ? { ssid: w.s, encryption: w.e, key: w.p ?? '', disabled: '' } : {};
      for (const s of apsOf(cfg, n))
        if (w && !w.b.includes(opt(cfg.wireless?.[opt(s, 'device') ?? ''], 'band') ?? ''))
          o.set('wireless', s['.name'], { disabled: '1' });
        else
          o.set('wireless', s['.name'], {
            ...v,
            ...roamingValues(!!opts.wnm, w?.e ?? opt(s, 'encryption')),
          });
      for (const r of w ? sections(cfg, 'wireless', 'wifi-device') : []) {
        const band = opt(r, 'band') ?? '';
        if (!w!.b.includes(band) || apsOf(cfg, n).some((s) => opt(s, 'device') === r['.name'])) continue;
        o.ensure('wireless', 'wifi-iface', `${n}_${band}`, {
          device: r['.name'],
          mode: 'ap',
          network: n,
          isolate: '1',
          ...v,
          ...roamingValues(!!opts.wnm, w!.e),
        });
      }
      continue;
    }
    if (was.includes(n)) {
      vxDetach(o, cfg, n);
      o.set('network', n, { proto: 'static', ipaddr: opt(st, `${n}_ipaddr`) ?? '' });
      o.set('orbo', 'mesh', { [`${n}_ipaddr`]: '' });
    }
    for (const s of apsOf(cfg, n)) {
      if (wasOff.includes(s['.name']) || opt(s, 'disabled') !== '1') off.push(s['.name']);
      o.set('wireless', s['.name'], { disabled: '1' });
    }
  }
  o.set('orbo', 'mesh', { side, aps_off: off });
  if (radio && pair) {
    const rs = cfg.wireless?.[radio];
    o.set('wireless', radio, {
      channel: `${pair.c}`,
      htmode: htmodeFor(opt(rs, 'htmode'), pair.b, pair.w),
      disabled: '',
    });
    o.ensure('wireless', 'wifi-iface', 'orbo_mesh', {
      device: radio,
      mode: 'mesh',
      mesh_id: pair.id,
      encryption: 'sae',
      key: pair.k,
      network: 'lan',
      mesh_fwding: '1',
    });
  } else o.remove('wireless', 'orbo_mesh');
}
