// Runtime views (`network.interface dump`, `network.device status`, `network.wireless status`,
// `iwinfo`, `luci-rpc`, `system info`) derived from the running UCI config and the clock. A change
// shows up here once it is applied (confirming or kept), not while it is only staged.
import type {
  AssocStation,
  BoardInfo,
  DeviceStatus,
  DhcpLease,
  HostHints,
  IwinfoInfo,
  NetworkInterface,
  SystemInfo,
  TemperatureSensor,
  UciSection,
  WirelessRadio,
  WirelessStatus,
} from '../api/types';
import { hash, noise } from './clock';
import {
  BOARD,
  CLIENTS,
  IDLE_MBPS,
  MEMORY,
  PORTS,
  ROOT,
  TMP,
  UPLINKS,
  routerMac,
  type Band,
  type DemoClient,
} from './fixtures';
import { mbps, rateAt, totalAt } from './traffic';
import { bridgeName } from './switch';
import { uplinkOff } from '../lib/uplink/uplink';
import { plainProto } from './uplink';
import type { Configs } from './uci';

export interface RuntimeCtx {
  /** Running config: committed, plus the change set while it is being confirmed. */
  cfg: Configs;
  /** ms */
  now: number;
  /** ms, when the router booted. */
  bootAt: number;
  /** ms, when this demo session started (traffic before it is extrapolated). */
  start: number;
  seed: number;
}

const sections = (ctx: RuntimeCtx, config: string, type?: string): UciSection[] =>
  Object.values(ctx.cfg[config] ?? {})
    .filter((s) => !type || s['.type'] === type)
    .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));
const opt = (s: UciSection | undefined, o: string): string | undefined => {
  const v = s?.[o];
  return typeof v === 'string' ? v : Array.isArray(v) ? v.join(' ') : undefined;
};
const list = (s: UciSection | undefined, o: string): string[] => {
  const v = s?.[o];
  return Array.isArray(v) ? v : typeof v === 'string' ? v.split(/\s+/).filter(Boolean) : [];
};
const isOff = (s: UciSection | undefined) => uplinkOff(s);

export const uptime = (ctx: RuntimeCtx) => Math.max(0, Math.floor((ctx.now - ctx.bootAt) / 1000));

/* ── traffic ───────────────────────────────────────────────────────────── */

/** Before the demo started, the line was this busy on average, relative to "now". */
const HISTORY_DUTY = 0.15;

function counter(ctx: RuntimeCtx, meanBytes: number, key: string): number {
  const s0 = Math.max(ctx.bootAt, ctx.start);
  const hist = meanBytes * HISTORY_DUTY * Math.max(0, (s0 - ctx.bootAt) / 1000);
  const t = Math.max(0, (ctx.now - s0) / 1000);
  return Math.floor(hist + totalAt(meanBytes, t, key, ctx.seed));
}

function stats(
  ctx: RuntimeCtx,
  key: string,
  rxMean: number,
  txMean: number,
): NonNullable<DeviceStatus['statistics']> {
  const rx_bytes = counter(ctx, rxMean, key + ':rx');
  const tx_bytes = counter(ctx, txMean, key + ':tx');
  return {
    rx_bytes,
    tx_bytes,
    rx_packets: Math.floor(rx_bytes / 820),
    tx_packets: Math.floor(tx_bytes / 1180),
    rx_errors: 0,
    tx_errors: 0,
    rx_dropped: Math.floor(rx_bytes / 9e7),
    tx_dropped: 0,
    multicast: Math.floor(rx_bytes / 4e6),
    collisions: 0,
  };
}

/* ── wireless ─────────────────────────────────────────────────────────── */

interface WifiIface {
  section: UciSection;
  radio: UciSection;
  radioIndex: number;
  band: Band;
  ifname: string;
  bssid: string;
  mode: string;
  networks: string[];
}

const DEFAULT_CHANNEL: Record<Band, number> = { '2g': 6, '5g': 44, '6g': 37 };

function radioIndex(radio: UciSection, i: number): number {
  const m = /^radio(\d+)$/.exec(radio['.name']);
  return m ? Number(m[1]) : i;
}

/** Enabled interfaces on enabled radios, with the ifnames netifd would give them. */
function wifiIfaces(ctx: RuntimeCtx): WifiIface[] {
  const radios = sections(ctx, 'wireless', 'wifi-device');
  const out: WifiIface[] = [];
  radios.forEach((radio, i) => {
    if (isOff(radio)) return;
    const idx = radioIndex(radio, i);
    const counts: Record<string, number> = {};
    sections(ctx, 'wireless', 'wifi-iface')
      .filter((s) => opt(s, 'device') === radio['.name'] && !isOff(s))
      .forEach((s, k) => {
        const mode = opt(s, 'mode') ?? 'ap';
        const n = (counts[mode] = (counts[mode] ?? -1) + 1);
        out.push({
          section: s,
          radio,
          radioIndex: idx,
          band: (opt(radio, 'band') as Band) ?? '5g',
          ifname: opt(s, 'ifname') ?? `phy${idx}-${mode}${n}`,
          bssid: routerMac(0x20 + idx * 0x10 + k),
          mode,
          networks: list(s, 'network'),
        });
      });
  });
  return out;
}

function channelOf(radio: UciSection, band: Band): number {
  const c = opt(radio, 'channel');
  return c && /^\d+$/.test(c) ? Number(c) : DEFAULT_CHANNEL[band];
}
function frequency(band: Band, ch: number): number {
  return band === '2g' ? (ch === 14 ? 2484 : 2407 + 5 * ch) : band === '5g' ? 5000 + 5 * ch : 5950 + 5 * ch;
}

/** Where a client is connected right now, given the running config. */
export function placement(
  ctx: RuntimeCtx,
  c: DemoClient,
  ifaces = wifiIfaces(ctx),
): WifiIface | 'wired' | null {
  if (c.link.kind === 'offline') return null;
  const link = c.link;
  if (link.kind === 'wired') return PORTS.some((p) => p.device === link.device && p.speed) ? 'wired' : null;
  return (
    ifaces.find((i) => i.mode === 'ap' && i.band === link.band && i.networks.includes(c.network)) ?? null
  );
}

function linkRate(band: Band, signal: number): number {
  if (band === '6g') return signal >= -55 ? 2_401_900 : 1_441_100;
  if (band === '5g') return signal >= -55 ? 1_200_900 : signal >= -65 ? 864_800 : 576_400;
  return signal >= -60 ? 286_800 : signal >= -68 ? 172_000 : 86_000;
}

const meanDown = (c: DemoClient) => mbps(Math.max(c.down, IDLE_MBPS));
const meanUp = (c: DemoClient) => mbps(Math.max(c.up, IDLE_MBPS));

export function wirelessStatus(ctx: RuntimeCtx): WirelessStatus {
  const ifaces = wifiIfaces(ctx);
  const out: WirelessStatus = {};
  for (const radio of sections(ctx, 'wireless', 'wifi-device')) {
    const config: WirelessRadio['config'] = {};
    for (const [k, v] of Object.entries(radio)) if (!k.startsWith('.')) config[k] = v;
    const off = isOff(radio);
    out[radio['.name']] = {
      up: !off,
      pending: false,
      autostart: true,
      disabled: off,
      config,
      interfaces: ifaces
        .filter((i) => i.radio === radio)
        .map((i) => {
          const cfg: WirelessRadio['interfaces'][number]['config'] = { mode: i.mode as 'ap' };
          for (const [k, v] of Object.entries(i.section)) if (!k.startsWith('.')) cfg[k] = v;
          cfg.network = i.networks;
          cfg.hidden = opt(i.section, 'hidden') === '1';
          return { section: i.section['.name'], ifname: i.ifname, config: cfg };
        }),
    };
  }
  return out;
}

function findIface(ctx: RuntimeCtx, device: string): WifiIface | undefined {
  const ifaces = wifiIfaces(ctx);
  return ifaces.find((i) => i.ifname === device) ?? ifaces.find((i) => i.radio['.name'] === device);
}

export function stations(ctx: RuntimeCtx, device: string): AssocStation[] | null {
  const ifaces = wifiIfaces(ctx);
  const iface = ifaces.find((i) => i.ifname === device);
  if (!iface) return null;
  const bucket = Math.floor(ctx.now / 10_000);
  const up = uptime(ctx);
  const station = (key: string, mac: string, signal: number, rate: number, down: number, upMean: number) => {
    const sig = Math.round(signal + (noise(key, ctx.seed, bucket) - 0.5) * 4);
    const r = (k: string) =>
      Math.round((rate * (0.85 + 0.15 * noise(key + k, ctx.seed, bucket))) / 100) * 100;
    const txBytes = counter(ctx, down, key + ':sta-tx');
    const rxBytes = counter(ctx, upMean, key + ':sta-rx');
    return {
      mac,
      signal: sig,
      noise: -92,
      inactive: Math.floor(noise(key + 'i', ctx.seed, Math.floor(ctx.now / 1000)) * 900),
      connected_time: Math.min(up, 600 + (hash(key, ctx.seed) % 86_400)),
      rx: { rate: r('rx'), packets: Math.floor(rxBytes / 640), bytes: rxBytes },
      tx: { rate: r('tx'), packets: Math.floor(txBytes / 1200), bytes: txBytes },
    } satisfies AssocStation;
  };
  return CLIENTS.filter((c) => placement(ctx, c, ifaces) === iface).map((c) => {
    const link = c.link as Extract<DemoClient['link'], { kind: 'wifi' }>;
    return station(c.mac, c.mac, link.signal, linkRate(iface.band, link.signal), meanDown(c), meanUp(c));
  });
}

export function iwinfo(ctx: RuntimeCtx, device: string): IwinfoInfo | null {
  const i = findIface(ctx, device);
  if (!i) return null;
  const channel = channelOf(i.radio, i.band);
  const sta = stations(ctx, i.ifname) ?? [];
  const bitrate = sta.length ? Math.round(sta.reduce((a, s) => a + s.tx.rate, 0) / sta.length) : undefined;
  return {
    phy: `phy${i.radioIndex}`,
    ssid: opt(i.section, 'ssid'),
    bssid: i.bssid,
    mode: 'Master',
    channel,
    frequency: frequency(i.band, channel),
    txpower: Number(opt(i.radio, 'txpower') ?? (i.band === '2g' ? 20 : 23)),
    quality_max: 70,
    noise: -92,
    bitrate,
    htmode: opt(i.radio, 'htmode'),
    hwmodes: i.band === '2g' ? ['b', 'g', 'n', 'ax'] : i.band === '5g' ? ['a', 'n', 'ac', 'ax'] : ['ax'],
  };
}

/* ── network ──────────────────────────────────────────────────────────── */

function parseIpv4(s: UciSection): { address: string; mask: number }[] {
  const mask = opt(s, 'netmask');
  return list(s, 'ipaddr').map((a) => {
    const [address, m] = a.split('/');
    const bits = m
      ? Number(m)
      : mask
        ? mask.split('.').reduce((n, o) => n + (Number(o).toString(2).match(/1/g)?.length ?? 0), 0)
        : 32;
    return { address: address!, mask: bits };
  });
}

export function interfaces(ctx: RuntimeCtx): NetworkInterface[] {
  const up = uptime(ctx);
  // Uplinks came up a little after boot; before a demo reboot they have their board uptimes.
  const wanUp = (fixture: number) =>
    ctx.bootAt > ctx.start
      ? Math.max(0, up - 25)
      : Math.min(up, fixture + Math.floor((ctx.now - ctx.start) / 1000));
  return sections(ctx, 'network', 'interface').map((s): NetworkInterface => {
    const name = s['.name'];
    const proto = plainProto(opt(s, 'proto')) ?? 'none';
    const device = opt(s, 'device');
    const enabled = !isOff(s) && opt(s, 'auto') !== '0';
    const base: NetworkInterface = {
      interface: name,
      up: enabled,
      pending: false,
      available: true,
      autostart: opt(s, 'auto') !== '0',
      dynamic: false,
      ...(enabled ? { uptime: up } : {}),
      ...(enabled && device ? { l3_device: device.startsWith('@') ? device.slice(1) : device } : {}),
      ...(device ? { device } : {}),
      proto,
      ...(opt(s, 'metric') ? { metric: Number(opt(s, 'metric')) } : { metric: 0 }),
      'ipv4-address': [],
      'ipv6-address': [],
      route: [],
      'dns-server': [],
      data: {},
    };
    if (!enabled) return base;
    if (proto === 'static') base['ipv4-address'] = parseIpv4(s);
    const uplink = name === 'wan' || name === 'wan2' ? UPLINKS[name] : undefined;
    // Free (#425): the tunnel, under the uplink's name.
    if (enabled && opt(s, 'orbo_tunnel') === '1')
      Object.assign(base, {
        proto: opt(ctx.cfg.orbo?.[`provider_${name}`], 'address') ? 'ipip6' : 'map',
        dynamic: true,
        l3_device: `map-${name}`,
      });
    if (proto === 'dhcp' && uplink) {
      base.uptime = wanUp(uplink.uptime);
      base['ipv4-address'] = [{ address: uplink.ip, mask: uplink.mask }];
      base.route = [{ target: '0.0.0.0', mask: 0, nexthop: uplink.gateway, source: `${uplink.ip}/32` }];
      base['dns-server'] = [...uplink.dns];
      base.data = { leasetime: 86400 };
    } else if (proto === 'dhcp' && name === 'satellite') {
      // satellite / access point (#345): the upstream router's lease on the LAN bridge.
      base['ipv4-address'] = [{ address: '192.168.1.57', mask: 24 }];
      base.route = [{ target: '0.0.0.0', mask: 0, nexthop: '192.168.1.1' }];
    } else if (proto === 'dhcp') {
      base.up = false;
      base.pending = true;
      delete base.uptime;
    }
    if (proto === 'dhcpv6' && name === 'wan6') {
      base.uptime = wanUp(UPLINKS.wan.uptime);
      base['ipv6-address'] = [{ address: UPLINKS.wan.ip6, mask: 128 }];
      base['ipv6-prefix'] = [
        {
          ...UPLINKS.wan.ip6prefix,
          assigned: { lan: { address: '2a01:e0a:1f2:7c40::', mask: 64 } },
        },
      ];
      base.route = [{ target: '::', mask: 0, nexthop: 'fe80::1', source: '2a01:e0a:1f2:7c40::/56' }];
      base['dns-server'] = ['2a01:e00::2', '2a01:e00::1'];
    }
    if (name === 'lan' && base['ipv4-address'].length)
      base['ipv6-address'] = [{ address: '2a01:e0a:1f2:7c40::1', mask: 64 }];
    if (name === 'loopback') base['ipv4-address'] = [{ address: '127.0.0.1', mask: 8 }];
    if (name !== 'loopback' && !uplink && proto !== 'dhcpv6') base['dns-search'] = ['home.lan'];
    return base;
  });
}

export function devices(ctx: RuntimeCtx): Record<string, DeviceStatus> {
  const ifaces = wifiIfaces(ctx);
  const online = CLIENTS.map((c) => ({ c, at: placement(ctx, c, ifaces) })).filter((x) => x.at !== null);
  const sum = (pick: (x: (typeof online)[number]) => boolean) => {
    const sel = online.filter(pick);
    return [sel.reduce((a, x) => a + meanUp(x.c), 0), sel.reduce((a, x) => a + meanDown(x.c), 0)] as const;
  };
  const out: Record<string, DeviceStatus> = {};
  const dev = (name: string, d: Omit<DeviceStatus, 'statistics'>, rx: number, tx: number) => {
    out[name] = { ...d, statistics: stats(ctx, name, d.carrier ? rx : 0, d.carrier ? tx : 0) };
  };
  // Uplinks carry everything; the active one (lowest metric) takes it, the other only health checks.
  const [allUp, allDown] = sum(() => true);
  for (const p of PORTS) {
    const carrier = p.speed !== '';
    const base = {
      type: 'Network device',
      up: true,
      carrier,
      present: true,
      ...(carrier ? { speed: p.speed } : {}),
      macaddr: p.device === 'wan' ? routerMac(1) : routerMac(0),
      mtu: 1500,
    };
    if (p.uplink)
      dev(p.device, base, allDown, allUp); // switch mode (#401): towards the main router
    else if (p.role === 'wan') dev(p.device, base, allDown * 1.03, allUp * 1.04);
    else if (p.mean) dev(p.device, base, mbps(p.mean[0]), mbps(p.mean[1]));
    else {
      const [rx, tx] = sum(
        (x) => x.at === 'wired' && x.c.link.kind === 'wired' && x.c.link.device === p.device,
      );
      dev(p.device, base, rx, tx);
    }
  }
  const br = bridgeName(ctx.cfg);
  const bridge = sections(ctx, 'network', 'device').find((s) => opt(s, 'name') === br);
  const [lanRx, lanTx] = sum(() => true);
  dev(
    br,
    {
      type: 'bridge',
      up: true,
      carrier: true,
      present: true,
      macaddr: routerMac(0),
      mtu: 1500,
      'bridge-members': [...list(bridge, 'ports'), ...ifaces.map((i) => i.ifname)],
    },
    lanRx,
    lanTx,
  );
  for (const [vid, net] of [
    ['1', 'lan'],
    ['30', 'iot'],
    ['40', 'guest'],
  ] as const) {
    const [rx, tx] = sum((x) => x.c.network === net);
    dev(
      `${br}.${vid}`,
      { type: 'VLAN', up: true, carrier: true, present: true, macaddr: routerMac(0), mtu: 1500 },
      rx,
      tx,
    );
  }
  for (const i of ifaces) {
    const [rx, tx] = sum((x) => x.at === i);
    dev(
      i.ifname,
      { type: 'Network device', up: true, carrier: true, present: true, macaddr: i.bssid, mtu: 1500 },
      rx,
      tx,
    );
  }
  dev('lo', { type: 'Network device', up: true, carrier: true, present: true, mtu: 65536 }, 900, 900);
  return out;
}

/** Instant download/upload of the active uplink in bit/s, for tests and the demo hooks. */
export function wanRate(ctx: RuntimeCtx): { down: number; up: number } {
  const t = Math.max(0, (ctx.now - Math.max(ctx.bootAt, ctx.start)) / 1000);
  const online = CLIENTS.filter((c) => placement(ctx, c) !== null);
  const down = online.reduce((a, c) => a + meanDown(c), 0) * 1.03;
  const up = online.reduce((a, c) => a + meanUp(c), 0) * 1.04;
  return { down: rateAt(down, t, 'wan:rx', ctx.seed) * 8, up: rateAt(up, t, 'wan:tx', ctx.seed) * 8 };
}

/* ── hosts ────────────────────────────────────────────────────────────── */

function parseLeasetime(v: string | undefined): number {
  const m = /^(\d+)([smhdw]?)$/.exec(v ?? '12h');
  if (!m) return 43_200;
  const mult = { '': 1, s: 1, m: 60, h: 3600, d: 86_400, w: 604_800 }[m[2] as '' | 's'] ?? 1;
  return Number(m[1]) * mult;
}

export function leases(ctx: RuntimeCtx): { dhcp_leases: DhcpLease[]; dhcp6_leases: DhcpLease[] } {
  const now = Math.floor(ctx.now / 1000);
  const pools = sections(ctx, 'dhcp', 'dhcp');
  const hosts = sections(ctx, 'dhcp', 'host');
  const ifaces = wifiIfaces(ctx);
  const dhcp_leases: DhcpLease[] = [];
  const dhcp6_leases: DhcpLease[] = [];
  for (const c of CLIENTS) {
    if (placement(ctx, c, ifaces) === null) continue;
    const pool = pools.find((p) => opt(p, 'interface') === c.network);
    const L = parseLeasetime(opt(pool, 'leasetime'));
    const host = hosts.find((h) => list(h, 'mac').some((m) => m.toUpperCase() === c.mac));
    const ip = opt(host, 'ip') ?? c.ip;
    dhcp_leases.push({
      expires: L - ((now + hash(c.mac, ctx.seed)) % L),
      hostname: c.hostname,
      macaddr: c.mac,
      ipaddr: ip,
    });
    if (c.network === 'lan' && /Apple|Google/.test(c.vendor)) {
      const suffix = (0x100 + (hash(c.mac) % 0xe00)).toString(16);
      dhcp6_leases.push({
        expires: 3600 - ((now + hash(c.mac, ctx.seed + 1)) % 3600),
        hostname: c.hostname,
        macaddr: c.mac,
        ip6addr: `2a01:e0a:1f2:7c40::${suffix}`,
        duid: '00030001' + c.mac.replace(/:/g, '').toLowerCase(),
      });
    }
  }
  return { dhcp_leases, dhcp6_leases };
}

export function hints(ctx: RuntimeCtx): HostHints {
  const out: HostHints = {};
  const v6 = leases(ctx).dhcp6_leases;
  for (const c of CLIENTS) {
    const ip6 = v6.filter((l) => l.macaddr === c.mac).map((l) => l.ip6addr!);
    out[c.mac] = { name: c.hostname, ipaddrs: [c.ip], ...(ip6.length ? { ip6addrs: ip6 } : {}) };
  }
  return out;
}

/* ── system ───────────────────────────────────────────────────────────── */

/** Europe/Paris offset in seconds at `ms` (EU rule: last Sunday of March to last Sunday of October). */
export function parisOffset(ms: number): number {
  const y = new Date(ms).getUTCFullYear();
  const lastSunday = (month: number) => {
    const d = new Date(Date.UTC(y, month + 1, 0, 1));
    return d.getTime() - d.getUTCDay() * 86_400_000;
  };
  return ms >= lastSunday(2) && ms < lastSunday(9) ? 7200 : 3600;
}

export function board(ctx: RuntimeCtx): BoardInfo {
  const sys = sections(ctx, 'system', 'system')[0];
  return { ...BOARD, hostname: opt(sys, 'hostname') ?? 'OpenWrt', release: { ...BOARD.release } };
}

/** temperature (#365): the demo router's sensors. */
export function temperatures(ctx: RuntimeCtx): TemperatureSensor[] {
  const b = Math.floor(ctx.now / 10_000);
  const c = (base: number, k: string) => Math.round((base + noise(k, ctx.seed, b) * 2) * 10) / 10;
  return [
    { id: 'thermal_zone0', name: 'cpu-thermal', kind: 'cpu', c: c(51, 't-cpu'), crit: 110, level: 'ok' },
    { id: 'hwmon1.temp1', name: 'ath11k_hwmon', kind: 'wifi', c: c(57, 't-wifi'), level: 'ok' },
  ];
}

export function systemInfo(ctx: RuntimeCtx): SystemInfo {
  const b = Math.floor(ctx.now / 5000);
  const load = (base: number, k: string) => Math.round((base + noise(k, ctx.seed, b) * 0.08) * 65536);
  const jitter = Math.round((noise('mem', ctx.seed, b) - 0.5) * 6 * 1024 * 1024);
  const free = MEMORY.total - MEMORY.used - MEMORY.buffered - MEMORY.cached + jitter;
  const kb = (n: number) => Math.round(n / 1024);
  return {
    localtime: Math.floor(ctx.now / 1000) + parisOffset(ctx.now),
    uptime: uptime(ctx),
    load: [load(0.18, 'l1'), load(0.21, 'l5'), load(0.19, 'l15')],
    memory: {
      total: MEMORY.total,
      free,
      shared: MEMORY.shared,
      buffered: MEMORY.buffered,
      available: free + MEMORY.cached + MEMORY.buffered,
      cached: MEMORY.cached,
    },
    root: {
      total: kb(ROOT.total),
      free: kb(ROOT.total - ROOT.used),
      used: kb(ROOT.used),
      avail: kb(ROOT.total - ROOT.used),
    },
    tmp: {
      total: kb(TMP.total),
      free: kb(TMP.total - TMP.used),
      used: kb(TMP.used),
      avail: kb(TMP.total - TMP.used),
    },
    swap: { total: 0, free: 0 },
  };
}
