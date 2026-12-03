// tailscale (#209): the demo's Tailscale, mirroring router/ucode/orbo-tailscale.uc. The demo home has
// it installed and signed in to a tailnet with three other devices; sharing the home network and the
// exit node are off, and there is no firewall zone yet, so turning them on shows safe apply. Signing in
// again shows a login URL and completes by itself after LOGIN_MS (as if the link was opened); with an
// auth key it takes KEY_MS.
import type { ApiError } from '../api/errors';
import type { ChangeOp, TailscaleOptions, TailscalePeer, TailscaleStatus } from '../api/types';
import type { Configs } from './uci';

export const LOGIN_MS = 12_000;
export const KEY_MS = 2_000;
export const LOGOUT_MS = 1_500;
const DAY = 86_400;

export interface MockTailscale {
  /** Absent = on (the demo home). */
  enabled?: boolean;
  /** Absent = signed in (the demo home). */
  signedIn?: boolean;
  login?: { at: number; key: boolean };
  logoutAt?: number;
  options?: TailscaleOptions;
}

const DEFAULTS: TailscaleOptions = { exit_node: false, lan_routes: false, accept_routes: false };

function peers(nowSec: number): TailscalePeer[] {
  return [
    {
      id: 'nWorkLaptop1',
      name: 'work-laptop',
      dns_name: 'work-laptop.tail7319.ts.net',
      os: 'macOS',
      ips: ['100.88.12.4', 'fd7a:115c:a1e0::1f01:c04'],
      online: true,
      exit_node: false,
      exit_node_option: false,
      rx: 48_213_000,
      tx: 9_811_000,
      routes: [],
    },
    {
      id: 'nPixel8xx2',
      name: 'pixel-8',
      dns_name: 'pixel-8.tail7319.ts.net',
      os: 'android',
      ips: ['100.88.12.7', 'fd7a:115c:a1e0::1f01:c07'],
      online: true,
      exit_node: false,
      exit_node_option: false,
      rx: 1_204_000,
      tx: 640_000,
      routes: [],
    },
    {
      id: 'nCabinNas3',
      name: 'cabin-nas',
      dns_name: 'cabin-nas.tail7319.ts.net',
      os: 'linux',
      ips: ['100.88.12.21', 'fd7a:115c:a1e0::1f01:c15'],
      online: false,
      last_seen: nowSec - 2 * DAY - 3_600,
      exit_node: false,
      exit_node_option: true,
      rx: 0,
      tx: 0,
      routes: ['192.168.50.0/24'],
    },
  ];
}

/** Moves a sign-in or sign-out that has had its time to its end. */
export function settle(st: MockTailscale, t: number): void {
  if (st.login && t - st.login.at >= (st.login.key ? KEY_MS : LOGIN_MS)) {
    st.signedIn = true;
    delete st.login;
  }
  if (st.logoutAt != null && t - st.logoutAt >= LOGOUT_MS) {
    st.signedIn = false;
    delete st.logoutAt;
  }
}

/** IPv4 networks of the `lan` zone's interfaces (router: tailscale.uc lan_subnets). */
export function lanSubnets(cfg: Configs): string[] {
  const zone = Object.values(cfg.firewall ?? {}).find((s) => s['.type'] === 'zone' && s.name === 'lan');
  const nets = (zone?.network as string[] | undefined) ?? ['lan'];
  const out: string[] = [];
  for (const n of nets) {
    const s = cfg.network?.[n];
    const ip = typeof s?.ipaddr === 'string' ? s.ipaddr : undefined;
    if (!ip) continue;
    const [addr, bits] = ip.includes('/')
      ? ip.split('/')
      : [ip, maskBits(String(s?.netmask ?? '255.255.255.0'))];
    const mask = Number(bits);
    const p = addr!.split('.').map(Number);
    const v = ((p[0]! << 24) | (p[1]! << 16) | (p[2]! << 8) | p[3]!) >>> 0;
    const net = mask === 0 ? 0 : (v & (0xffffffff << (32 - mask))) >>> 0;
    const cidr = `${net >>> 24}.${(net >>> 16) & 255}.${(net >>> 8) & 255}.${net & 255}/${mask}`;
    if (!out.includes(cidr)) out.push(cidr);
  }
  return out;
}

function maskBits(m: string): string {
  return String(
    m
      .split('.')
      .map((x) => Number(x).toString(2))
      .join('')
      .split('')
      .filter((c) => c === '1').length,
  );
}

export function firewallState(cfg: Configs): TailscaleStatus['firewall'] {
  const fw = cfg.firewall ?? {};
  if (fw.orbo_ts) return 'orbo';
  return Object.values(fw).some(
    (s) =>
      s['.type'] === 'zone' &&
      (s.name === 'tailscale' || ((s.device as string[] | undefined) ?? []).includes('tailscale0')),
  )
    ? 'custom'
    : 'none';
}

export function firewallOps(cfg: Configs, enabled: boolean): ChangeOp[] {
  const fw = cfg.firewall ?? {};
  const names = ['orbo_ts', 'orbo_ts_lan', 'orbo_lan_ts', 'orbo_ts_wan'];
  if (!enabled) {
    const ops: ChangeOp[] = names
      .filter((n) => fw[n])
      .map((section) => ({ op: 'delete', config: 'firewall', section }));
    if (cfg.network?.orbo_ts) ops.push({ op: 'delete', config: 'network', section: 'orbo_ts' });
    return ops;
  }
  const want: [string, string, Record<string, string | string[]>][] = [
    [
      'orbo_ts',
      'zone',
      {
        name: 'tailscale',
        network: ['orbo_ts'],
        input: 'ACCEPT',
        output: 'ACCEPT',
        forward: 'ACCEPT',
        masq: '1',
        mtu_fix: '1',
      },
    ],
    ['orbo_ts_lan', 'forwarding', { src: 'tailscale', dest: 'lan' }],
    ['orbo_lan_ts', 'forwarding', { src: 'lan', dest: 'tailscale' }],
    ['orbo_ts_wan', 'forwarding', { src: 'tailscale', dest: 'wan' }],
  ];
  const ops: ChangeOp[] = cfg.network?.orbo_ts
    ? []
    : [
        {
          op: 'add',
          config: 'network',
          type: 'interface',
          name: 'orbo_ts',
          values: { proto: 'none', device: 'tailscale0' },
        },
      ];
  return [
    ...ops,
    ...want
      .filter(([n]) => !fw[n])
      .map(([name, type, values]): ChangeOp => ({ op: 'add', config: 'firewall', type, name, values })),
  ];
}

export function status(st: MockTailscale, installed: boolean, cfg: Configs, t: number): TailscaleStatus {
  const lan_subnets = lanSubnets(cfg);
  const firewall = firewallState(cfg);
  const off = {
    running: false,
    state: 'stopped' as const,
    ips: [],
    online: false,
    peers: [],
    health: [],
    options: null,
    approved: { exit_node: false, lan_routes: false },
    lan_subnets,
    firewall,
  };
  if (!installed) return { installed: false, enabled: false, ...off };
  settle(st, t);
  const enabled = st.enabled ?? true;
  if (!enabled) return { installed: true, enabled: false, ...off };
  const options = { ...DEFAULTS, ...st.options };
  const base = {
    installed: true,
    enabled: true,
    running: true,
    version: '1.104.6',
    options,
    lan_subnets,
    firewall,
    hostname: 'orbo-home',
  };
  if (st.signedIn === false) {
    const out: TailscaleStatus = {
      ...base,
      state: 'needs-login',
      backend_state: 'NeedsLogin',
      ips: [],
      online: false,
      peers: [],
      health: [],
      approved: { exit_node: false, lan_routes: false },
    };
    if (st.login) {
      out.pending = 'login';
      if (!st.login.key) out.auth_url = 'https://login.tailscale.com/a/1e7d4c2b9a73';
    }
    return out;
  }
  const nowSec = Math.floor(t / 1000);
  const out: TailscaleStatus = {
    ...base,
    state: 'running',
    backend_state: 'Running',
    tailnet: 'maple-harbor@example.com',
    dns_name: 'orbo-home.tail7319.ts.net',
    ips: ['100.88.12.1', 'fd7a:115c:a1e0::1f01:c01'],
    online: true,
    key_expiry: nowSec + 152 * DAY,
    peers: peers(nowSec),
    health: [],
    // The demo tailnet's admin approved routes and exit node ahead (autoApprovers).
    approved: { exit_node: options.exit_node, lan_routes: options.lan_routes },
  };
  if (st.logoutAt != null) out.pending = 'logout';
  return out;
}

type Issue = Pick<ApiError, 'kind' | 'message' | 'fields'>;

export function optionsIssue(o: unknown): Issue | null {
  const fields: Record<string, string> = {};
  const keys = ['exit_node', 'lan_routes', 'accept_routes'] as const;
  const a = (o ?? {}) as Record<string, unknown>;
  if (!keys.some((k) => a[k] != null)) fields.options = 'required';
  for (const k of keys) if (a[k] != null && typeof a[k] !== 'boolean') fields[k] = 'bad-value';
  return Object.keys(fields).length
    ? { kind: 'invalid', message: 'invalid Tailscale options', fields }
    : null;
}

export const isAuthKey = (k: string) => /^tskey-[A-Za-z0-9_-]{8,200}$/.test(k);
