// vpn (#54): `orbo.vpn` in the mock, as pure functions of the config. It mirrors
// router/lib/orbo/vpn.uc (the source of truth, docs/api.md › orbo.vpn): read the server, peers and
// clients back from UCI, validate, and turn requests into change ops for safe apply. Keys are fake
// but well-formed; live handshake and traffic data come from the demo home on the VPN board.
import type {
  ChangeOp,
  UciSection,
  UciValue,
  VpnAccess,
  VpnClient,
  VpnClientDevice,
  VpnClientDeviceInput,
  VpnPeer,
  VpnServer,
  VpnServerSettings,
  VpnStatus,
} from '../api/types';
import { hash } from './clock';
import type { Configs } from './uci';

export const SERVER_LABEL = 'VPN server';
export const CLIENT_LABEL = 'VPN client';
const SERVER = 'wg0';
const PEER_TYPE = 'wireguard_wg0';
const DEFAULT_PORT = 51820;
const MAX_CLIENTS = 8;
/** The demo server's public key (VPN board). */
export const DEMO_SERVER_PUBLIC = 'hR3n9xVq2LkT8mYc0pWzFs6bJ4dA1uGeKoN7iXyQ5Ew=';
const KEY = /^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw480]=$/;
const MAC = /^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$/;
const HOST = /^[A-Za-z0-9]([A-Za-z0-9-]{0,62})(\.[A-Za-z0-9]([A-Za-z0-9-]{0,62}))*\.?$/;

type Fields = Record<string, string>;

/* ── helpers ─────────────────────────────────────────────────────────── */

const sections = (cfg: Configs, config: string, type?: string): UciSection[] =>
  Object.values(cfg[config] ?? {})
    .filter((s) => type === undefined || s['.type'] === type)
    .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));
const opt = (s: UciSection | undefined, o: string): string | undefined =>
  typeof s?.[o] === 'string' ? (s[o] as string) : undefined;
const list = (s: UciSection | undefined, o: string): string[] => {
  const v = s?.[o];
  return Array.isArray(v) ? v : typeof v === 'string' ? v.split(/\s+/).filter(Boolean) : [];
};

const isIpv4 = (s: unknown): s is string =>
  typeof s === 'string' &&
  /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.test(s) &&
  s.split('.').every((p) => +p <= 255 && (p.length === 1 || p[0] !== '0'));
const ipInt = (s: string) => s.split('.').reduce((n, p) => n * 256 + +p, 0);
const intIp = (n: number) => [24, 16, 8, 0].map((b) => Math.floor(n / 2 ** b) % 256).join('.');
const netOf = (ip: string, mask: number) => {
  const size = 2 ** (32 - mask);
  return Math.floor(ipInt(ip) / size) * size;
};

function cidr(v: string | undefined): { address: string; mask: number } | null {
  const m = /^([\d.]+)\/(\d+)$/.exec(v ?? '');
  if (m) return isIpv4(m[1]) && +m[2]! <= 32 ? { address: m[1]!, mask: +m[2]! } : null;
  return isIpv4(v) ? { address: v, mask: 24 } : null;
}
const cidrStr = (c: { address: string; mask: number }) => `${intIp(netOf(c.address, c.mask))}/${c.mask}`;
const overlaps = (a: { address: string; mask: number }, b: { address: string; mask: number }) => {
  const m = Math.min(a.mask, b.mask);
  return netOf(a.address, m) === netOf(b.address, m);
};

export const isKey = (s: unknown): s is string => typeof s === 'string' && KEY.test(s);
/** Host name, IPv4 or IPv6 address (as is_host in router/lib/orbo/vpn.uc). */
function isHost(s: string): boolean {
  if (!s.length || s.length > 253) return false;
  return HOST.test(s) || (s.includes(':') && /^[0-9A-Fa-f:.]+$/.test(s));
}
const isLabel = (s: unknown): s is string =>
  typeof s === 'string' &&
  s.trim().length > 0 &&
  s.length <= 64 &&
  ![...s].some((ch) => ch.charCodeAt(0) < 32 || ch.charCodeAt(0) === 127);
const macId = (mac: string) => mac.replace(/:/g, '').toLowerCase();
const bracket = (h: string) => (h.includes(':') ? `[${h}]` : h);

/** A well-formed fake WireGuard key (44 characters, valid last character). */
export function fakeKey(seed: string): string {
  const abc = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  let out = '';
  for (let i = 0; i < 42; i++) out += abc[hash(`${seed}:${i}`) % 64];
  return `${out}A=`;
}

/** Op list with `ensure` (add or set, leaving out unchanged values) and `remove`. */
function ops(cfg: Configs) {
  const out: ChangeOp[] = [];
  const added = new Set<string>();
  const removed = new Set<string>();
  const has = (c: string, n: string) =>
    !removed.has(`${c}.${n}`) && (added.has(`${c}.${n}`) || !!cfg[c]?.[n]);
  return {
    out,
    ensure(config: string, type: string, name: string, values: Record<string, UciValue | undefined>) {
      const s = cfg[config]?.[name];
      if (!has(config, name) || removed.has(`${config}.${name}`)) {
        const v: Record<string, UciValue> = {};
        for (const [k, x] of Object.entries(values))
          if (x !== undefined && x !== '' && !(Array.isArray(x) && !x.length)) v[k] = x;
        out.push({ op: 'add', config, type, name, values: v });
        added.add(`${config}.${name}`);
        removed.delete(`${config}.${name}`);
        return;
      }
      const v: Record<string, UciValue> = {};
      for (const [k, x] of Object.entries(values)) {
        if (x === undefined) continue;
        const cur = s?.[k];
        const same = Array.isArray(x)
          ? Array.isArray(cur) && cur.join('\0') === x.join('\0')
          : x === ''
            ? cur === undefined
            : cur === x;
        if (!same) v[k] = x;
      }
      if (Object.keys(v).length) out.push({ op: 'set', config, section: name, values: v });
    },
    remove(config: string, name: string) {
      if (!has(config, name)) return;
      out.push({ op: 'delete', config, section: name });
      removed.add(`${config}.${name}`);
      added.delete(`${config}.${name}`);
    },
  };
}

/* ── reading ─────────────────────────────────────────────────────────── */

const lanonlyRule = (id: string) => `orbo_lanonly_${id}`;

interface ServerConf {
  enabled: boolean;
  port: number;
  address: string;
  subnet: string;
  endpoint?: string;
}

export function serverOf(cfg: Configs): ServerConf | null {
  const s = cfg.network?.[SERVER];
  if (!s || opt(s, 'proto') !== 'wireguard') return null;
  const net = list(s, 'addresses').map(cidr).find(Boolean);
  if (!net) return null;
  const endpoint = opt(cfg.orbo?.vpn_server, 'endpoint');
  return {
    enabled: opt(s, 'disabled') !== '1',
    port: +(opt(s, 'listen_port') ?? DEFAULT_PORT),
    address: net.address,
    subnet: cidrStr(net),
    ...(endpoint ? { endpoint } : {}),
  };
}

interface PeerConf {
  id: string;
  name: string;
  address: string;
  access: VpnAccess;
  enabled: boolean;
  public_key: string;
}

export function peersOf(cfg: Configs): PeerConf[] {
  return sections(cfg, 'network', PEER_TYPE).map((s) => ({
    id: s['.name'],
    name: opt(s, 'description') ?? '',
    address: (list(s, 'allowed_ips')[0] ?? '').replace(/\/32$/, ''),
    access: cfg.firewall?.[lanonlyRule(s['.name'])] ? 'lan' : 'full',
    enabled: opt(s, 'disabled') !== '1',
    public_key: opt(s, 'public_key') ?? '',
  }));
}

const clientIds = (cfg: Configs) =>
  sections(cfg, 'orbo', 'vpn_client')
    .map((s) => s['.name'])
    .filter((n) => /^orbo_vpnc[1-9]$/.test(n));
const tableOf = (id: string) => `${1000 + +id.slice(9)}`;

function devicesOf(cfg: Configs, id: string): VpnClientDevice[] {
  return list(cfg.orbo?.[id], 'device').flatMap((d) => {
    const [mac, ip, kill] = d.split(',');
    return mac && MAC.test(mac) && isIpv4(ip)
      ? [{ mac: mac.toUpperCase(), ip, kill_switch: kill !== '0' }]
      : [];
  });
}

interface ClientConf {
  id: string;
  name: string;
  enabled: boolean;
  endpoint: string | null;
  addresses: string[];
  devices: VpnClientDevice[];
}

export function clientsOf(cfg: Configs): ClientConf[] {
  return clientIds(cfg).map((id) => {
    const s = cfg.network?.[id];
    const peer = sections(cfg, 'network', `wireguard_${id}`)[0];
    const host = opt(peer, 'endpoint_host');
    return {
      id,
      name: opt(cfg.orbo?.[id], 'name') ?? id,
      enabled: !!s && opt(s, 'disabled') !== '1',
      endpoint: host ? `${bracket(host)}:${opt(peer, 'endpoint_port') ?? DEFAULT_PORT}` : null,
      addresses: list(s, 'addresses'),
      devices: devicesOf(cfg, id),
    };
  });
}

/* ── status ──────────────────────────────────────────────────────────── */

/** Live tunnel data of the demo: Sam's phone is connected, the travel laptop was 3 days ago. */
function live(id: string, now: number, start: number, connectedSince: number | null) {
  const t = Math.floor(now / 1000);
  if (id === 'orbo_peer_1') {
    const up = Math.max(0, t - Math.floor(start / 1000));
    return {
      connected: true,
      last_handshake: t - 60,
      rx_bytes: 120e6 + up * 1200,
      tx_bytes: 18e6 + up * 300,
    };
  }
  if (id === 'orbo_peer_2')
    return { connected: false, last_handshake: t - 3 * 86400, rx_bytes: 0, tx_bytes: 0 };
  if (connectedSince !== null) {
    const age = Math.max(0, t - connectedSince);
    return { connected: true, last_handshake: t - (age % 120), rx_bytes: age * 9000, tx_bytes: age * 1500 };
  }
  return { connected: false, rx_bytes: 0, tx_bytes: 0 };
}

/**
 * `orbo.vpn status`. `cfg` is the caller's view (staged changes included), `running` what the
 * router runs: only a running, enabled interface is up.
 */
export function status(
  cfg: Configs,
  running: Configs,
  now: number,
  start: number,
  wanAddress: string,
): VpnStatus {
  const srv = serverOf(cfg);
  const runSrv = serverOf(running);
  const server: VpnServer | null = srv
    ? {
        interface: SERVER,
        enabled: srv.enabled,
        up: !!runSrv?.enabled,
        port: srv.port,
        address: srv.address,
        subnet: srv.subnet,
        ...(srv.endpoint ? { endpoint: srv.endpoint } : {}),
        wan_address: wanAddress,
        public_key: DEMO_SERVER_PUBLIC,
      }
    : null;
  const runPeers = new Set(
    peersOf(running)
      .filter((p) => p.enabled)
      .map((p) => p.id),
  );
  const peers: VpnPeer[] = peersOf(cfg).map((p) => {
    const l =
      runSrv?.enabled && runPeers.has(p.id)
        ? live(p.id, now, start, null)
        : { connected: false, rx_bytes: 0, tx_bytes: 0 };
    return { ...p, ...l };
  });
  const runClients = new Map(clientsOf(running).map((c) => [c.id, c]));
  const clients: VpnClient[] = clientsOf(cfg).map((c) => {
    const up = !!runClients.get(c.id)?.enabled;
    return { ...c, up, ...live(c.id, now, start, up ? Math.floor(start / 1000) : null) };
  });
  return { server, peers, clients };
}

/* ── server ──────────────────────────────────────────────────────────── */

function otherNets(cfg: Configs, except: string[]) {
  return sections(cfg, 'network', 'interface')
    .filter((s) => !except.includes(s['.name']) && s['.name'] !== 'loopback')
    .map((s) =>
      opt(s, 'proto') === 'wireguard'
        ? list(s, 'addresses').map(cidr).find(Boolean)
        : opt(s, 'proto') === 'static'
          ? cidr(opt(s, 'ipaddr'))
          : null,
    )
    .filter((c): c is { address: string; mask: number } => !!c);
}

export function validateServer(cfg: Configs, a: VpnServerSettings): Fields | null {
  const f: Fields = {};
  const cur = serverOf(cfg);
  if (cfg.network?.[SERVER] && !cur) f.interface = 'exists';
  if (typeof a?.enabled !== 'boolean') f.enabled = 'required';
  if (a?.port !== undefined && (!Number.isInteger(a.port) || a.port < 1 || a.port > 65535))
    f.port = 'out-of-range';
  if (a?.subnet !== undefined) {
    const c = a.subnet.includes('/') ? cidr(a.subnet) : null;
    if (!c || c.mask < 16 || c.mask > 29) f.subnet = 'bad-value';
    else if (ipInt(c.address) === netOf(c.address, c.mask) + 2 ** (32 - c.mask) - 1) f.subnet = 'bad-value';
    else if (otherNets(cfg, [SERVER]).some((o) => overlaps(c, o))) f.subnet = 'not-allowed';
    else if (peersOf(cfg).length && cur && cidrStr(c) !== cur.subnet) f.subnet = 'not-allowed';
  }
  if (a?.endpoint !== undefined && a.endpoint !== '' && !isHost(a.endpoint)) f.endpoint = 'bad-value';
  return Object.keys(f).length ? f : null;
}

export function serverOps(cfg: Configs, a: VpnServerSettings, seq: number): ChangeOp[] {
  const b = ops(cfg);
  const cur = serverOf(cfg);
  const port = `${a.port ?? cur?.port ?? DEFAULT_PORT}`;
  let addr = cur ? `${cur.address}/${cur.subnet.split('/')[1]}` : '10.8.0.1/24';
  if (a.subnet !== undefined) {
    const c = cidr(a.subnet)!;
    const net = netOf(c.address, c.mask);
    addr = `${ipInt(c.address) === net ? intIp(net + 1) : c.address}/${c.mask}`;
  }
  b.ensure('network', 'interface', SERVER, {
    proto: 'wireguard',
    private_key: opt(cfg.network?.[SERVER], 'private_key') ? undefined : fakeKey(`server:${seq}`),
    listen_port: port,
    addresses: [addr],
    disabled: a.enabled ? '' : '1',
  });
  b.ensure('firewall', 'zone', 'orbo_vpn', {
    name: 'vpn',
    network: [...new Set([...list(cfg.firewall?.orbo_vpn, 'network'), SERVER])],
    input: 'ACCEPT',
    output: 'ACCEPT',
    forward: 'REJECT',
  });
  b.ensure('firewall', 'forwarding', 'orbo_vpn_lan', { src: 'vpn', dest: 'lan' });
  b.ensure('firewall', 'forwarding', 'orbo_vpn_wan', { src: 'vpn', dest: 'wan' });
  b.ensure('firewall', 'rule', 'orbo_vpn_in', {
    name: 'Allow-Orbo-VPN',
    src: 'wan',
    proto: 'udp',
    dest_port: port,
    target: 'ACCEPT',
    enabled: a.enabled ? '' : '0',
  });
  if (a.endpoint !== undefined) b.ensure('orbo', 'vpn', 'vpn_server', { endpoint: a.endpoint });
  return b.out;
}

/* ── peers ───────────────────────────────────────────────────────────── */

export function freeAddress(cfg: Configs): string | null {
  const srv = serverOf(cfg);
  if (!srv) return null;
  const c = cidr(srv.subnet)!;
  const net = netOf(c.address, c.mask);
  const used = new Set([srv.address, ...peersOf(cfg).map((p) => p.address)]);
  for (let n = net + 1; n < net + 2 ** (32 - c.mask) - 1; n++) if (!used.has(intIp(n))) return intIp(n);
  return null;
}

export function validatePeer(
  cfg: Configs,
  a: { id?: string; name?: string; access?: string; enabled?: boolean },
  adding: boolean,
): Fields | null {
  const f: Fields = {};
  if (adding && !serverOf(cfg)) f.server = 'not-found';
  if (!adding && (typeof a?.id !== 'string' || cfg.network?.[a.id]?.['.type'] !== PEER_TYPE))
    f.id = 'not-found';
  if ((adding || a?.name !== undefined) && !isLabel(a?.name))
    f.name = a?.name === undefined ? 'required' : 'bad-value';
  if (a?.access !== undefined && a.access !== 'full' && a.access !== 'lan') f.access = 'bad-value';
  if (a?.enabled !== undefined && typeof a.enabled !== 'boolean') f.enabled = 'bad-value';
  if (adding && !f.server && !freeAddress(cfg)) f.server = 'too-many';
  return Object.keys(f).length ? f : null;
}

function lanonly(b: ReturnType<typeof ops>, id: string, name: string, address: string, lan: boolean) {
  if (lan)
    b.ensure('firewall', 'rule', lanonlyRule(id), {
      name: `Orbo VPN home only: ${name}`,
      src: 'vpn',
      src_ip: address,
      dest: 'wan',
      target: 'REJECT',
    });
  else b.remove('firewall', lanonlyRule(id));
}

/** The device's wg-quick file, as peer_config in router/lib/orbo/vpn.uc. */
function peerConfig(cfg: Configs, address: string, access: VpnAccess, priv: string, endpoint: string) {
  const srv = serverOf(cfg)!;
  const lanNet = cidr(opt(cfg.network?.lan, 'ipaddr'));
  const allowed =
    access === 'lan' ? [srv.subnet, ...(lanNet ? [cidrStr(lanNet)] : [])].join(', ') : '0.0.0.0/0, ::/0';
  return [
    '[Interface]',
    `PrivateKey = ${priv}`,
    `Address = ${address}/32`,
    `DNS = ${srv.address}`,
    '',
    '[Peer]',
    `PublicKey = ${DEMO_SERVER_PUBLIC}`,
    `Endpoint = ${bracket(srv.endpoint ?? endpoint)}:${srv.port}`,
    `AllowedIPs = ${allowed}`,
    'PersistentKeepalive = 25',
    '',
  ].join('\n');
}

export function addPeer(cfg: Configs, name: string, access: VpnAccess, endpoint: string, seq: number) {
  const b = ops(cfg);
  let n = 1;
  while (cfg.network?.[`orbo_peer_${n}`]) n++;
  const id = `orbo_peer_${n}`;
  const address = freeAddress(cfg)!;
  const priv = fakeKey(`peer:${seq}:private`);
  const pub = fakeKey(`peer:${seq}:public`);
  b.ensure('network', PEER_TYPE, id, {
    description: name.trim(),
    public_key: pub,
    allowed_ips: [`${address}/32`],
  });
  lanonly(b, id, name.trim(), address, access === 'lan');
  const config = peerConfig(cfg, address, access, priv, endpoint);
  const peer: VpnPeer = {
    id,
    name: name.trim(),
    address,
    access,
    enabled: true,
    public_key: pub,
    connected: false,
    rx_bytes: 0,
    tx_bytes: 0,
  };
  return { peer, config, ops: b.out };
}

/** vpn screen (#52): `renewPeer`, a new key pair for an existing peer (as m_renew_peer in orbo-vpn.uc). */
export function renewPeer(cfg: Configs, id: string, endpoint: string, seq: number) {
  const b = ops(cfg);
  const p = peersOf(cfg).find((x) => x.id === id)!;
  const priv = fakeKey(`peer:${seq}:private`);
  const pub = fakeKey(`peer:${seq}:public`);
  b.ensure('network', PEER_TYPE, id, { public_key: pub });
  const peer: VpnPeer = { ...p, public_key: pub, connected: false, rx_bytes: 0, tx_bytes: 0 };
  return { peer, config: peerConfig(cfg, p.address, p.access, priv, endpoint), ops: b.out };
}

export function updatePeerOps(
  cfg: Configs,
  a: { id: string; name?: string; access?: VpnAccess; enabled?: boolean },
) {
  const b = ops(cfg);
  const p = peersOf(cfg).find((x) => x.id === a.id)!;
  const name = a.name?.trim() ?? p.name;
  b.ensure('network', PEER_TYPE, p.id, {
    description: a.name === undefined ? undefined : name,
    disabled: a.enabled === undefined ? undefined : a.enabled ? '' : '1',
  });
  const lan = (a.access ?? p.access) === 'lan';
  if (lan !== (p.access === 'lan') || (lan && a.name !== undefined)) lanonly(b, p.id, name, p.address, lan);
  return b.out;
}

export function removePeerOps(cfg: Configs, id: string) {
  const b = ops(cfg);
  b.remove('network', id);
  b.remove('firewall', lanonlyRule(id));
  return b.out;
}

/* ── clients ─────────────────────────────────────────────────────────── */

export interface ParsedConf {
  privateKey: string;
  addresses: string[];
  mtu?: string;
  peers: {
    public_key: string;
    preshared_key?: string;
    endpoint_host: string;
    endpoint_port: string;
    allowed_ips: string[];
    keepalive?: string;
  }[];
  ignored: string[];
}

/** wg-quick parser with the same field keys as router/lib/orbo/vpn.uc (`config.interface.address`, …). */
export function parseWgQuick(text: unknown): { fields: Fields } | { conf: ParsedConf } {
  if (typeof text !== 'string' || !text.trim()) return { fields: { config: 'required' } };
  if (text.length > 16384) return { fields: { config: 'too-long' } };
  const f: Fields = {};
  const csv = (v: string) =>
    v
      .split(',')
      .map((x) => x.trim())
      .filter(Boolean);
  const conf: ParsedConf = { privateKey: '', addresses: [], peers: [], ignored: [] };
  let sec: string | null = null;
  let seenIface = false;
  type P = Partial<ParsedConf['peers'][number]> & { allowed_ips: string[] };
  const peers: P[] = [];
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.replace(/[#;].*$/, '').trim();
    if (!line) continue;
    const h = /^\[([A-Za-z]+)\]$/.exec(line);
    if (h) {
      sec = h[1]!.toLowerCase();
      if (sec === 'peer') peers.push({ allowed_ips: [] });
      else if (sec === 'interface') seenIface = true;
      else f.config = 'bad-value';
      continue;
    }
    const kv = /^([A-Za-z]+)[ \t]*=[ \t]*(.*)$/.exec(line);
    if (!kv || !sec) {
      f.config = 'bad-value';
      continue;
    }
    const k = kv[1]!.toLowerCase();
    const v = kv[2]!.trim();
    const peer = peers[peers.length - 1];
    if (sec === 'interface') {
      if (k === 'privatekey') {
        if (isKey(v)) conf.privateKey = v;
        else f['config.interface.private_key'] = 'bad-value';
      } else if (k === 'address') {
        for (const a of csv(v)) {
          const c4 = cidr(a.includes('/') ? a : `${a}/32`);
          if (c4 || /^[0-9A-Fa-f:]+(\/\d{1,3})?$/.test(a))
            conf.addresses.push(a.includes('/') ? a : c4 ? `${a}/32` : `${a}/128`);
          else f['config.interface.address'] = 'bad-value';
        }
      } else if (k === 'mtu') {
        if (/^\d+$/.test(v) && +v >= 1280 && +v <= 9000) conf.mtu = v;
        else f['config.interface.mtu'] = 'bad-value';
      } else if (k !== 'dns' && k !== 'listenport') conf.ignored.push(kv[1]!);
    } else if (peer) {
      if (k === 'publickey') {
        if (isKey(v)) peer.public_key = v;
        else f['config.peer.public_key'] = 'bad-value';
      } else if (k === 'presharedkey') {
        if (isKey(v)) peer.preshared_key = v;
        else f['config.peer.preshared_key'] = 'bad-value';
      } else if (k === 'allowedips') peer.allowed_ips.push(...csv(v));
      else if (k === 'endpoint') {
        const m = /^\[([0-9A-Fa-f:.]+)\]:(\d+)$/.exec(v) ?? /^([^:]+):(\d+)$/.exec(v);
        if (m && isHost(m[1]!) && +m[2]! >= 1 && +m[2]! <= 65535) {
          peer.endpoint_host = m[1]!;
          peer.endpoint_port = m[2]!;
        } else f['config.peer.endpoint'] = 'bad-value';
      } else if (k === 'persistentkeepalive') {
        if (v !== 'off') {
          if (/^\d+$/.test(v) && +v <= 65535) peer.keepalive = v;
          else f['config.peer.persistent_keepalive'] = 'bad-value';
        }
      } else conf.ignored.push(kv[1]!);
    }
  }
  if (!seenIface) f['config.interface'] = 'required';
  else {
    if (!conf.privateKey) f['config.interface.private_key'] ??= 'required';
    if (!conf.addresses.some((a) => cidr(a))) f['config.interface.address'] ??= 'required';
  }
  if (!peers.length) f['config.peer'] = 'required';
  for (const p of peers) {
    if (!p.public_key) f['config.peer.public_key'] ??= 'required';
    if (!p.allowed_ips.length) f['config.peer.allowed_ips'] ??= 'required';
  }
  if (peers.length && !peers[0]!.endpoint_host) f['config.peer.endpoint'] ??= 'required';
  if (Object.keys(f).length) return { fields: f };
  conf.peers = peers as ParsedConf['peers'];
  conf.ignored = [...new Set(conf.ignored)];
  return { conf };
}

export function freeClientId(cfg: Configs): string | null {
  for (let n = 1; n <= MAX_CLIENTS; n++) {
    const id = `orbo_vpnc${n}`;
    if (!cfg.network?.[id] && !cfg.orbo?.[id]) return id;
  }
  return null;
}

function zoneOps(b: ReturnType<typeof ops>, ids: string[]) {
  if (ids.length) {
    b.ensure('firewall', 'zone', 'orbo_vpnc', {
      name: 'vpnc',
      network: ids,
      input: 'REJECT',
      output: 'ACCEPT',
      forward: 'REJECT',
      masq: '1',
      mtu_fix: '1',
    });
    b.ensure('firewall', 'forwarding', 'orbo_vpnc_lan', { src: 'lan', dest: 'vpnc' });
  } else {
    b.remove('firewall', 'orbo_vpnc');
    b.remove('firewall', 'orbo_vpnc_lan');
  }
}

export function importClientOps(cfg: Configs, name: string, conf: ParsedConf, enabled: boolean) {
  const b = ops(cfg);
  const id = freeClientId(cfg)!;
  b.ensure('network', 'interface', id, {
    proto: 'wireguard',
    private_key: conf.privateKey,
    addresses: conf.addresses,
    mtu: conf.mtu,
    nohostroute: '1',
    disabled: enabled ? '' : '1',
  });
  conf.peers.forEach((p, i) =>
    b.ensure('network', `wireguard_${id}`, `${id}_peer${i + 1}`, {
      description: name.trim(),
      public_key: p.public_key,
      preshared_key: p.preshared_key,
      endpoint_host: p.endpoint_host,
      endpoint_port: p.endpoint_port,
      allowed_ips: p.allowed_ips,
      persistent_keepalive: p.keepalive ?? '25',
      route_allowed_ips: '0',
    }),
  );
  b.ensure('network', 'route', `${id}_route`, { interface: id, target: '0.0.0.0/0', table: tableOf(id) });
  b.ensure('orbo', 'vpn_client', id, { name: name.trim() });
  zoneOps(b, [...clientIds(cfg), id]);
  const p = conf.peers[0]!;
  const client: VpnClient = {
    id,
    name: name.trim(),
    enabled,
    up: false,
    endpoint: `${bracket(p.endpoint_host)}:${p.endpoint_port}`,
    addresses: [...conf.addresses],
    devices: [],
    connected: false,
    rx_bytes: 0,
    tx_bytes: 0,
  };
  return { client, ops: b.out };
}

const hostOf = (cfg: Configs, mac: string) =>
  sections(cfg, 'dhcp', 'host').find((s) =>
    list(s, 'mac').some((m) => m.toUpperCase() === mac.toUpperCase()),
  );

/** Device list → resolved devices or fields (address: argument, static lease, then DHCP lease). */
export function resolveDevices(
  cfg: Configs,
  id: string,
  input: unknown,
  leases: Record<string, string>,
): { fields: Fields } | { devices: VpnClientDevice[] } {
  if (!Array.isArray(input)) return { fields: { devices: 'bad-value' } };
  if (input.length > 64) return { fields: { devices: 'too-many' } };
  const f: Fields = {};
  const out: VpnClientDevice[] = [];
  const taken = new Set(
    clientsOf(cfg)
      .filter((c) => c.id !== id)
      .flatMap((c) => c.devices.map((d) => d.mac)),
  );
  const seen = new Set<string>();
  (input as VpnClientDeviceInput[]).forEach((d, i) => {
    const p = `devices.${i}`;
    if (typeof d !== 'object' || !d || !MAC.test(d.mac ?? '')) {
      f[`${p}.mac`] = 'bad-value';
      return;
    }
    const mac = d.mac.toUpperCase();
    if (seen.has(mac) || taken.has(mac)) {
      f[`${p}.mac`] = 'exists';
      return;
    }
    seen.add(mac);
    if (d.kill_switch !== undefined && typeof d.kill_switch !== 'boolean')
      f[`${p}.kill_switch`] = 'bad-value';
    if (d.ip !== undefined && !isIpv4(d.ip)) {
      f[`${p}.ip`] = 'bad-value';
      return;
    }
    const pinned = opt(hostOf(cfg, mac), 'ip');
    const ip = isIpv4(pinned) ? pinned : (d.ip ?? leases[mac.toLowerCase()]);
    if (!ip) {
      f[`${p}.ip`] = 'required';
      return;
    }
    out.push({ mac, ip, kill_switch: d.kill_switch !== false });
  });
  return Object.keys(f).length ? { fields: f } : { devices: out };
}

function deviceOps(
  b: ReturnType<typeof ops>,
  cfg: Configs,
  id: string,
  name: string,
  enabled: boolean,
  devices: VpnClientDevice[],
  before: VpnClientDevice[],
) {
  const want: Record<'network' | 'firewall', Record<string, Record<string, string>>> = {
    network: {},
    firewall: {},
  };
  if (enabled)
    for (const d of devices) {
      const m = macId(d.mac);
      want.network[`${id}_s${m}`] = {
        src: `${d.ip}/32`,
        lookup: 'main',
        suppress_prefixlength: '0',
        priority: '900',
      };
      want.network[`${id}_t${m}`] = { src: `${d.ip}/32`, lookup: tableOf(id), priority: '901' };
      want.firewall[`${id}_k${m}`] = {
        name: `Orbo VPN ${d.kill_switch ? 'kill switch' : 'no IPv6 bypass'}: ${name}`,
        src: '*',
        src_mac: d.mac,
        dest: 'wan',
        target: 'REJECT',
        family: d.kill_switch ? '' : 'ipv6',
      };
    }
  const re = new RegExp(`^${id}_[stk][0-9a-f]{12}$`);
  for (const c of ['network', 'firewall'] as const) {
    for (const s of sections(cfg, c, 'rule'))
      if (re.test(s['.name']) && !want[c][s['.name']]) b.remove(c, s['.name']);
    for (const [n, v] of Object.entries(want[c])) b.ensure(c, 'rule', n, v);
  }
  const keep = new Set(devices.map((d) => macId(d.mac)));
  for (const d of devices)
    if (!hostOf(cfg, d.mac)) b.ensure('dhcp', 'host', `orbo_pin_${macId(d.mac)}`, { mac: d.mac, ip: d.ip });
  for (const d of before) if (!keep.has(macId(d.mac))) b.remove('dhcp', `orbo_pin_${macId(d.mac)}`);
}

export function validateClient(
  cfg: Configs,
  a: { id?: string; name?: string; enabled?: boolean },
  updating: boolean,
) {
  const f: Fields = {};
  if (typeof a?.id !== 'string' || !clientIds(cfg).includes(a.id)) f.id = 'not-found';
  if (updating && a?.name !== undefined && !isLabel(a.name)) f.name = 'bad-value';
  if (updating && a?.enabled !== undefined && typeof a.enabled !== 'boolean') f.enabled = 'bad-value';
  return Object.keys(f).length ? f : null;
}

export function updateClientOps(
  cfg: Configs,
  a: { id: string; name?: string; enabled?: boolean },
  devices: VpnClientDevice[] | null,
) {
  const b = ops(cfg);
  const c = clientsOf(cfg).find((x) => x.id === a.id)!;
  const name = a.name?.trim() ?? c.name;
  const enabled = a.enabled ?? c.enabled;
  b.ensure('network', 'interface', a.id, { disabled: enabled ? '' : '1' });
  b.ensure('orbo', 'vpn_client', a.id, {
    name: a.name === undefined ? undefined : name,
    device: devices ? devices.map((d) => `${d.mac},${d.ip},${d.kill_switch ? 1 : 0}`) : undefined,
  });
  if (a.name !== undefined)
    for (const p of sections(cfg, 'network', `wireguard_${a.id}`))
      b.ensure('network', p['.type'], p['.name'], { description: name });
  deviceOps(b, cfg, a.id, name, enabled, devices ?? c.devices, c.devices);
  return b.out;
}

export function removeClientOps(cfg: Configs, id: string) {
  const b = ops(cfg);
  const c = clientsOf(cfg).find((x) => x.id === id)!;
  deviceOps(b, cfg, id, c.name, false, [], c.devices);
  for (const p of sections(cfg, 'network', `wireguard_${id}`)) b.remove('network', p['.name']);
  b.remove('network', `${id}_route`);
  b.remove('network', id);
  b.remove('orbo', id);
  zoneOps(
    b,
    clientIds(cfg).filter((x) => x !== id),
  );
  return b.out;
}
