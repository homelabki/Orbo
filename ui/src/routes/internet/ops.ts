// Internet screen: read the uplink, dual-WAN, DDNS and IPv6 settings from UCI and build the change ops
// that safe apply stages. Pure (no runes, no backend), so every generator is unit-tested.
//
// UCI mapping, the same as the setup wizard's (docs/api.md › orbo.wizard › UCI mapping):
// - uplinks: `network.wan`/`wan2` (`proto`, PPPoE `username`/`password` and a VLAN device `<port>.<vid>`,
//   static `ipaddr` CIDR/`gateway`/`dns`, 4G `proto modemmanager` + `apn`/`pincode`), names in `orbo.<id>.name`;
// - Wi-Fi uplink: `wireless.wwan` (`mode sta`) + `network.wwan` (dhcp, metric 30) in firewall zone `wwan`;
//   as a repeater (#182) it is the only uplink and `orbo.ports setRoles` turns the Internet ports into LAN;
// - dual WAN: `mwan3` interfaces (track_ip, interval, down, up), members `<if>_m<metric>_w<weight>`,
//   policies `failover` and `balanced`, `default_rule_v4` (and `_v6` when present) pointing at one of them;
// - IPv6: `network.wan6` (`disabled`, `reqprefix`), `network.lan.ip6assign` and `dhcp.lan.ra`/`dhcpv6`;
// - DDNS: one `ddns` `service` section (`orbo`, or the first enabled one).
import type { ChangeOp, PortRoles, UciConfig, UciSection, UciValue, UplinkId, UplinkProto } from '$api';
import { uciText as sectionsText } from '$lib/uci-text';
import { dhcpErrors, readFree, readSfr, uplinkOff, type DhcpSettings } from '$lib/uplink/uplink';

export type Configs = Partial<Record<string, UciConfig>>;
type Values = Record<string, UciValue>;

export const opt = (s: UciSection | undefined, o: string): string | undefined => {
  const v = s?.[o];
  return typeof v === 'string' ? v : Array.isArray(v) ? v.join(' ') : undefined;
};
export const list = (s: UciSection | undefined, o: string): string[] => {
  const v = s?.[o];
  return Array.isArray(v) ? v.map(String) : typeof v === 'string' && v ? v.split(/\s+/) : [];
};
const sectionsOf = (cfg: UciConfig | undefined, type?: string): UciSection[] =>
  Object.values(cfg ?? {})
    .filter((s) => !type || s['.type'] === type)
    .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));

const IPV4 = /^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/;
export const isIpv4 = (s: string) => IPV4.test(s);
const HOST = /^(?=.{1,253}$)([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$/;
export const isHostname = (s: string) => HOST.test(s);
const intIn = (v: unknown, min: number, max: number) =>
  typeof v === 'number' && Number.isInteger(v) && v >= min && v <= max;

/**
 * Collects ops against a working copy of the configs: `set` only emits the options that change
 * ('' or [] deletes an option), `ensure` adds a named section when missing, and later calls see
 * sections added earlier in the same batch.
 */
export class Ops {
  ops: ChangeOp[] = [];
  #work: Configs;

  constructor(cfg: Configs) {
    this.#work = JSON.parse(JSON.stringify(cfg)) as Configs;
  }

  section(config: string, name: string): UciSection | undefined {
    return this.#work[config]?.[name];
  }

  sections(config: string, type?: string): UciSection[] {
    return sectionsOf(this.#work[config], type);
  }

  set(config: string, section: string, values: Values) {
    const s = this.section(config, section);
    if (!s) return;
    const changed: Values = {};
    for (const [k, v] of Object.entries(values)) {
      const cur = s[k];
      const same = Array.isArray(v)
        ? Array.isArray(cur)
          ? cur.join('\0') === v.join('\0')
          : v.length === 0
            ? cur === undefined
            : typeof cur === 'string' && v.length === 1 && cur === v[0]
        : v === ''
          ? cur === undefined
          : cur === v;
      if (same) continue;
      changed[k] = v;
      if (v === '' || (Array.isArray(v) && !v.length)) delete s[k];
      else s[k] = Array.isArray(v) ? [...v] : v;
    }
    if (Object.keys(changed).length) this.ops.push({ op: 'set', config, section, values: changed });
  }

  /** Set on an existing section, or add it with this name (empty values left out). */
  ensure(config: string, type: string, name: string, values: Values, onAdd: Values = {}) {
    if (this.section(config, name)) return this.set(config, name, values);
    const v: Values = Object.fromEntries(
      Object.entries({ ...onAdd, ...values }).filter(([, x]) => x !== '' && !(Array.isArray(x) && !x.length)),
    );
    this.ops.push({ op: 'add', config, type, name, values: v });
    const cfg = (this.#work[config] ??= {});
    cfg[name] = {
      '.anonymous': false,
      '.type': type,
      '.name': name,
      '.index': Object.keys(cfg).length,
      ...v,
    };
  }

  remove(config: string, section: string) {
    if (!this.section(config, section)) return;
    this.ops.push({ op: 'delete', config, section });
    delete this.#work[config]![section];
  }
}

/* ── uplinks ─────────────────────────────────────────────────────────── */

export const WIRED: UplinkId[] = ['wan', 'wan2'];

/** `vlan`, `macaddr` and the provider's settings of a DHCP uplink (#425): as in `WizardUplink`. */
export interface UplinkSettings extends DhcpSettings {
  name: string;
  proto: UplinkProto;
  pppoe?: { username: string; password: string; vlan?: number };
  static?: { address: string; mask: number; gateway: string; dns: string[] };
  modem?: { device: string; apn: string; pin?: string; username?: string; password?: string };
}

const splitDevice = (dev: string | undefined): { base?: string; vlan?: number } => {
  const m = /^(.+)\.(\d{1,4})$/.exec(dev ?? '');
  return m ? { base: m[1]!, vlan: +m[2]! } : { base: dev };
};

export function protoOf(s: UciSection | undefined): UplinkProto {
  const p = opt(s, 'proto');
  return p === 'pppoe' || p === 'static' ? p : p === 'modemmanager' ? 'modem' : 'dhcp';
}

/** The uplink as the edit dialog shows it. */
export function readUplink(cfg: Configs, id: UplinkId): UplinkSettings {
  const s = cfg.network?.[id];
  const proto = protoOf(s);
  const u: UplinkSettings = { name: opt(cfg.orbo?.[id], 'name') ?? '', proto };
  if (proto === 'dhcp') {
    // #425: the MAC address Orbo set, in its own section or in the board's or user's for that device.
    const dev =
      cfg.network?.[`orbo_dev_${id}`] ??
      sectionsOf(cfg.network, 'device').find((d) => opt(d, 'orbo_uplink') === id);
    const macaddr = opt(dev, 'macaddr');
    const state = cfg.orbo?.[`provider_${id}`];
    const { vlan } = splitDevice(opt(s, 'device'));
    if (opt(state, 'provider') === 'orange')
      u.orange = { username: opt(state, 'login') ?? '', macaddr: macaddr ?? '' };
    else if (opt(state, 'provider') === 'bouygues') u.bouygues = { macaddr: macaddr ?? '' };
    else if (opt(state, 'provider') === 'sfr') u.sfr = readSfr(s, macaddr);
    else if (opt(state, 'provider') === 'free') u.free = readFree(state, macaddr);
    else {
      if (vlan !== undefined) u.vlan = vlan;
      if (macaddr) u.macaddr = macaddr;
    }
  }
  if (proto === 'pppoe') {
    const { vlan } = splitDevice(opt(s, 'device'));
    u.pppoe = { username: opt(s, 'username') ?? '', password: opt(s, 'password') ?? '', vlan };
  }
  if (proto === 'static') {
    const [address = '', bits] = (opt(s, 'ipaddr') ?? '').split('/');
    const mask = bits ? +bits : maskBits(opt(s, 'netmask')) || 24;
    u.static = { address, mask, gateway: opt(s, 'gateway') ?? '', dns: list(s, 'dns') };
  }
  if (proto === 'modem')
    u.modem = {
      device: opt(s, 'device') ?? '',
      apn: opt(s, 'apn') ?? '',
      pin: opt(s, 'pincode'),
      username: opt(s, 'username'),
      password: opt(s, 'password'),
    };
  return u;
}

function maskBits(netmask: string | undefined): number {
  if (!netmask || !isIpv4(netmask)) return 0;
  return netmask.split('.').reduce((n, b) => n + (+b).toString(2).replace(/0/g, '').length, 0);
}

/** Field errors, keyed like the dialog's fields (`name`, `pppoe.username`, `static.address`, …). */
/** `saved`: the Orange login whose password the router has (#425). */
export function uplinkErrors(u: UplinkSettings, saved?: string): Record<string, string> {
  const e: Record<string, string> = dhcpErrors(u, saved);
  if (u.name.length > 32) e.name = 'too-long';
  if (u.proto === 'pppoe') {
    if (!u.pppoe?.username) e['pppoe.username'] = 'required';
    if (!u.pppoe?.password) e['pppoe.password'] = 'required';
    if (u.pppoe?.vlan !== undefined && !intIn(u.pppoe.vlan, 1, 4094)) e['pppoe.vlan'] = 'out-of-range';
  }
  if (u.proto === 'static') {
    const s = u.static;
    if (!s?.address) e['static.address'] = 'required';
    else if (!isIpv4(s.address)) e['static.address'] = 'bad-value';
    if (!intIn(s?.mask, 1, 32)) e['static.mask'] = 'out-of-range';
    if (!s?.gateway) e['static.gateway'] = 'required';
    else if (!isIpv4(s.gateway)) e['static.gateway'] = 'bad-value';
    if (s?.dns.some((d) => !isIpv4(d))) e['static.dns'] = 'bad-value';
  }
  if (u.proto === 'modem') {
    if (!u.modem?.device) e['modem.device'] = 'required';
    if (!u.modem?.apn) e['modem.apn'] = 'required';
    if (u.modem?.pin && !/^\d{4,8}$/.test(u.modem.pin)) e['modem.pin'] = 'bad-value';
  }
  return e;
}

/** Ops for a new uplink (4G as `wan2`); one that exists goes through `wan.setUplink` (#425). */
export function uplinkOps(o: Ops, id: UplinkId, u: UplinkSettings) {
  const cur = o.section('network', id);
  const { base } = splitDevice(opt(cur, 'device'));
  const values: Values = {
    proto: u.proto === 'modem' ? 'modemmanager' : u.proto,
    username: '',
    password: '',
    ipaddr: '',
    netmask: '',
    gateway: '',
    dns: [],
    apn: '',
    pincode: '',
  };
  if (u.proto === 'pppoe' && u.pppoe) {
    Object.assign(values, { username: u.pppoe.username, password: u.pppoe.password });
    if (base) values.device = u.pppoe.vlan ? `${base}.${u.pppoe.vlan}` : base;
  } else if (u.proto === 'modem' && u.modem) {
    Object.assign(values, {
      device: u.modem.device,
      apn: u.modem.apn,
      pincode: u.modem.pin ?? '',
      username: u.modem.username ?? '',
      password: u.modem.password ?? '',
    });
  } else if (base) values.device = base;
  if (u.proto === 'static' && u.static)
    Object.assign(values, {
      ipaddr: `${u.static.address}/${u.static.mask}`,
      gateway: u.static.gateway,
      dns: u.static.dns,
    });
  if (!cur) {
    o.ensure('network', 'interface', id, values, { metric: id === 'wan' ? '10' : '20' });
    joinZone(o, 'wan', id);
  } else o.set('network', id, values);
  nameOps(o, id, u.name);
}

export function nameOps(o: Ops, id: UplinkId, name: string) {
  if (name || o.section('orbo', id)) o.ensure('orbo', 'uplink', id, { name: name.trim() });
}

/** Add `network` to the firewall zone named `zone`. */
function joinZone(o: Ops, zone: string, network: string) {
  const z = o.sections('firewall', 'zone').find((s) => opt(s, 'name') === zone);
  if (!z) return;
  const nets = list(z, 'network');
  if (!nets.includes(network)) o.set('firewall', z['.name'], { network: [...nets, network] });
}

/* ── Wi-Fi uplink (WWAN) ─────────────────────────────────────────────── */

export interface WwanSettings {
  radio: string;
  ssid: string;
  bssid?: string;
  encryption: 'sae-mixed' | 'sae' | 'psk2' | 'none';
  key?: string;
  name: string;
}

export function wwanErrors(w: WwanSettings): Record<string, string> {
  const e: Record<string, string> = {};
  if (!w.ssid) e.ssid = 'required';
  if (w.encryption !== 'none') {
    const n = new TextEncoder().encode(w.key ?? '').length;
    if (!w.key) e.key = 'required';
    else if (n < 8) e.key = 'too-short';
    else if (n > 63) e.key = 'too-long';
  }
  if (w.name.length > 32) e.name = 'too-long';
  return e;
}

/** Join an upstream Wi-Fi as an uplink. `dual`: mwan3 with it as the last backup (see `withUplink`). */
export function wwanOps(o: Ops, w: WwanSettings, dual: DualSettings | null) {
  o.ensure('wireless', 'wifi-iface', 'wwan', {
    device: w.radio,
    mode: 'sta',
    network: 'wwan',
    ssid: w.ssid,
    bssid: w.bssid ?? '',
    encryption: w.encryption,
    key: w.encryption === 'none' ? '' : (w.key ?? ''),
    disabled: '',
  });
  o.ensure('network', 'interface', 'wwan', { proto: 'dhcp', metric: '30', disabled: '' });
  if (!o.sections('firewall', 'zone').some((z) => opt(z, 'name') === 'wwan')) {
    o.ensure('firewall', 'zone', 'orbo_wwan', {
      name: 'wwan',
      network: ['wwan'],
      input: 'REJECT',
      output: 'ACCEPT',
      forward: 'REJECT',
      masq: '1',
      mtu_fix: '1',
    });
  }
  const fwd = o
    .sections('firewall', 'forwarding')
    .some((f) => opt(f, 'src') === 'lan' && opt(f, 'dest') === 'wwan');
  if (!fwd) o.ensure('firewall', 'forwarding', 'orbo_lan_wwan', { src: 'lan', dest: 'wwan' });
  nameOps(o, 'wwan', w.name);
  if (dual) dualOps(o, dual);
}

/** Leave the upstream Wi-Fi: everything `wwanOps` added. */
export function removeWwanOps(o: Ops, dual: DualSettings | null) {
  o.remove('wireless', 'wwan');
  o.remove('network', 'wwan');
  o.remove('orbo', 'wwan');
  o.remove('firewall', 'orbo_wwan');
  o.remove('firewall', 'orbo_lan_wwan');
  if (dual?.members.some((m) => m.interface === 'wwan')) {
    dualOps(o, { ...dual, members: dual.members.filter((m) => m.interface !== 'wwan') });
    for (const m of o.sections('mwan3', 'member'))
      if (opt(m, 'interface') === 'wwan') o.remove('mwan3', m['.name']);
    o.remove('mwan3', 'wwan');
  }
}

/* ── wwan band (#286) ────────────────────────────────────────────────── */

const WWAN_ENC: WwanSettings['encryption'][] = ['sae-mixed', 'sae', 'psk2', 'none'];

/** The Wi-Fi uplink as the edit dialog shows it (`wireless.wwan`, name from `orbo.wwan`), or null. */
export function readWwan(cfg: Configs): WwanSettings | null {
  const w = cfg.wireless?.wwan;
  if (!w || opt(w, 'mode') !== 'sta') return null;
  const raw = opt(w, 'encryption') ?? 'none';
  const base = raw.split('+')[0]!;
  const encryption = WWAN_ENC.includes(base as WwanSettings['encryption'])
    ? (base as WwanSettings['encryption'])
    : base.startsWith('sae')
      ? 'sae-mixed'
      : base.startsWith('psk')
        ? 'psk2'
        : 'none';
  const bssid = opt(w, 'bssid');
  return {
    radio: opt(w, 'device') ?? '',
    ssid: opt(w, 'ssid') ?? '',
    ...(bssid ? { bssid } : {}),
    encryption,
    ...(encryption !== 'none' ? { key: opt(w, 'key') ?? '' } : {}),
    name: opt(cfg.orbo?.wwan, 'name') ?? '',
  };
}

/** Radios with a known band, from `wireless` (when `orbo.wan wwanInfo` is not there yet). */
export function radiosOf(cfg: Configs): { radio: string; band: '2g' | '5g' | '6g' }[] {
  return sectionsOf(cfg.wireless, 'wifi-device')
    .map((s) => ({ radio: s['.name'], band: opt(s, 'band') as '2g' | '5g' | '6g' }))
    .filter((r) => ['2g', '5g', '6g'].includes(r.band));
}

/** netifd dhcp `clientid` that keeps the lease of a MAC address ("01" + the address), or undefined. */
export function clientIdOf(mac: string | undefined): string | undefined {
  return mac && /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/i.test(mac)
    ? `01${mac.replace(/:/g, '').toLowerCase()}`
    : undefined;
}

/**
 * Edit the Wi-Fi uplink in place. A pinned BSSID only stays while the network and the radio do. Moving
 * to another radio in bridge mode (#232) changes the station's MAC address, and the box's lease is
 * Orbo's address on its network: the old client identifier (`network.wwan.clientid`) asks for the same
 * lease, when none is set yet.
 */
export function wwanEditOps(
  o: Ops,
  cfg: Configs,
  w: WwanSettings,
  dual: DualSettings | null,
  macaddr?: string,
) {
  const cur = readWwan(cfg);
  const same = cur && cur.ssid === w.ssid && cur.radio === w.radio;
  const { bssid, ...rest } = w;
  wwanOps(o, { ...rest, ...(same && bssid ? { bssid } : {}) }, dual);
  const id = clientIdOf(macaddr);
  if (cur && cur.radio !== w.radio && isBridge(cfg) && id && !opt(cfg.network?.wwan, 'clientid'))
    o.set('network', 'wwan', { clientid: id });
}

/* ── repeater mode (#182) ────────────────────────────────────────────── */

/**
 * The router has a Wi-Fi uplink, as `orbo.ports setRoles` sees it: `wireless.wwan` in `sta` mode, not
 * disabled, and `network.wwan` not disabled. A port map without `wan` is then allowed.
 */
export function hasWwan(cfg: Configs): boolean {
  const w = cfg.wireless?.wwan;
  const n = cfg.network?.wwan;
  return !!w && opt(w, 'mode') === 'sta' && opt(w, 'disabled') !== '1' && !!n && opt(n, 'disabled') !== '1';
}

/** A wired (or 4G) uplink is configured and not disabled. */
export const hasWired = (cfg: Configs) =>
  WIRED.some((id) => !!cfg.network?.[id] && !uplinkOff(cfg.network[id]));

/** Repeater mode: the Wi-Fi uplink is the only uplink (every Ethernet port is LAN). */
export const isRepeater = (cfg: Configs) => hasWwan(cfg) && !hasWired(cfg);

/** The port roles of repeater mode: the Internet ports (`wan`, `wan2`) become LAN ports. */
export function repeaterRoles(roles: PortRoles): PortRoles {
  return Object.fromEntries(
    Object.entries(roles).map(([d, r]) => [d, r === 'wan' || r === 'wan2' ? 'lan' : r]),
  );
}

/* ── bridge mode (#232) ──────────────────────────────────────────────── */

/**
 * Bridge mode: `network.relay` (proto relay, relayd) joins the LAN ports to the Wi-Fi uplink, so wired
 * devices get addresses from the box. `orbo.wan setBridge` builds the ops on the router.
 */
export const isBridge = (cfg: Configs) =>
  opt(cfg.network?.relay, 'proto') === 'relay' && opt(cfg.network?.relay, 'disabled') !== '1';

const FALLBACKS = ['192.168.254.1', '10.254.254.1'];
const ipInt = (ip: string) => ip.split('.').reduce((n, b) => n * 256 + +b, 0);
const sameNet = (a: string, b: string, mask: number) =>
  Math.floor(ipInt(a) / 2 ** (32 - mask)) === Math.floor(ipInt(b) / 2 ** (32 - mask));

/** Orbo's default address on the LAN ports in bridge mode: outside the box's network (the `wwan` address). */
export function bridgeFallback(wwan?: { address: string; mask: number }): { address: string; mask: number } {
  const address =
    FALLBACKS.find((a) => !wwan || !sameNet(a, wwan.address, Math.min(24, wwan.mask))) ?? FALLBACKS[0]!;
  return { address, mask: 24 };
}

/** The router's own LAN address that bridge mode keeps for router mode (`orbo.bridge.lan_ipaddr`). */
export function routedLan(cfg: Configs): { address: string; mask: number } | undefined {
  const m = /^(\d+\.\d+\.\d+\.\d+)\/(\d+)$/.exec(opt(cfg.orbo?.bridge, 'lan_ipaddr') ?? '');
  return m ? { address: m[1]!, mask: +m[2]! } : undefined;
}

/* ── dual WAN (mwan3) ────────────────────────────────────────────────── */

export type Policy = 'failover' | 'balance';

export interface HealthSettings {
  track_ip: string[];
  /** Seconds between checks. */
  interval: number;
  /** Missed replies before an uplink is down. */
  down: number;
  /** Replies before it is up again. */
  up: number;
}

export interface DualSettings {
  policy: Policy;
  /** In priority order (failover). `weight` shares traffic in load balancing; Wi-Fi stays a backup. */
  members: { interface: UplinkId; weight: number }[];
  health: HealthSettings;
}

/** Health checks for a new dual-WAN setup (the wizard's defaults). */
export const DEFAULT_HEALTH: HealthSettings = {
  track_ip: ['1.1.1.1', '9.9.9.9'],
  interval: 5,
  down: 3,
  up: 3,
};

/** Dual WAN after adding `id` as the lowest-priority uplink: from scratch when only `wan` existed. */
export function withUplink(cfg: Configs, dual: DualSettings | null, id: UplinkId): DualSettings | null {
  if (dual)
    return dual.members.some((m) => m.interface === id)
      ? dual
      : { ...dual, members: [...dual.members, { interface: id, weight: 1 }] };
  const others = (['wan', 'wan2'] as UplinkId[]).filter(
    (x) => x !== id && cfg.network?.[x] && !uplinkOff(cfg.network[x]),
  );
  if (!others.length) return null;
  return {
    policy: 'failover',
    members: [...others, id].map((x) => ({ interface: x, weight: 1 })),
    health: { ...DEFAULT_HEALTH, track_ip: [...DEFAULT_HEALTH.track_ip] },
  };
}

const POLICY_SECTION: Record<Policy, string> = { failover: 'failover', balance: 'balanced' };
const UPLINKS: UplinkId[] = ['wan', 'wan2', 'wwan'];
const isUplink = (s: string | undefined): s is UplinkId => UPLINKS.includes(s as UplinkId);

function policyMembers(mwan3: UciConfig | undefined, policy: string) {
  return list(mwan3?.[policy], 'use_member')
    .map((n) => mwan3?.[n])
    .filter((m): m is UciSection => !!m && isUplink(opt(m, 'interface')))
    .map((m) => ({
      interface: opt(m, 'interface') as UplinkId,
      metric: +(opt(m, 'metric') ?? 1),
      weight: +(opt(m, 'weight') ?? 1),
    }));
}

/** Dual WAN as configured, or null when mwan3 manages fewer than two uplinks. */
export function readDual(cfg: Configs): DualSettings | null {
  const mwan3 = cfg.mwan3;
  const ifaces = sectionsOf(mwan3, 'interface').filter(
    (s) => isUplink(s['.name']) && opt(s, 'enabled') !== '0' && cfg.network?.[s['.name']],
  );
  if (ifaces.length < 2) return null;
  const rule = opt(mwan3?.default_rule_v4, 'use_policy');
  const policy: Policy = rule === 'balanced' ? 'balance' : 'failover';
  const order = policyMembers(mwan3, 'failover').sort((a, b) => a.metric - b.metric);
  const weights = new Map(policyMembers(mwan3, 'balanced').map((m) => [m.interface, m.weight]));
  const ids = [...new Set([...order.map((m) => m.interface), ...ifaces.map((s) => s['.name'] as UplinkId)])];
  const first = ifaces[0];
  return {
    policy,
    members: ids
      .filter((id) => ifaces.some((s) => s['.name'] === id))
      .map((id) => ({ interface: id, weight: weights.get(id) ?? 1 })),
    health: {
      track_ip: list(first, 'track_ip'),
      interval: +(opt(first, 'interval') ?? 5),
      down: +(opt(first, 'down') ?? 5),
      up: +(opt(first, 'up') ?? 5),
    },
  };
}

export function healthErrors(h: HealthSettings): Record<string, string> {
  const e: Record<string, string> = {};
  if (!h.track_ip.length) e.track_ip = 'required';
  else if (h.track_ip.length > 4) e.track_ip = 'too-many';
  else if (h.track_ip.some((ip) => !isIpv4(ip))) e.track_ip = 'bad-value';
  if (!intIn(h.interval, 1, 60)) e.interval = 'out-of-range';
  if (!intIn(h.down, 1, 10)) e.down = 'out-of-range';
  if (!intIn(h.up, 1, 10)) e.up = 'out-of-range';
  return e;
}

export function weightErrors(d: DualSettings): Record<string, string> {
  const e: Record<string, string> = {};
  d.members.forEach((m) => {
    if (!intIn(m.weight, 1, 10)) e[`weight.${m.interface}`] = 'out-of-range';
  });
  return e;
}

/** An existing member for this interface and metric (and weight, when given), or a new one. */
function memberFor(o: Ops, id: UplinkId, metric: number, weight?: number): string {
  const found = o
    .sections('mwan3', 'member')
    .find(
      (m) =>
        opt(m, 'interface') === id &&
        +(opt(m, 'metric') ?? 1) === metric &&
        (weight === undefined || +(opt(m, 'weight') ?? 1) === weight),
    );
  if (found) return found['.name'];
  const name = `${id}_m${metric}_w${weight ?? 1}`;
  o.ensure('mwan3', 'member', name, { interface: id, metric: String(metric), weight: String(weight ?? 1) });
  return name;
}

/**
 * mwan3 for these uplinks: tracked interfaces, both policies (failover in member order, load balancing
 * by weight with the Wi-Fi uplink as a backup) and the default rules pointing at the chosen one.
 */
export function dualOps(o: Ops, d: DualSettings) {
  const h = d.health;
  for (const m of d.members)
    o.ensure(
      'mwan3',
      'interface',
      m.interface,
      {
        enabled: '1',
        track_ip: h.track_ip,
        interval: String(h.interval),
        down: String(h.down),
        up: String(h.up),
      },
      { family: 'ipv4', reliability: '1' },
    );
  const failover = d.members.map((m, i) => memberFor(o, m.interface, i + 1));
  const balanced = d.members.map((m) =>
    m.interface === 'wwan' && d.members.length > 1
      ? memberFor(o, 'wwan', 2, 1)
      : memberFor(o, m.interface, 1, m.weight),
  );
  o.ensure('mwan3', 'policy', 'failover', { use_member: failover }, { last_resort: 'unreachable' });
  o.ensure('mwan3', 'policy', 'balanced', { use_member: balanced }, { last_resort: 'unreachable' });
  const use = POLICY_SECTION[d.policy];
  o.ensure('mwan3', 'rule', 'default_rule_v4', { use_policy: use }, { dest_ip: '0.0.0.0/0', family: 'ipv4' });
  if (o.section('mwan3', 'default_rule_v6')) o.set('mwan3', 'default_rule_v6', { use_policy: use });
}

/* ── IPv6 ────────────────────────────────────────────────────────────── */

export interface Ipv6Settings {
  /** `network.wan6` is present and not disabled. */
  enabled: boolean;
  /** Requested prefix length, or `auto`. */
  reqprefix: 'auto' | '48' | '56' | '60' | '64';
  /** Home devices get addresses from the prefix (`lan.ip6assign`, router advertisements). */
  lan: boolean;
}

export const PREFIXES: Ipv6Settings['reqprefix'][] = ['auto', '48', '56', '60', '64'];

export function readIpv6(cfg: Configs): Ipv6Settings {
  const wan6 = cfg.network?.wan6;
  const req = opt(wan6, 'reqprefix') ?? 'auto';
  return {
    enabled: !!wan6 && opt(wan6, 'disabled') !== '1',
    reqprefix: (PREFIXES as string[]).includes(req) ? (req as Ipv6Settings['reqprefix']) : 'auto',
    lan: !!opt(cfg.network?.lan, 'ip6assign') && opt(cfg.dhcp?.lan, 'ra') !== 'disabled',
  };
}

export function ipv6Ops(o: Ops, v: Ipv6Settings) {
  if (o.section('network', 'wan6'))
    o.set('network', 'wan6', { disabled: v.enabled ? '' : '1', reqprefix: v.reqprefix });
  else if (v.enabled) {
    o.ensure('network', 'interface', 'wan6', {
      device: '@wan',
      proto: 'dhcpv6',
      reqaddress: 'try',
      reqprefix: v.reqprefix,
    });
    joinZone(o, 'wan', 'wan6');
  }
  const lan = o.section('network', 'lan');
  const before = !!opt(lan, 'ip6assign') && opt(o.section('dhcp', 'lan'), 'ra') !== 'disabled';
  if (lan) o.set('network', 'lan', { ip6assign: v.lan ? (opt(lan, 'ip6assign') ?? '64') : '' });
  if (before !== v.lan && o.section('dhcp', 'lan')) {
    const mode = v.lan ? 'server' : 'disabled';
    o.set('dhcp', 'lan', { ra: mode, dhcpv6: mode });
  }
}

/* ── Dynamic DNS (ddns-scripts) ──────────────────────────────────────── */

/** Providers offered in the dialog: `service_name` values of ddns-scripts. */
export const DDNS_PROVIDERS = [
  'duckdns.org',
  'cloudflare.com-v4',
  'dynv6.com',
  'desec.io',
  'no-ip.com',
  'freedns.afraid.org',
] as const;
/** Providers that only need a token (ddns-scripts wants a placeholder user name). */
const TOKEN_ONLY = new Set(['duckdns.org', 'dynv6.com', 'desec.io', 'freedns.afraid.org']);
export const needsUser = (provider: string) => !TOKEN_ONLY.has(provider);

export interface DdnsSettings {
  /** Section name; `orbo` for a new one. */
  section: string;
  enabled: boolean;
  provider: string;
  hostname: string;
  username: string;
  password: string;
  /** Uplink whose address is published. */
  interface: string;
}

/** The service Orbo shows: `ddns.orbo`, else the first enabled service. Null when none is set up. */
export function readDdns(ddns: UciConfig | undefined): DdnsSettings | null {
  const all = sectionsOf(ddns, 'service');
  const s = ddns?.orbo?.['.type'] === 'service' ? ddns.orbo : all.find((x) => opt(x, 'enabled') === '1');
  if (!s) return null;
  return {
    section: s['.name'],
    enabled: opt(s, 'enabled') === '1',
    provider: opt(s, 'service_name') ?? '',
    hostname: opt(s, 'lookup_host') ?? opt(s, 'domain') ?? '',
    username: opt(s, 'username') ?? '',
    password: opt(s, 'password') ?? '',
    interface: opt(s, 'ip_network') ?? opt(s, 'interface') ?? 'wan',
  };
}

export function ddnsErrors(d: DdnsSettings): Record<string, string> {
  const e: Record<string, string> = {};
  if (!d.provider) e.provider = 'required';
  if (!d.hostname) e.hostname = 'required';
  else if (!isHostname(d.hostname)) e.hostname = 'bad-value';
  if (needsUser(d.provider) && !d.username) e.username = 'required';
  if (!d.password) e.password = 'required';
  return e;
}

export function ddnsOps(o: Ops, d: DdnsSettings) {
  o.ensure('ddns', 'service', d.section, {
    enabled: d.enabled ? '1' : '0',
    service_name: d.provider,
    lookup_host: d.hostname,
    domain: d.hostname,
    username: needsUser(d.provider) ? d.username : d.username || 'NA',
    password: d.password,
    interface: d.interface,
    ip_source: 'network',
    ip_network: d.interface,
    use_ipv6: '0',
  });
}

/* ── advanced details ────────────────────────────────────────────────── */

const SECRET = new Set(['password', 'key', 'pincode', 'sendopts', 'secretopts']);

/** `/etc/config`-style text for some sections, secrets masked. */
export const uciText = (sections: (UciSection | undefined)[]): string =>
  sectionsText(sections, { indent: '    ', secret: SECRET });

export const build = (cfg: Configs, f: (o: Ops) => void): ChangeOp[] => {
  const o = new Ops(cfg);
  f(o);
  return o.ops;
};
