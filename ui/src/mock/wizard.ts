// v0.2 First run: the setup wizard in the mock, as pure functions of the config. It mirrors what
// docs/api.md says `orbo.wizard`, `orbo.ports` and `orbo.wan` do (the ucode plugins are the source of
// truth): read a plan from the config, validate a plan, and turn it into change ops for safe apply.
import type {
  ChangeOp,
  FeatureId,
  PortInfo,
  PortRole,
  PortRoles,
  UciSection,
  UciValue,
  WanOverview,
  WanStatus,
  WifiBand,
  WifiEncryption,
  WizardIssue,
  WizardPlan,
  WizardStepId,
  WizardUplink,
  WizardValidation,
  WizardWifiNetwork,
} from '../api/types';
import { CLIENTS, PORTS, SUGGESTED_ROLES, TIMEZONES, UPLINKS, WWAN_UPLINK } from './fixtures';
import type { Configs } from './uci';
import { uplinkOff } from '../lib/uplink/uplink';
import * as uplinkMock from './uplink';
import * as tvMock from './tv'; // TV box port (#425)
import { bridgeFallback, bridgeOps, isBridge, routedLan, type Cidr } from './bridge'; // bridge mode (#232)
import * as meshMock from './mesh'; // mesh (#250)
import * as sw from './switch'; // switch mode (#401)

/** VLAN per bridged role (docs/api.md › UCI mapping). */
const VLAN: Record<'lan' | 'iot' | 'guest', string> = { lan: '1', iot: '30', guest: '40' };
const DEFAULT_SUBNET = {
  guest: { address: '192.168.40.1', mask: 24 },
  iot: { address: '192.168.30.1', mask: 24 },
};
const IFACE_PREFIX = { lan: 'home', guest: 'guest', iot: 'iot' } as const;
export const ENCRYPTED_DNS = ['127.0.0.1#5053', '127.0.0.1#5054'];
export const WIZARD_LABEL = 'Setup wizard';
export const PORTS_LABEL = 'Port roles';
export const UI_PORT = 8888;

/* ── config helpers ──────────────────────────────────────────────────── */

const sections = (cfg: Configs, config: string, type?: string): UciSection[] =>
  Object.values(cfg[config] ?? {})
    .filter((s) => !type || s['.type'] === type)
    .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));
const opt = (s: UciSection | undefined, o: string): string | undefined => {
  const v = s?.[o];
  return typeof v === 'string' ? v : undefined;
};
const list = (s: UciSection | undefined, o: string): string[] => {
  const v = s?.[o];
  return Array.isArray(v) ? v : typeof v === 'string' ? v.split(/\s+/).filter(Boolean) : [];
};

/* ── addresses ───────────────────────────────────────────────────────── */

const IPV4 = /^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/;
export const isIpv4 = (s: unknown): s is string => typeof s === 'string' && IPV4.test(s);
export const ipToInt = (s: string) => s.split('.').reduce((n, b) => n * 256 + +b, 0);
export const intToIp = (n: number) => [24, 16, 8, 0].map((sh) => Math.floor(n / 2 ** sh) % 256).join('.');
const maskBits = (mask: number) => 2 ** (32 - mask);
/** First address of the subnet. */
const netOf = (ip: string, mask: number) => ipToInt(ip) - (ipToInt(ip) % maskBits(mask));
const overlaps = (a: { address: string; mask: number }, b: { address: string; mask: number }) => {
  const m = Math.min(a.mask, b.mask);
  return netOf(a.address, m) === netOf(b.address, m);
};
function parseCidr(v: string | undefined): { address: string; mask: number } | undefined {
  const m = /^([\d.]+)\/(\d+)$/.exec(v ?? '');
  return m && isIpv4(m[1]) ? { address: m[1]!, mask: +m[2]! } : undefined;
}

/* ── ports ───────────────────────────────────────────────────────────── */

/** Current role of every port, read back from `network` (the inverse of `portOps`). */
export function rolesOf(cfg: Configs): PortRoles {
  if (sw.isSwitch(cfg)) return sw.rolesOf(cfg);
  const roles: PortRoles = Object.fromEntries(PORTS.map((p) => [p.device, 'off' as PortRole]));
  for (const s of sections(cfg, 'network', 'bridge-vlan')) {
    const role = (Object.keys(VLAN) as (keyof typeof VLAN)[]).find((r) => VLAN[r] === opt(s, 'vlan'));
    if (!role) continue;
    for (const p of list(s, 'ports')) {
      const [dev = '', flags = ''] = p.split(':');
      if (flags === 't') continue; // tagged for an access point (#353): the role stays
      if (dev in roles && roles[dev] === 'off') roles[dev] = role;
    }
  }
  for (const dev of tvMock.portsOf(cfg)) if (dev in roles) roles[dev] = 'tv'; // TV box port (#425)
  for (const wan of ['wan', 'wan2'] as const) {
    const dev = uplinkMock.splitDevice(opt(cfg.network?.[wan], 'device')).base; // a VLAN's port (#425)
    if (dev && dev in roles && !uplinkOff(cfg.network?.[wan])) roles[dev] = wan;
  }
  return roles;
}

/** The user's port order (#212): `orbo.main.port_order` first, the other ports in board order. */
export function portOrder(cfg: Configs): typeof PORTS {
  const first = [...new Set(list(cfg.orbo?.main, 'port_order'))].flatMap((d) =>
    PORTS.filter((p) => p.device === d),
  );
  return [...first, ...PORTS.filter((p) => !first.includes(p))];
}

export function portList(
  cfg: Configs,
  bytes?: (device: string) => { rx_bytes: number; tx_bytes: number } | undefined,
): PortInfo[] {
  const roles = rolesOf(cfg);
  const uplink = meshMock.isClient(cfg) ? sw.uplinkPort() : undefined; // switch mode (#401)
  return portOrder(cfg).map((p, index): PortInfo => {
    const m = /^(\d+)([FH])$/.exec(p.speed);
    const name = p.peer === 'Nothing plugged in' ? undefined : p.peer.replace(/\s*\(.*\)$/, '');
    return {
      device: p.device,
      label: p.label,
      index,
      role: roles[p.device] ?? 'off',
      suggested: sw.isSwitch(cfg) ? 'lan' : (SUGGESTED_ROLES[p.device] ?? 'lan'),
      ...(name ? { name } : {}),
      carrier: !!m,
      ...(m ? { speed: +m[1]!, duplex: m[2] === 'F' ? ('full' as const) : ('half' as const) } : {}),
      devices: CLIENTS.filter((c) => c.link.kind === 'wired' && c.link.device === p.device).length,
      is_request_port: !!p.here,
      ...(p.device === uplink ? { uplink: true } : {}),
      ...bytes?.(p.device),
    };
  });
}

export const requestPort = () => PORTS.find((p) => p.here)?.device;

/* ── uplinks ─────────────────────────────────────────────────────────── */

function mwan3Policy(cfg: Configs): 'failover' | 'balance' | undefined {
  const p = opt(cfg.mwan3?.default_rule_v4, 'use_policy');
  return p === 'failover' ? 'failover' : p === 'balanced' ? 'balance' : undefined;
}

export function wanOverview(cfg: Configs, uptimeExtra: number): WanOverview {
  const policy = mwan3Policy(cfg);
  const uplinks: WanStatus[] = [];
  (['wan', 'wan2', 'wwan'] as const).forEach((id, i) => {
    const s = cfg.network?.[id];
    if (!s || uplinkOff(s)) return;
    const device = opt(s, 'device');
    // The Wi-Fi uplink gets an address from the network it joined (repeater mode, #182).
    const plug = PORTS.find((p) => p.device === uplinkMock.splitDevice(device).base);
    // A wired uplink is down while its port has no cable (#199).
    const live =
      id === 'wwan'
        ? cfg.wireless?.wwan
          ? WWAN_UPLINK
          : undefined
        : plug && plug.speed === ''
          ? undefined
          : UPLINKS[id];
    const proto = (uplinkMock.plainProto(opt(s, 'proto')) ?? 'dhcp') as WanStatus['proto'];
    const name = opt(cfg.orbo?.[id], 'name');
    const port = plug?.label;
    const st: WanStatus = {
      interface: id,
      ...(name ? { name } : {}),
      ...(device ? { device } : {}),
      ...(port ? { port } : {}),
      proto,
      up: !!live,
      dns: live ? [...live.dns] : [],
      ...(uplinkMock.providerIn(cfg, id) ? { provider: uplinkMock.providerIn(cfg, id) } : {}), // #425
    };
    if (st.provider === 'free') st.tunnel = uplinkMock.freeTunnel(cfg, id, !!live);
    if (live) {
      st.uptime = live.uptime + uptimeExtra;
      st.ipv4 = { address: live.ip, mask: live.mask, gateway: live.gateway };
      if ('ip6prefix' in live) st.ipv6_prefix = { ...live.ip6prefix };
      // Wi-Fi uplink (#292): its link rate on the station, no speed test yet.
      if ('link' in live) {
        st.device = live.device;
        st.link = { ...live.link };
      } else st.speed = { down: live.line[0] * 1e6, up: live.line[1] * 1e6 };
    }
    // Like the router: an mwan3 interface with `enabled 0` (another uplink chosen) is `disabled`.
    const m = cfg.mwan3?.[id];
    if (m)
      st.mwan3 =
        opt(m, 'enabled') === '0'
          ? 'disabled'
          : !live
            ? 'offline'
            : policy === 'failover' && i > 0
              ? 'standby'
              : 'online';
    uplinks.push(st);
  });
  return { uplinks, modems: [], ...(policy ? { policy } : {}) };
}

/* ── plan from config (`wizard defaults`) ────────────────────────────── */

const BANDS: WifiBand[] = ['2g', '5g', '6g'];

export function radiosOf(cfg: Configs): { radio: string; band: WifiBand }[] {
  return sections(cfg, 'wireless', 'wifi-device')
    .map((s) => ({ radio: s['.name'], band: opt(s, 'band') as WifiBand }))
    .filter((r) => BANDS.includes(r.band));
}

function uplinkOf(cfg: Configs, id: 'wan' | 'wan2'): WizardUplink {
  const s = cfg.network?.[id];
  const name = opt(cfg.orbo?.[id], 'name');
  const proto = (uplinkMock.plainProto(opt(s, 'proto')) ?? 'dhcp') as WizardUplink['proto'];
  const u: WizardUplink = { interface: id, ...(name ? { name } : {}), proto };
  if (proto === 'pppoe') u.pppoe = { username: opt(s, 'username') ?? '', password: opt(s, 'password') ?? '' };
  if (proto === 'static') {
    const c = parseCidr(opt(s, 'ipaddr'));
    u.static = {
      address: c?.address ?? '',
      mask: c?.mask ?? 24,
      gateway: opt(s, 'gateway') ?? '',
      dns: list(s, 'dns'),
    };
  }
  if (proto === 'dhcp') Object.assign(u, uplinkMock.readDhcp(cfg, id)); // #425
  return u;
}

export function defaultsOf(cfg: Configs, ssh: { key_only: boolean; keys: string[] }): WizardPlan {
  const roles = rolesOf(cfg);
  const has = (r: PortRole) => Object.values(roles).includes(r);
  const ids = (['wan', 'wan2'] as const).filter((id) => has(id) && cfg.network?.[id]);
  const policy = mwan3Policy(cfg) ?? 'failover';
  const members = list(cfg.mwan3?.[policy === 'failover' ? 'failover' : 'balanced'], 'use_member')
    .map((m) => cfg.mwan3?.[m])
    .filter((m): m is UciSection => !!m)
    .map((m) => ({
      interface: opt(m, 'interface') as 'wan' | 'wan2' | 'wwan',
      metric: +(opt(m, 'metric') ?? 1),
      weight: +(opt(m, 'weight') ?? 1),
    }));
  const track = cfg.mwan3?.wan;

  const lan = cfg.network?.lan;
  const cidr = routedLan(cfg) ??
    (meshMock.isClient(cfg) ? parseCidr(opt(cfg.orbo?.mesh, 'lan_ipaddr')) : undefined) ??
    parseCidr(opt(lan, 'ipaddr')) ?? { address: '192.168.1.1', mask: 24 };
  const pool = cfg.dhcp?.lan;
  const net = netOf(cidr.address, cidr.mask);
  const start = net + +(opt(pool, 'start') ?? 100);
  const dnsmasq = sections(cfg, 'dhcp', 'dnsmasq')[0];
  const servers = list(dnsmasq, 'server');
  const dns: NonNullable<WizardPlan['lan']>['dns'] = opt(cfg.orbo?.dns, 'doh_pending') // router packages (#403)
    ? { mode: 'encrypted' }
    : opt(dnsmasq, 'noresolv') !== '1'
      ? { mode: 'provider' }
      : servers.every((s) => ENCRYPTED_DNS.includes(s))
        ? { mode: 'encrypted' }
        : { mode: 'custom', servers };
  const sub = (id: 'guest' | 'iot') =>
    meshMock.sideCidr(cfg, id) ?? parseCidr(opt(cfg.network?.[id], 'ipaddr'));
  const guest = sub('guest');
  const iot = sub('iot');

  const radios = radiosOf(cfg);
  const aps = sections(cfg, 'wireless', 'wifi-iface').filter((s) => opt(s, 'mode') === 'ap');
  const networks: WizardWifiNetwork[] = [];
  for (const network of ['lan', 'guest', 'iot'] as const) {
    const mine = aps.filter((s) => opt(s, 'network') === network);
    if (!mine.length) continue;
    const bandOf = (s: UciSection) => radios.find((r) => r.radio === opt(s, 'device'))?.band;
    const main = mine.find((s) => bandOf(s) !== '6g') ?? mine[0]!;
    const ssid = opt(main, 'ssid') ?? '';
    const band_ssids: Partial<Record<WifiBand, string>> = {};
    for (const s of mine) if (opt(s, 'ssid') !== ssid) band_ssids[bandOf(s)!] = opt(s, 'ssid') ?? '';
    const key = opt(main, 'key');
    networks.push({
      network,
      enabled: mine.some((s) => opt(s, 'disabled') !== '1'),
      ssid,
      ...(key ? { key } : {}),
      encryption: (opt(main, 'encryption') ?? 'none') as WifiEncryption,
      bands: BANDS.filter((b) => mine.some((s) => bandOf(s) === b)),
      ...(Object.keys(band_ssids).length ? { band_ssids } : {}),
      ...(opt(main, 'hidden') === '1' ? { hidden: true } : {}),
    });
  }
  const sys = sections(cfg, 'system', 'system')[0];
  const main = cfg.orbo?.main;
  const serial = tvMock.service(cfg, false)?.serial; // TV box port (#425)

  return {
    admin: { ssh: { key_only: ssh.key_only, keys: [...ssh.keys] } },
    ports: { roles, ...(serial ? { tv: { serial } } : {}) },
    internet: (meshMock.roleOf(cfg) === 'switch'
      ? { mode: 'switch', uplinks: [] }
      : meshMock.roleOf(cfg) === 'ap'
        ? { mode: 'ap', uplinks: [], ...(meshMock.sideOf(cfg).length ? { ap: { side: true } } : {}) }
        : undefined) ??
      satelliteOf(cfg) ?? {
        mode: ids.length >= 2 ? 'dual' : 'single',
        uplinks: ids.map((id) => uplinkOf(cfg, id)),
        ...(ids.length >= 2
          ? {
              dual: {
                policy,
                members,
                track_ip: list(track, 'track_ip'),
                interval: +(opt(track, 'interval') ?? 5),
                down: +(opt(track, 'down') ?? 3),
              },
            }
          : {}),
      },
    lan: {
      ...cidr,
      dhcp: {
        start: intToIp(start),
        end: intToIp(start + +(opt(pool, 'limit') ?? 150) - 1),
        leasetime: parseInt(opt(pool, 'leasetime') ?? '12', 10),
      },
      domain: opt(dnsmasq, 'domain') ?? 'lan',
      dns,
      ...(guest ? { guest } : {}),
      ...(iot ? { iot } : {}),
    },
    wifi: { country: opt(sections(cfg, 'wireless', 'wifi-device')[0], 'country') ?? 'US', networks },
    system: {
      hostname: opt(sys, 'hostname') ?? 'OpenWrt',
      zonename: opt(sys, 'zonename') ?? 'UTC',
      update_check: opt(main, 'update_check') === '1',
      theme: (opt(main, 'theme') ?? 'system') as 'system' | 'light' | 'dark',
    },
  };
}

/** mesh (#250): a satellite reads back as such, with the code it was paired with. */
function satelliteOf(cfg: Configs): NonNullable<WizardPlan['internet']> | undefined {
  const code = opt(cfg.orbo?.mesh, 'code');
  if (meshMock.roleOf(cfg) !== 'satellite' || !meshMock.decodeCode(code)) return undefined;
  const backhaul = opt(cfg.orbo?.mesh, 'backhaul') === 'wired' ? 'wired' : 'wireless';
  return { mode: 'satellite', uplinks: [], satellite: { code: code!, backhaul } };
}

/** mesh (#250): the plan makes this router a satellite. */
const satellitePlan = (plan: WizardPlan) => plan.internet?.mode === 'satellite' && !!plan.internet.satellite;
/** access point mode (#345): the plan makes this router an access point behind another router. */
const apPlan = (plan: WizardPlan) => plan.internet?.mode === 'ap';
/** switch mode (#401): the plan makes this device a switch behind the main router. */
const switchPlan = (plan: WizardPlan) => plan.internet?.mode === 'switch';

/* ── validation (`wizard validate`) ──────────────────────────────────── */

export interface PlanContext {
  cfg: Configs;
  passwordSet: boolean;
  /* bridge mode (#232) */
  relayd?: boolean;
  /** Free (#425): the package of its tunnel is installed. */
  has?: (f: FeatureId) => boolean;
  /** The Wi-Fi uplink's address now. */
  wwan?: Cidr;
  /** mesh (#250): the mesh wpad is installed. */
  meshWpad?: boolean;
  /** mesh networks (#367): the vxlan package is installed. */
  vxlan?: boolean;
  /** router packages (#403): https-dns-proxy is installed (default: yes). */
  doh?: boolean;
}

/** bridge mode (#232): the plan relays the upstream Wi-Fi to the LAN ports. */
const bridgedPlan = (plan: WizardPlan) =>
  plan.internet?.mode === 'wwan' && plan.internet.wwan?.bridge === true;

const STEP_OF: Record<string, WizardStepId> = {
  admin: 'admin',
  ports: 'ports',
  internet: 'internet',
  lan: 'lan',
  wifi: 'wifi',
  system: 'system',
};
export const stepOf = (field: string): WizardStepId => STEP_OF[field.split('.')[0]!] ?? 'review';

const SSH_KEY =
  /^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com) [A-Za-z0-9+/]+={0,3}( .*)?$/;
const HOSTNAME = /^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/;
const DOMAIN = /^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$/;
const bytes = (s: string) => new TextEncoder().encode(s).length;
const int = (v: unknown, min: number, max: number) =>
  typeof v === 'number' && Number.isInteger(v) && v >= min && v <= max;

function keyError(enc: WifiEncryption, key: string | undefined): string | undefined {
  if (enc === 'none') return undefined;
  if (!key) return 'required';
  if (/^[0-9A-Fa-f]{64}$/.test(key)) return undefined;
  return key.length < 8 ? 'too-short' : key.length > 63 ? 'too-long' : undefined;
}
const ssidError = (s: unknown) =>
  typeof s !== 'string' || bytes(s) < 1 ? 'required' : bytes(s) > 32 ? 'too-long' : undefined;

export function validatePlan(
  plan: WizardPlan,
  ctx: PlanContext,
): { errors: WizardIssue[]; warnings: WizardIssue[] } {
  const errors: WizardIssue[] = [];
  const warnings: WizardIssue[] = [];
  const e = (field: string, code: string, params?: WizardIssue['params']) =>
    void errors.push({ step: stepOf(field), field, code, ...(params ? { params } : {}) });
  const w = (field: string, code: string, params?: WizardIssue['params']) =>
    void warnings.push({ step: stepOf(field), field, code, ...(params ? { params } : {}) });
  const cfg = ctx.cfg;

  // admin
  const a = plan.admin;
  if (!a) e('admin', 'required');
  else {
    if (a.password === undefined || a.password === '') {
      if (!ctx.passwordSet) e('admin.password', 'required');
    } else if (a.password.length < 10) e('admin.password', 'too-short', { min: 10 });
    if (a.ssh?.key_only && !(a.ssh.keys ?? []).length) e('admin.ssh.keys', 'no-key');
    (a.ssh?.keys ?? []).forEach((k, i) => SSH_KEY.test(k.trim()) || e(`admin.ssh.keys.${i}`, 'bad-key'));
  }

  // system
  const s = plan.system;
  if (!s) e('system', 'required');
  else {
    if (!HOSTNAME.test(s.hostname ?? '')) e('system.hostname', 'bad-value');
    if (!TIMEZONES.some((z) => z.name === s.zonename)) e('system.zonename', 'not-found');
  }

  for (const k of ['ports', 'internet', 'lan', 'wifi'] as const) if (!plan[k]) e(k, 'required');
  const roles = plan.ports?.roles ?? {};
  const mode = plan.internet?.mode;

  // ports
  if (plan.ports && mode === 'switch') {
    const r = sw.checkRoles(plan.ports.roles, 'ports.roles.', { here: requestPort() });
    for (const x of r.errors) e(x.field, x.code);
    for (const x of r.warnings) w(x.field, x.code);
  } else if (plan.ports) {
    const valid: PortRole[] = ['wan', 'wan2', 'lan', 'guest', 'iot', 'tv', 'off'];
    for (const p of PORTS) {
      const r = roles[p.device];
      if (r === undefined) e(`ports.roles.${p.device}`, 'required');
      else if (!valid.includes(r)) e(`ports.roles.${p.device}`, 'bad-value');
    }
    for (const dev of Object.keys(roles))
      if (!PORTS.some((p) => p.device === dev)) e(`ports.roles.${dev}`, 'not-found');
    for (const wan of ['wan', 'wan2'] as const) {
      const devs = Object.keys(roles).filter((d) => roles[d] === wan);
      devs.slice(1).forEach((d) => e(`ports.roles.${d}`, 'too-many'));
    }
    // TV box port (#425)
    const tv = tvPlanned(plan);
    if (!tv || !Object.values(roles).includes(tv))
      for (const [d, r] of Object.entries(roles)) if (r === 'tv') e(`ports.roles.${d}`, 'no-tv');
    for (const [f, code] of Object.entries(tvMock.errorsOf(plan.ports.tv))) e(`ports.${f}`, code);
    if (mode !== 'wwan' && mode !== 'satellite' && mode !== 'ap' && !Object.values(roles).includes('wan'))
      e('ports.roles', 'no-wan');
    const here = requestPort();
    if (here && roles[here] && roles[here] !== 'lan')
      (roles[here] === 'off' ? e : w)(`ports.roles.${here}`, 'request-port');
  }

  // internet
  const inet = plan.internet;
  if (inet) {
    const n = { single: 1, dual: 2, wwan: 0, satellite: 0, ap: 0, switch: 0 }[inet.mode];
    if (n === undefined) e('internet.mode', 'bad-value');
    else if ((inet.uplinks ?? []).length !== n)
      e('internet.uplinks', n > (inet.uplinks ?? []).length ? 'required' : 'too-many');
    (inet.uplinks ?? []).forEach((u, i) => {
      const f = `internet.uplinks.${i}`;
      if (u.interface !== 'wan' && u.interface !== 'wan2') e(`${f}.interface`, 'bad-value');
      else if (u.proto !== 'modem' && !Object.values(roles).includes(u.interface))
        e(`${f}.interface`, 'not-found');
      if (u.name !== undefined && (u.name.length < 1 || u.name.length > 32)) e(`${f}.name`, 'too-long');
      if (u.proto === 'pppoe') {
        if (!u.pppoe?.username) e(`${f}.pppoe.username`, 'required');
        if (!u.pppoe?.password) e(`${f}.pppoe.password`, 'required');
        if (u.pppoe?.vlan !== undefined && !int(u.pppoe.vlan, 1, 4094)) e(`${f}.pppoe.vlan`, 'out-of-range');
      } else if (u.proto === 'static') {
        const st = u.static;
        if (!isIpv4(st?.address)) e(`${f}.static.address`, 'bad-value');
        if (!int(st?.mask, 1, 32)) e(`${f}.static.mask`, 'out-of-range');
        if (!isIpv4(st?.gateway)) e(`${f}.static.gateway`, 'bad-value');
        (st?.dns ?? []).forEach((d, j) => isIpv4(d) || e(`${f}.static.dns.${j}`, 'bad-value'));
      } else if (u.proto === 'modem') e(`${f}.proto`, 'no-modem');
      else if (u.proto !== 'dhcp') e(`${f}.proto`, 'bad-value');
      else for (const [k, code] of Object.entries(uplinkMock.errorsOf(cfg, u, ctx.has))) e(`${f}.${k}`, code); // #425
    });
    if (inet.mode === 'dual') {
      const d = inet.dual;
      if (!d) e('internet.dual', 'required');
      else {
        if (d.policy !== 'failover' && d.policy !== 'balance') e('internet.dual.policy', 'bad-value');
        const allowed = new Set<string>((inet.uplinks ?? []).map((u) => u.interface));
        if (inet.wwan?.backup) allowed.add('wwan');
        (d.members ?? []).forEach((m, i) => {
          if (!allowed.has(m.interface)) e(`internet.dual.members.${i}.interface`, 'not-found');
          if (!int(m.metric, 1, 256)) e(`internet.dual.members.${i}.metric`, 'out-of-range');
          if (!int(m.weight, 1, 1000)) e(`internet.dual.members.${i}.weight`, 'out-of-range');
        });
        if ((d.members ?? []).length !== allowed.size) e('internet.dual.members', 'required');
        if (!(d.track_ip ?? []).length) e('internet.dual.track_ip', 'required');
        else if (d.track_ip.length > 4) e('internet.dual.track_ip', 'too-many');
        (d.track_ip ?? []).forEach((ip, i) => isIpv4(ip) || e(`internet.dual.track_ip.${i}`, 'bad-value'));
        if (!int(d.interval, 1, 60)) e('internet.dual.interval', 'out-of-range');
        if (!int(d.down, 1, 10)) e('internet.dual.down', 'out-of-range');
      }
    }
    if (inet.mode === 'wwan' && !inet.wwan) e('internet.wwan', 'required');
    if (inet.wwan) {
      const ww = inet.wwan;
      if (!cfg.wireless?.[ww.radio] || cfg.wireless[ww.radio]!['.type'] !== 'wifi-device')
        e('internet.wwan.radio', 'no-radio');
      const se = ssidError(ww.ssid);
      if (se) e('internet.wwan.ssid', se);
      const ke = keyError(ww.encryption, ww.key);
      if (ke) e('internet.wwan.key', ke);
      // bridge mode (#232)
      if (ww.bridge && inet.mode !== 'wwan') e('internet.wwan.bridge', 'bad-value');
      else if (ww.bridge && !ctx.relayd) e('internet.wwan.bridge', 'not-found', { package: 'relayd' });
    }
    if (bridgedPlan(plan) !== isBridge(cfg)) w('internet.wwan.bridge', 'reconnect');
    // mesh (#250): see validate_plan in router/lib/orbo/wizard.uc.
    if (inet.mode === 'satellite') {
      const sat = inet.satellite;
      if (!sat) e('internet.satellite', 'required');
      else {
        const bad = meshMock.satelliteErrors(
          cfg,
          { enabled: true, code: sat.code, backhaul: sat.backhaul },
          { meshWpad: !!ctx.meshWpad, vxlan: !!ctx.vxlan },
        );
        for (const [k, code] of Object.entries(bad ?? {}))
          if (k === 'package')
            e('internet.satellite.backhaul', 'not-found', { package: meshMock.MESH_PACKAGE });
          else e(`internet.satellite.${k}`, code === 'not-allowed' ? 'bad-value' : code);
      }
    }
    // access point mode (#345)
    if (inet.ap?.side !== undefined && typeof inet.ap.side !== 'boolean') e('internet.ap.side', 'bad-value');
    if (inet.mode === 'ap' && meshMock.roleOf(cfg) === 'main') e('internet.ap.role', 'not-allowed');
    if (inet.mode === 'switch' && meshMock.roleOf(cfg) === 'main') e('internet.switch.role', 'not-allowed');
    if (switchPlan(plan) !== (meshMock.roleOf(cfg) === 'switch')) w('internet.switch', 'reconnect');
    else if (apPlan(plan) !== (meshMock.roleOf(cfg) === 'ap')) w('internet.ap', 'reconnect');
    else if (satellitePlan(plan) !== (meshMock.roleOf(cfg) === 'satellite'))
      w('internet.satellite', 'reconnect');
  }

  // lan
  const lan = plan.lan;
  if (lan) {
    const okAddr = isIpv4(lan.address) && int(lan.mask, 16, 30);
    if (!isIpv4(lan.address)) e('lan.address', 'bad-value');
    if (!int(lan.mask, 16, 30)) e('lan.mask', 'out-of-range');
    if (okAddr) {
      const net = netOf(lan.address, lan.mask);
      const last = net + maskBits(lan.mask) - 1;
      const inside = (ip: string) => ipToInt(ip) > net && ipToInt(ip) < last;
      if (!inside(lan.address)) e('lan.address', 'bad-value');
      const bad = (k: 'start' | 'end') => {
        const ip = lan.dhcp?.[k];
        if (!isIpv4(ip)) return e(`lan.dhcp.${k}`, 'bad-value');
        if (!inside(ip))
          return e(`lan.dhcp.${k}`, 'outside-subnet', { min: intToIp(net + 1), max: intToIp(last - 1) });
        return undefined;
      };
      bad('start');
      bad('end');
      if (isIpv4(lan.dhcp?.start) && isIpv4(lan.dhcp?.end) && ipToInt(lan.dhcp.start) > ipToInt(lan.dhcp.end))
        e('lan.dhcp.end', 'out-of-range', { min: lan.dhcp.start });
      const router = ipToInt(lan.address);
      if (isIpv4(lan.dhcp?.start) && isIpv4(lan.dhcp?.end))
        if (router >= ipToInt(lan.dhcp.start) && router <= ipToInt(lan.dhcp.end))
          e('lan.dhcp.start', 'overlap', { address: lan.address });
      for (const id of ['guest', 'iot'] as const) {
        const sub = lan[id];
        if (!sub) continue;
        if (!isIpv4(sub.address)) e(`lan.${id}.address`, 'bad-value');
        else if (!int(sub.mask, 16, 30)) e(`lan.${id}.mask`, 'out-of-range');
        else if (overlaps(sub, lan)) e(`lan.${id}.address`, 'overlap');
      }
      const { guest: g, iot: io } = lan;
      if (g && io && isIpv4(g.address) && isIpv4(io.address) && int(g.mask, 16, 30) && int(io.mask, 16, 30))
        if (overlaps(g, io)) e('lan.iot.address', 'overlap');
      const was = routedLan(cfg) ?? parseCidr(opt(cfg.network?.lan, 'ipaddr'));
      if (
        was &&
        was.address !== lan.address &&
        !bridgedPlan(plan) &&
        !satellitePlan(plan) &&
        !apPlan(plan) &&
        !switchPlan(plan)
      )
        w('lan.address', 'reconnect', { url: uiUrl(lan.address) });
    }
    if (!int(lan.dhcp?.leasetime, 1, 168)) e('lan.dhcp.leasetime', 'out-of-range');
    if (!DOMAIN.test(lan.domain ?? '')) e('lan.domain', 'bad-value');
    if (lan.dns?.mode === 'custom') {
      if (!(lan.dns.servers ?? []).length) e('lan.dns.servers', 'required');
      else if (lan.dns.servers.length > 2) e('lan.dns.servers', 'too-many');
      (lan.dns.servers ?? []).forEach((d, i) => isIpv4(d) || e(`lan.dns.servers.${i}`, 'bad-value'));
    } else if (lan.dns?.mode !== 'encrypted' && lan.dns?.mode !== 'provider') e('lan.dns.mode', 'bad-value');
    // router packages (#403): encrypted DNS starts once its package is there
    if (lan.dns?.mode === 'encrypted' && ctx.doh === false && routerPlan(plan))
      w('lan.dns.mode', 'later', { package: 'https-dns-proxy' });
  }

  // wifi
  const wifi = plan.wifi;
  if (wifi) {
    if (!/^[A-Z]{2}$/.test(wifi.country ?? '')) e('wifi.country', 'bad-value');
    const radios = radiosOf(cfg).map((r) => r.band);
    const seen = new Set<string>();
    (wifi.networks ?? []).forEach((n, i) => {
      const f = `wifi.networks.${i}`;
      if (seen.has(n.network)) e(`${f}.network`, 'exists');
      seen.add(n.network);
      const se = ssidError(n.ssid);
      if (se) e(`${f}.ssid`, se);
      const ke = keyError(n.encryption, n.key);
      if (ke) e(`${f}.key`, ke);
      if (!(n.bands ?? []).length) e(`${f}.bands`, 'required');
      (n.bands ?? []).forEach((b, j) => radios.includes(b) || e(`${f}.bands.${j}`, 'no-radio'));
      for (const [b, ssid] of Object.entries(n.band_ssids ?? {})) {
        const be = ssidError(ssid);
        if (be) e(`${f}.band_ssids.${b}`, be);
      }
      const home =
        n.network === 'lan'
          ? sections(cfg, 'wireless', 'wifi-iface').find(
              (x) => x['.name'] === 'home_2g' || x['.name'] === 'home_5g',
            )
          : undefined;
      if (home && (opt(home, 'ssid') !== n.ssid || opt(home, 'key') !== n.key))
        w(`${f}.ssid`, 'reconnect', { ssid: n.ssid });
    });
  }
  return { errors, warnings };
}

export const uiUrl = (address: string) => `http://${address}:${UI_PORT}`;

/** `WIFI:` QR payload (special characters escaped as the format asks). */
export function wifiQr(ssid: string, enc: WifiEncryption, key?: string): string {
  const esc = (s: string) => s.replace(/([\\;,:"])/g, '\\$1');
  if (enc === 'none') return `WIFI:T:nopass;S:${esc(ssid)};;`;
  return `WIFI:T:${enc === 'psk2' ? 'WPA' : 'SAE'};S:${esc(ssid)};P:${esc(key ?? '')};;`;
}

export function reconnectOf(
  plan: WizardPlan,
  warnings: WizardIssue[],
  ctx?: PlanContext,
): WizardValidation['reconnect'] {
  const lanMoved = warnings.some((x) => x.field === 'lan.address' && x.code === 'reconnect');
  const wifiIdx = warnings.find((x) => x.code === 'reconnect' && x.field.startsWith('wifi.'));
  const bridge = warnings.some((x) => x.field === 'internet.wwan.bridge' && x.code === 'reconnect');
  const satellite = warnings.some(
    (x) =>
      ['internet.satellite', 'internet.ap', 'internet.switch'].includes(x.field) && x.code === 'reconnect',
  );
  if (!lanMoved && !wifiIdx && !bridge && !satellite) return undefined;
  const home = plan.wifi?.networks.find((n) => n.network === 'lan');
  const address = plan.lan?.address ?? '192.168.1.1';
  const out: NonNullable<WizardValidation['reconnect']> = {
    url: uiUrl(address),
    ...(wifiIdx && home ? { ssid: home.ssid, qr: wifiQr(home.ssid, home.encryption, home.key) } : {}),
  };
  // bridge mode (#232): see reconnect_of in router/lib/orbo/wizard.uc.
  if (bridge) {
    const on = bridgedPlan(plan);
    const sys = ctx ? sections(ctx.cfg, 'system', 'system')[0] : undefined;
    out.bridge = on ? 'on' : 'off';
    out.hostname = opt(sys, 'hostname') ?? 'OpenWrt';
    if (on && ctx) {
      out.fallback = uiUrl(fallbackOf(ctx).address);
      out.url = ctx.wwan ? uiUrl(ctx.wwan.address) : out.fallback;
    }
  }
  // mesh (#250)
  if (satellite) {
    const ap = apPlan(plan) || switchPlan(plan); // #345, #401
    const on = ap || satellitePlan(plan);
    const pair = on && !ap ? meshMock.decodeCode(plan.internet!.satellite!.code) : null;
    const sys = ctx ? sections(ctx.cfg, 'system', 'system')[0] : undefined;
    out.bridge = on ? 'on' : 'off';
    out.satellite = true;
    if (ap) out.ap = true;
    if (switchPlan(plan)) out.switch = true;
    out.hostname = opt(sys, 'hostname') ?? 'OpenWrt';
    if (on) {
      out.fallback = uiUrl(meshMock.fallbackOf(pair).address);
      out.url = out.fallback;
      delete out.ssid;
      delete out.qr;
      if (pair?.h) out.main = pair.h;
    }
  }
  return out;
}

/** bridge mode (#232): Orbo's address on the LAN ports, the current one when already bridged. */
const fallbackOf = (ctx: PlanContext): Cidr =>
  (isBridge(ctx.cfg) ? parseCidr(opt(ctx.cfg.network?.lan, 'ipaddr')) : undefined) ??
  bridgeFallback(ctx.wwan);

/* ── plan to change ops (`wizard stage`, `ports setRoles`) ───────────── */

type Values = Record<string, UciValue>;

/** Builds ops against `cfg`, leaving out values that are already set. */
export class Ops {
  readonly ops: ChangeOp[] = [];
  constructor(private readonly cfg: Configs) {}
  section(config: string, name: string) {
    return this.cfg[config]?.[name];
  }
  set(config: string, section: string, values: Values) {
    const s = this.section(config, section);
    const changed: Values = {};
    for (const [k, v] of Object.entries(values)) {
      const cur = s?.[k];
      const same = Array.isArray(v)
        ? Array.isArray(cur)
          ? cur.join('\0') === v.join('\0')
          : v.length === 0 && cur === undefined
        : v === ''
          ? cur === undefined
          : cur === v;
      if (!same) changed[k] = v;
    }
    if (Object.keys(changed).length) this.ops.push({ op: 'set', config, section, values: changed });
  }
  /** Set on an existing section, or add it with this name. */
  ensure(config: string, type: string, name: string, values: Values) {
    if (this.section(config, name)) this.set(config, name, values);
    else {
      const v = Object.fromEntries(
        Object.entries(values).filter(([, x]) => x !== '' && !(Array.isArray(x) && !x.length)),
      );
      this.ops.push({ op: 'add', config, type, name, values: v });
    }
  }
  remove(config: string, section: string) {
    if (this.section(config, section)) this.ops.push({ op: 'delete', config, section });
  }
}

/**
 * `carry` (#353): the side networks tagged on every LAN port (access point mode); without it, a LAN port
 * keeps its tags and a new one gets those every LAN port has.
 */
export function portOps(o: Ops, cfg: Configs, roles: PortRoles, carry?: string[]) {
  const was = rolesOf(cfg);
  const bridge = sw.bridgeName(cfg);
  const byRole = (r: PortRole) => PORTS.map((p) => p.device).filter((d) => roles[d] === r);
  const bridged = PORTS.map((p) => p.device).filter((d) => ['lan', 'guest', 'iot'].includes(roles[d]!));
  const br = sections(cfg, 'network', 'device').find((s) => opt(s, 'name') === bridge);
  if (br && bridge === 'br-lan') o.set('network', br['.name'], { ports: bridged });
  for (const role of ['lan', 'iot', 'guest'] as const) {
    const s = sections(cfg, 'network', 'bridge-vlan').find((x) => opt(x, 'vlan') === VLAN[role]);
    const tags = list(s, 'ports').flatMap((e) => (e.endsWith(':t') ? [e.slice(0, -2)] : []));
    const lans = byRole('lan');
    const old = lans.filter((d) => was[d] === 'lan');
    const shared = old.length > 0 && old.every((d) => tags.includes(d));
    const tagged =
      role === 'lan' ? [] : lans.filter((d) => (carry ? carry.includes(role) : shared || tags.includes(d)));
    const ports = [...byRole(role).map((d) => `${d}:u*`), ...tagged.map((d) => `${d}:t`)];
    if (s) o.set('network', s['.name'], { ports });
    else if (ports.length)
      o.ops.push({
        op: 'add',
        config: 'network',
        type: 'bridge-vlan',
        values: { device: bridge, vlan: VLAN[role], ports },
      });
    if (role !== 'lan' && byRole(role).length) {
      const sub = DEFAULT_SUBNET[role];
      o.ensure('network', 'interface', role, {
        device: `${bridge}.${VLAN[role]}`,
        proto: 'static',
        ...(o.section('network', role) ? {} : { ipaddr: `${sub.address}/${sub.mask}` }),
      });
    }
  }
  for (const wan of ['wan', 'wan2'] as const) {
    const dev = byRole(wan)[0];
    // The uplink keeps its VLAN (#425).
    const { vlan } = uplinkMock.splitDevice(opt(o.section('network', wan), 'device'));
    const device = vlan === undefined ? dev : `${dev}.${vlan}`;
    const tunnel = opt(o.section('network', wan), 'orbo_tunnel') !== undefined; // Free (#425)
    if (dev)
      o.ensure('network', 'interface', wan, {
        device: device!,
        disabled: tunnel ? '1' : '',
        ...(tunnel ? { orbo_tunnel: '1' } : {}),
      });
    else if (o.section('network', wan))
      o.set('network', wan, { disabled: '1', ...(tunnel ? { orbo_tunnel: '0' } : {}) });
  }
}

function internetOps(o: Ops, cfg: Configs, plan: WizardPlan) {
  const inet = plan.internet!;
  inet.uplinks.forEach((u) => uplinkMock.uplinkOps(o, u));
  const ww = inet.wwan;
  if (ww) {
    o.ensure('wireless', 'wifi-iface', 'wwan', {
      device: ww.radio,
      mode: 'sta',
      ssid: ww.ssid,
      bssid: ww.bssid ?? '',
      encryption: ww.encryption,
      key: ww.encryption === 'none' ? '' : (ww.key ?? ''),
      network: 'wwan',
    });
    o.ensure('network', 'interface', 'wwan', { proto: 'dhcp', metric: '30' });
    const zone = sections(cfg, 'firewall', 'zone').find((z) => opt(z, 'name') === 'wwan');
    const zv = {
      name: 'wwan',
      network: ['wwan'],
      input: 'REJECT',
      output: 'ACCEPT',
      forward: 'REJECT',
      masq: '1',
    };
    if (zone) o.set('firewall', zone['.name'], zv);
    else o.ops.push({ op: 'add', config: 'firewall', type: 'zone', values: zv });
  } else {
    o.remove('wireless', 'wwan');
  }
  const d = inet.dual;
  if (inet.mode === 'dual' && d) {
    const names = d.members.map((m) => {
      const name = `${m.interface}_m${m.metric}_w${m.weight}`;
      o.ensure('mwan3', 'member', name, {
        interface: m.interface,
        metric: String(m.metric),
        weight: String(m.weight),
      });
      o.ensure('mwan3', 'interface', m.interface, {
        enabled: '1',
        track_ip: d.track_ip,
        interval: String(d.interval),
        down: String(d.down),
      });
      return name;
    });
    const policy = d.policy === 'failover' ? 'failover' : 'balanced';
    o.ensure('mwan3', 'policy', policy, { use_member: names, last_resort: 'default' });
    if (o.section('mwan3', 'default_rule_v4')) o.set('mwan3', 'default_rule_v4', { use_policy: policy });
  }
}

/* router packages (#403): mirrors router_plan and router_features of router/lib/orbo/wizard.uc. */
const routerPlan = (plan: WizardPlan) =>
  ['single', 'dual', 'wwan'].includes(plan.internet?.mode ?? 'single') && !plan.internet?.wwan?.bridge;

/** The uplink of the plan whose provider has a TV service (#425). */
const tvPlanned = (plan: WizardPlan) =>
  plan.internet?.uplinks?.find((u) => u.proto === 'dhcp' && u.orange)?.interface;

export function routerFeatures(plan: WizardPlan): FeatureId[] {
  if (!routerPlan(plan)) return [];
  const tv: FeatureId[] = Object.values(plan.ports?.roles ?? {}).includes('tv') ? ['igmpproxy'] : [];
  if (plan.router_packages !== false) return [...tv, 'mwan3', 'sqm', 'wireguard', 'doh'];
  return [
    ...tv,
    ...(plan.internet?.mode === 'dual' ? (['mwan3'] as const) : []),
    ...(plan.lan?.dns.mode === 'encrypted' ? (['doh'] as const) : []),
  ];
}

function lanOps(o: Ops, cfg: Configs, plan: WizardPlan, carried: string[], doh = true) {
  const lan = plan.lan!;
  o.set('network', 'lan', { ipaddr: `${lan.address}/${lan.mask}` });
  const net = netOf(lan.address, lan.mask);
  const start = ipToInt(lan.dhcp.start);
  o.set('dhcp', 'lan', {
    start: String(start - net),
    limit: String(ipToInt(lan.dhcp.end) - start + 1),
    leasetime: `${lan.dhcp.leasetime}h`,
  });
  const dnsmasq = sections(cfg, 'dhcp', 'dnsmasq')[0];
  if (dnsmasq) {
    const later = lan.dns.mode === 'encrypted' && !doh && routerPlan(plan); // router packages (#403)
    const dns = later ? { mode: 'provider' as const } : lan.dns;
    if (later || opt(cfg.orbo?.dns, 'doh_pending'))
      o.set('orbo', 'dns', { doh_pending: later ? 'setup' : '' });
    o.set('dhcp', dnsmasq['.name'], {
      domain: lan.domain,
      local: `/${lan.domain}/`,
      noresolv: dns.mode === 'provider' ? '' : '1',
      server: dns.mode === 'encrypted' ? ENCRYPTED_DNS : dns.mode === 'custom' ? dns.servers : [],
    });
  }
  for (const id of ['guest', 'iot'] as const) {
    const sub = lan[id];
    if (sub && !carried.includes(id) && o.section('network', id))
      o.set('network', id, { ipaddr: `${sub.address}/${sub.mask}` });
  }
}

function wifiOps(o: Ops, cfg: Configs, plan: WizardPlan) {
  const wifi = plan.wifi!;
  const radios = radiosOf(cfg);
  for (const r of radios) o.set('wireless', r.radio, { country: wifi.country });
  for (const network of ['lan', 'guest', 'iot'] as const) {
    const n = wifi.networks.find((x) => x.network === network);
    for (const r of radios) {
      const name = `${IFACE_PREFIX[network]}_${r.band}`;
      if (!n || !n.bands.includes(r.band)) {
        o.remove('wireless', name);
        continue;
      }
      const encryption = r.band === '6g' ? 'sae' : n.encryption;
      o.ensure('wireless', 'wifi-iface', name, {
        device: r.radio,
        mode: 'ap',
        network,
        ssid: n.band_ssids?.[r.band] ?? n.ssid,
        encryption,
        key: n.encryption === 'none' ? '' : (n.key ?? ''),
        disabled: n.enabled ? '' : '1',
        hidden: n.hidden ? '1' : '',
        ...(network === 'lan' ? {} : { isolate: '1' }),
      });
    }
  }
}

function systemOps(o: Ops, cfg: Configs, plan: WizardPlan) {
  const s = plan.system;
  const sys = sections(cfg, 'system', 'system')[0];
  const tz = TIMEZONES.find((z) => z.name === s.zonename)?.tz ?? 'UTC0';
  if (sys) o.set('system', sys['.name'], { hostname: s.hostname, zonename: s.zonename, timezone: tz });
  o.ensure('orbo', 'orbo', 'main', { update_check: s.update_check ? '1' : '0', theme: s.theme });
}

/** The ops `wizard stage` makes for a valid plan. */
export function planOps(plan: WizardPlan, cfg: Configs, ctx?: PlanContext): ChangeOp[] {
  const o = new Ops(cfg);
  // switch mode (#401): the ports' VLANs, the client side, Wi-Fi only with radios; no Internet and LAN steps.
  if (switchPlan(plan)) {
    sw.vlanOps(o, cfg, plan.ports!.roles);
    wifiOps(o, cfg, plan);
    meshMock.satelliteOps(o, cfg, true, {
      ap: true,
      role: 'switch',
      side: sw.sideNets(cfg),
      wnm: !!ctx?.meshWpad,
      fallback: meshMock.fallbackOf(null),
    });
    systemOps(o, cfg, plan);
    return o.ops;
  }
  const satellite = satellitePlan(plan); // mesh (#250): every port LAN
  const ap = apPlan(plan); // access point mode (#345): the same, Guest and Smart home Wi-Fi off
  // The side networks on the cable (#353): those the plan's Wi-Fi has.
  const sat = plan.internet?.satellite;
  const side = satellite
    ? meshMock.pairSide(meshMock.decodeCode(sat!.code), sat!.backhaul)
    : ap && plan.internet?.ap?.side
      ? plan.wifi!.networks.map((n) => n.network).filter((n) => n !== 'lan')
      : [];
  if (ap && !plan.internet?.ap?.side)
    plan = {
      ...plan,
      wifi: {
        ...plan.wifi!,
        networks: plan.wifi!.networks.map((n) => (n.network === 'lan' ? n : { ...n, enabled: false })),
      },
    };
  portOps(
    o,
    cfg,
    satellite || ap ? Object.fromEntries(PORTS.map((p) => [p.device, 'lan' as const])) : plan.ports!.roles,
    satellite || ap ? side : meshMock.sideOf(cfg).length || sw.isSwitch(cfg) ? [] : undefined,
  );
  internetOps(o, cfg, plan);
  // TV box port (#425)
  if (satellite || ap) tvMock.tvOps(o, cfg, {}, undefined);
  else tvMock.tvOps(o, cfg, plan.ports!.roles, tvPlanned(plan), plan.ports!.tv?.serial);
  if (!satellite && !ap) meshMock.satelliteOps(o, cfg, false);
  lanOps(o, cfg, plan, side, ctx?.doh !== false);
  // bridge mode (#232)
  const bridged = bridgedPlan(plan);
  bridgeOps(o, cfg, bridged, {
    ...(bridged ? { fallback: fallbackOf(ctx ?? { cfg, passwordSet: true }) } : {}),
    lan: { address: plan.lan!.address, mask: plan.lan!.mask },
  });
  wifiOps(o, cfg, plan);
  // mesh (#250): last, over the LAN and Wi-Fi steps.
  if (satellite) {
    const pair = meshMock.decodeCode(plan.internet!.satellite!.code);
    meshMock.satelliteOps(o, cfg, true, {
      pair,
      backhaul: plan.internet!.satellite!.backhaul,
      wnm: !!ctx?.meshWpad,
      fallback: meshMock.fallbackOf(pair),
    });
  }
  if (ap)
    meshMock.satelliteOps(o, cfg, true, {
      ap,
      side,
      wnm: !!ctx?.meshWpad,
      fallback: meshMock.fallbackOf(null),
    });
  systemOps(o, cfg, plan);
  return o.ops;
}

/* ── repeater mode (#182) ────────────────────────────────────────────── */

/** An enabled Wi-Fi uplink (`wireless.wwan` sta + `network.wwan`): `setRoles` then needs no `wan` port. */
export function hasWwan(cfg: Configs): boolean {
  const w = cfg.wireless?.wwan;
  const n = cfg.network?.wwan;
  return !!w && opt(w, 'mode') === 'sta' && opt(w, 'disabled') !== '1' && !!n && opt(n, 'disabled') !== '1';
}

const wiredIn = (roles: PortRoles) => Object.values(roles).some((r) => r === 'wan' || r === 'wan2');

/** orbo.wan `single_ops`: mwan3 on one uplink only (policy `single`, `last_resort default`). */
function singleOps(o: Ops, cfg: Configs, id: 'wan' | 'wan2' | 'wwan') {
  if (!cfg.mwan3) return;
  for (const x of ['wan', 'wan2', 'wwan'])
    if (x !== id && cfg.mwan3[x]?.['.type'] === 'interface') o.set('mwan3', x, { enabled: '0' });
  o.ensure('mwan3', 'interface', id, {
    enabled: '1',
    family: 'ipv4',
    reliability: '1',
    ...(cfg.mwan3[id] ? {} : { track_ip: ['1.1.1.1', '9.9.9.9'] }),
  });
  o.ensure('mwan3', 'member', `${id}_m1_w1`, { interface: id, metric: '1', weight: '1' });
  o.ensure('mwan3', 'policy', 'single', { use_member: [`${id}_m1_w1`], last_resort: 'default' });
  for (const r of ['default_rule_v4', 'default_rule_v6', 'https'])
    if (cfg.mwan3[r]) o.set('mwan3', r, { use_policy: 'single' });
}

/**
 * The ops `ports setRoles` makes. Repeater mode: when the last wired uplink loses its port, mwan3 keeps
 * the Wi-Fi uplink alone; when a port gets `wan` back, that uplink becomes the single one again.
 */
export function roleOps(roles: PortRoles, cfg: Configs, tv?: { serial?: string }): ChangeOp[] {
  const o = new Ops(cfg);
  if (sw.isSwitch(cfg)) {
    sw.vlanOps(o, cfg, roles);
    return o.ops;
  }
  portOps(o, cfg, roles);
  tvMock.tvOps(o, cfg, roles, tvMock.service(cfg, false)?.uplink, tv?.serial); // TV box port (#425)
  const before = wiredIn(rolesOf(cfg));
  const after = wiredIn(roles);
  if (o.ops.length && before && !after && hasWwan(cfg)) singleOps(o, cfg, 'wwan');
  else if (o.ops.length && !before && after)
    singleOps(o, cfg, Object.values(roles).includes('wan') ? 'wan' : 'wan2');
  return o.ops;
}

/** `invalid` fields from issues: plan path → code. */
export const fieldsOf = (issues: WizardIssue[]) => Object.fromEntries(issues.map((i) => [i.field, i.code]));

/** Fallback: a UCI key rejected by the staging engine, mapped to a step by its config. */
export function uciIssue(key: string, code: string): WizardIssue {
  const config = key.split('.')[0]!;
  const step: WizardStepId =
    config === 'wireless'
      ? 'wifi'
      : config === 'dhcp'
        ? 'lan'
        : config === 'mwan3'
          ? 'internet'
          : config === 'system' || config === 'orbo'
            ? 'system'
            : config === 'network'
              ? 'lan'
              : 'review';
  return { step, field: key, code };
}
