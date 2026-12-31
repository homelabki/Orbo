// Traffic screen (#59): pure helpers. Totals come from one `orbo.traffic summary`, so every view adds
// up: the networks plus "router itself" make the WAN total, devices belong to the network whose
// subnet holds their address.
import { clockTime } from '$lib/apply/format';
import { dayMonth } from '$lib/dates';
import type { HostHints, NetworkInterface, TrafficBytes, TrafficClient, TrafficSummary } from '$api';
import { t } from '$i18n';

export type Range = 'day' | 'month';
/** LAN-side networks the board names; anything else keeps its interface name. */
export const NETWORKS = ['lan', 'guest', 'iot'] as const;

const KB = 1e3;
const MB = 1e6;
const GB = 1e9;
const TB = 1e12;

/** Decimal units, like the boards: "58.2 GB", "300 MB", "1.41 TB". */
export function bytes(n: number): string {
  const v = Math.max(0, n);
  // Three significant digits without trailing zeros: 58.2, 6.1, 1.41, 300.
  const fmt = (x: number) => String(x >= 100 ? Math.round(x) : Number(x.toPrecision(3)));
  if (v >= TB) return t('unit.tb', { n: fmt(v / TB) });
  if (v >= GB) return t('unit.gb', { n: fmt(v / GB) });
  if (v >= MB) return t('unit.mb', { n: String(Math.round(v / MB)) });
  if (v >= KB) return t('unit.kb', { n: String(Math.round(v / KB)) });
  return t('unit.b', { n: String(Math.round(v)) });
}

export const sum = (b: TrafficBytes) => b.down + b.up;

/** Share of `part` in `whole`, 0–100, rounded. */
export const pct = (part: number, whole: number) => (whole > 0 ? Math.round((part / whole) * 100) : 0);

export function networkLabel(name: string): string {
  if (name === 'orbo_tv') return t('setup.ports.net.tv'); // TV box port (#425)
  return (NETWORKS as readonly string[]).includes(name) ? t(`traffic.net.${name}`) : name;
}

/** RoleTag role for a network. */
export const networkRole = (name: string) =>
  (NETWORKS as readonly string[]).includes(name) ? (name as 'lan' | 'guest' | 'iot') : 'off';

export interface NetRow {
  id: string;
  label: string;
  role: 'lan' | 'guest' | 'iot' | 'off';
  bytes: TrafficBytes;
  devices?: number;
  /** "Router itself": the WAN total minus every LAN-side network. */
  router?: boolean;
}

/** One row per LAN-side network with traffic or devices, then "router itself"; they sum to the WAN total. */
export function byNetwork(s: TrafficSummary, range: Range, devices: Record<string, number>): NetRow[] {
  const total = s[range];
  const lans = s.interfaces
    .filter((i) => i.role === 'lan')
    .sort((a, b) => order(a.name) - order(b.name) || a.name.localeCompare(b.name));
  const rows: NetRow[] = lans.map((i) => ({
    id: i.name,
    label: networkLabel(i.name),
    role: networkRole(i.name),
    bytes: i[range],
    devices: devices[i.name] ?? 0,
  }));
  const down = Math.max(0, total.down - rows.reduce((a, r) => a + r.bytes.down, 0));
  const up = Math.max(0, total.up - rows.reduce((a, r) => a + r.bytes.up, 0));
  rows.push({
    id: '_router',
    label: t('traffic.net.router'),
    role: 'off',
    bytes: { down, up },
    router: true,
  });
  return rows;
}

function order(name: string): number {
  const i = (NETWORKS as readonly string[]).indexOf(name);
  return i < 0 ? 99 : i;
}

function ipToInt(ip: string): number | null {
  const p = ip.split('.').map(Number);
  if (p.length !== 4 || p.some((x) => !Number.isInteger(x) || x < 0 || x > 255)) return null;
  return ((p[0]! << 24) | (p[1]! << 16) | (p[2]! << 8) | p[3]!) >>> 0;
}

/** The LAN-side interface whose IPv4 subnet holds `ip`, or undefined. */
export function networkOf(ip: string | undefined, ifaces: NetworkInterface[]): string | undefined {
  const a = ip ? ipToInt(ip) : null;
  if (a === null) return undefined;
  for (const i of ifaces) {
    if (i.interface.startsWith('wan') || i.interface === 'loopback') continue;
    for (const addr of i['ipv4-address'] ?? []) {
      const b = ipToInt(addr.address);
      if (b === null) continue;
      const mask = addr.mask === 0 ? 0 : (~0 << (32 - addr.mask)) >>> 0;
      if ((a & mask) === (b & mask)) return i.interface;
    }
  }
  return undefined;
}

export interface DeviceRow {
  id: string;
  name: string;
  ip?: string;
  network?: string;
  bytes: TrafficBytes;
  total: number;
  /** Share of the busiest device, 0–100. */
  share: number;
}

export function deviceName(c: TrafficClient, hints: HostHints | undefined): string {
  const h = c.mac ? (hints?.[c.mac] ?? hints?.[c.mac.toLowerCase()]) : undefined;
  return h?.name || c.ip || c.mac || c.id;
}

/** Busiest devices for the range, optionally on one network. */
export function topDevices(
  s: TrafficSummary,
  range: Range,
  hints: HostHints | undefined,
  ifaces: NetworkInterface[],
  network: string,
  limit = 10,
): DeviceRow[] {
  const rows = s.clients
    .map((c) => ({
      id: c.id,
      name: deviceName(c, hints),
      ip: c.ip ?? c.ip6,
      network: networkOf(c.ip, ifaces),
      bytes: c[range],
      total: sum(c[range]),
      share: 0,
    }))
    .filter((r) => r.total > 0 && (network === 'all' || r.network === network))
    .sort((a, b) => b.total - a.total)
    .slice(0, limit);
  const top = rows[0]?.total ?? 0;
  for (const r of rows) r.share = pct(r.total, top);
  return rows;
}

/** Devices with traffic per network, for "15 devices" under each network. */
export function devicesPerNetwork(
  s: TrafficSummary,
  range: Range,
  ifaces: NetworkInterface[],
): Record<string, number> {
  const out: Record<string, number> = {};
  for (const c of s.clients) {
    if (sum(c[range]) <= 0) continue;
    const n = networkOf(c.ip, ifaces);
    if (n) out[n] = (out[n] ?? 0) + 1;
  }
  return out;
}

/** The headline: "58.2 GB used in the last 24 hours, most of it at home". */
export function headline(s: TrafficSummary, range: Range, rows: NetRow[]): string {
  const total = sum(s[range]);
  const when = t(range === 'day' ? 'traffic.head.day' : 'traffic.head.month', { total: bytes(total) });
  if (total <= 0) return t('traffic.head.none');
  const top = rows.filter((r) => !r.router).sort((a, b) => sum(b.bytes) - sum(a.bytes))[0];
  if (top && sum(top.bytes) / total > 0.5) {
    const known = (NETWORKS as readonly string[]).includes(top.id);
    return t('traffic.head.most', { when, where: known ? t(`traffic.where.${top.id}`) : top.label });
  }
  return when;
}

/** Hourly or daily labels for a series starting at `start` with `n` buckets of `step` seconds. */
export function axisLabels(start: number, step: number, n: number, ticks = 7): string[] {
  if (n <= 1) return [];
  const out: string[] = [];
  for (let k = 0; k < ticks; k++) {
    const i = Math.round((k * (n - 1)) / (ticks - 1));
    const d = new Date((start + i * step) * 1000);
    out.push(
      k === ticks - 1
        ? t(step >= 86400 ? 'traffic.axis.today' : 'traffic.axis.now')
        : step >= 86400
          ? dayMonth(d.getTime() / 1000)
          : clockTime(d.getTime() / 1000),
    );
  }
  return out;
}
