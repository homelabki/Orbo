// Client list (#38): rows for the table and the phone cards, built from `clients.list`, the traffic
// counters and the ports. Filtering, sorting, speeds and CSV export. Pure, no Svelte.
import type { Client, PortInfo, TrafficClient, TrafficSummary, WifiBand } from '$api';
import { t } from '$i18n';
import type { Role } from '$lib/components/RoleTag.svelte';
import type { IconName } from '$lib/icons';

export type ClientNetwork = 'lan' | 'guest' | 'iot' | 'other';
export type Filter = 'all' | 'wifi' | 'wired' | 'lan' | 'guest' | 'iot' | 'blocked';
export const FILTERS: Filter[] = ['all', 'wifi', 'wired', 'lan', 'guest', 'iot', 'blocked'];

export type SortKey = 'name' | 'ip' | 'network' | 'connection' | 'signal' | 'speed' | 'usage';
export type SortDir = 'asc' | 'desc';
/** Columns that can be hidden from the Columns menu (Name always shows). */
export type ColumnKey = 'ip' | 'mac' | 'network' | 'connection' | 'signal' | 'speed' | 'usage';
export const COLUMNS: ColumnKey[] = ['ip', 'mac', 'network', 'connection', 'signal', 'speed', 'usage'];

/** A device counts as new for a week after it was first seen. */
export const NEW_FOR = 7 * 86_400;

/** Signal quality from dBm: good above −60, fair to −70, weak below (the board's legend). */
export type SignalLevel = 'good' | 'fair' | 'weak';
export function signalLevel(dbm: number): SignalLevel {
  return dbm > -60 ? 'good' : dbm >= -70 ? 'fair' : 'weak';
}
/** Bars out of four. */
export function signalBars(dbm: number): number {
  return dbm >= -55 ? 4 : dbm >= -60 ? 3 : dbm >= -70 ? 2 : 1;
}

export interface Speed {
  /** bit/s from the device's point of view. */
  down: number;
  up: number;
}

export interface Row {
  mac: string;
  name: string;
  vendor?: string;
  ip?: string;
  network: ClientNetwork;
  /** Netifd name for networks other than the three known ones. */
  networkName?: string;
  online: boolean;
  wifi: boolean;
  wired: boolean;
  band?: WifiBand;
  /** "5 GHz · Home", "Port 3 · 2.5 Gbps", "Offline". */
  connection: string;
  signal?: number;
  speed?: Speed;
  /** Bytes in the last 24 hours, down + up; undefined without per-client counters. */
  usage?: number;
  blocked: boolean;
  isNew: boolean;
  icon: IconName;
  firstSeen?: number;
}

export function networkOf(c: Pick<Client, 'network'>): ClientNetwork {
  return c.network === 'lan' || c.network === 'guest' || c.network === 'iot' ? c.network : 'other';
}

export const networkRole = (n: ClientNetwork): Role => (n === 'other' ? 'off' : n);
export const networkLabel = (r: Pick<Row, 'network' | 'networkName'>) =>
  r.network === 'other' ? (r.networkName ?? t('clients.network.other')) : t(`clients.network.${r.network}`);

export const bandLabel = (b: WifiBand) => t(`clients.band.${b}`);

/** "2.5 Gbps" / "1 Gbps" / "100 Mbps" from Mbit/s. */
export function linkSpeed(mbps: number): string {
  return mbps >= 1000 ? t('clients.gbps', { n: mbps / 1000 }) : t('clients.mbps', { n: mbps });
}

export function connectionLabel(c: Client, ports: PortInfo[] = []): string {
  if (!c.online) return c.blocked ? t('clients.conn.offlineBlocked') : t('clients.conn.offline');
  const k = c.connection;
  if (k.type === 'wifi') {
    const band = k.band ? bandLabel(k.band) : t('clients.conn.wifi');
    return k.ssid ? t('clients.conn.wifiOn', { band, ssid: k.ssid }) : band;
  }
  if (k.type === 'wired') {
    const p = ports.find((x) => x.device === k.device);
    const port = p ? t('clients.conn.port', { label: p.label }) : k.device;
    return p?.speed ? t('clients.conn.portSpeed', { port, speed: linkSpeed(p.speed) }) : port;
  }
  return t('clients.conn.online');
}

function iconOf(c: Client, wired: boolean): IconName {
  const n = networkOf(c);
  if (n === 'guest') return 'guest';
  if (n === 'iot') return 'smart-home';
  return wired ? 'lan' : 'clients';
}

export function buildRows(
  clients: Client[],
  opts: { ports?: PortInfo[]; traffic?: TrafficSummary; speeds?: Map<string, Speed>; now: number },
): Row[] {
  const usage = new Map<string, number>();
  for (const x of opts.traffic?.clients ?? []) {
    const key = x.mac ?? x.id;
    usage.set(key.toUpperCase(), x.day.down + x.day.up);
  }
  const perClient = !!opts.traffic && opts.traffic.source !== 'none';
  return clients.map((c) => {
    const wifi = c.online && c.connection.type === 'wifi';
    const wired = c.online && c.connection.type === 'wired';
    const n = networkOf(c);
    const fromTraffic = usage.get(c.mac) ?? (c.ipv4 ? usage.get(c.ipv4) : undefined);
    return {
      mac: c.mac,
      name: c.name,
      ...(c.vendor ? { vendor: c.vendor } : {}),
      ...(c.ipv4 ? { ip: c.ipv4 } : {}),
      network: n,
      ...(n === 'other' && c.network ? { networkName: c.network } : {}),
      online: c.online,
      wifi,
      wired,
      ...(wifi && c.connection.type === 'wifi' && c.connection.band ? { band: c.connection.band } : {}),
      connection: connectionLabel(c, opts.ports),
      ...(wifi && c.connection.type === 'wifi' && c.connection.signal !== undefined
        ? { signal: c.connection.signal }
        : {}),
      ...(c.online && opts.speeds?.get(c.mac) ? { speed: opts.speeds.get(c.mac)! } : {}),
      ...(perClient ? { usage: fromTraffic ?? 0 } : {}),
      blocked: c.blocked,
      isNew: c.first_seen !== undefined && opts.now - c.first_seen < NEW_FOR && opts.now >= c.first_seen,
      icon: iconOf(c, wired),
      ...(c.first_seen !== undefined ? { firstSeen: c.first_seen } : {}),
    };
  });
}

export function matches(r: Row, f: Filter): boolean {
  switch (f) {
    case 'all':
      return true;
    case 'wifi':
      return r.wifi;
    case 'wired':
      return r.wired;
    case 'blocked':
      return r.blocked;
    default:
      return r.network === f;
  }
}

export function counts(rows: Row[]): Record<Filter, number> {
  const out = Object.fromEntries(FILTERS.map((f) => [f, 0])) as Record<Filter, number>;
  for (const r of rows) for (const f of FILTERS) if (matches(r, f)) out[f]++;
  return out;
}

/** Text search over name, vendor, IP and MAC (any spelling: "3c22fb", "3c-22"). */
export function search(r: Row, q: string): boolean {
  const s = q.trim().toLowerCase();
  if (!s) return true;
  const hex = s.replace(/[:.-]/g, '');
  return (
    r.name.toLowerCase().includes(s) ||
    !!r.vendor?.toLowerCase().includes(s) ||
    !!r.ip?.includes(s) ||
    r.mac.toLowerCase().includes(s) ||
    (/^[0-9a-f]{2,}$/.test(hex) && r.mac.replace(/:/g, '').toLowerCase().includes(hex))
  );
}

const ipNum = (ip?: string) =>
  ip && /^\d+\.\d+\.\d+\.\d+$/.test(ip) ? ip.split('.').reduce((n, p) => n * 256 + Number(p), 0) : -1;

const collator = new Intl.Collator(undefined, { sensitivity: 'base', numeric: true });

function value(r: Row, k: SortKey): number | string {
  switch (k) {
    case 'name':
      return r.name;
    case 'ip':
      return ipNum(r.ip);
    case 'network':
      return networkLabel(r);
    case 'connection':
      return r.connection;
    case 'signal':
      return r.signal ?? (r.wired ? 1 : -1000);
    case 'speed':
      return r.speed ? r.speed.down + r.speed.up : -1;
    case 'usage':
      return r.usage ?? -1;
  }
}

/** Sorted copy. Offline devices always go last; ties fall back to the name. */
export function sortRows(rows: Row[], key: SortKey, dir: SortDir): Row[] {
  const sign = dir === 'asc' ? 1 : -1;
  return [...rows].sort((a, b) => {
    if (a.online !== b.online) return a.online ? -1 : 1;
    const x = value(a, key),
      y = value(b, key);
    const c = typeof x === 'string' ? collator.compare(x, y as string) : x - (y as number);
    return c !== 0 ? c * sign : collator.compare(a.name, b.name) || (a.mac < b.mac ? -1 : 1);
  });
}

/** Default direction when a column is first clicked: numbers biggest first, text A to Z. */
export const firstDir = (k: SortKey): SortDir =>
  k === 'signal' || k === 'speed' || k === 'usage' ? 'desc' : 'asc';

/** "18.4 GB", "980 MB", "12 KB", "0 B" (decimal units, like the Traffic screen). */
export function formatBytes(n: number): string {
  if (n < 1000) return t('clients.bytes.b', { n: Math.round(n) });
  const units = ['kb', 'mb', 'gb', 'tb'] as const;
  let v = n / 1000;
  let i = 0;
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000;
    i++;
  }
  // Gigabytes keep one decimal ("18.4 GB"), smaller units do not ("980 MB").
  const shown = i >= 2 && v < 100 ? v.toFixed(1) : String(Math.round(v));
  return t(`clients.bytes.${units[i]}`, { n: shown });
}

/** "38.4" Mbit/s, one decimal. */
export const mbps = (bits: number) => (bits / 1e6).toFixed(1);

// ── speeds ─────────────────────────────────────────────────────────────────

/** One counter sample per device. Wi-Fi station counters move every poll; traffic counters once a minute. */
interface Sample {
  at: number;
  down: number;
  up: number;
}

/**
 * Speed now, from two counter readings. Wi-Fi devices use the station's byte counters (rx at the access
 * point is the device's upload); others use the router's per-client `rate` (its last once-a-minute
 * sample), else the per-client traffic counters, so their speed is the average over the last minute
 * that moved. A counter that went
 * backwards (station reconnected, 24-hour window moved on) starts over.
 */
export class SpeedMeter {
  #wifi = new Map<string, Sample>();
  #traffic = new Map<string, { last: Sample; prev?: Sample }>();
  #out = new Map<string, Speed>();
  #list: Client[] | undefined;

  /** `now` in seconds. Returns the speeds by MAC. */
  update(clients: Client[], traffic: TrafficSummary | undefined, now: number): Map<string, Speed> {
    const tclients = new Map<string, TrafficClient>();
    for (const x of traffic?.clients ?? []) tclients.set((x.mac ?? x.id).toUpperCase(), x);
    const tnow = traffic?.now ?? now;
    const out = new Map<string, Speed>();
    const same = clients === this.#list;
    this.#list = clients;
    for (const c of clients) {
      if (!c.online) continue;
      const k = c.connection;
      if (k.type === 'wifi' && k.rx_bytes !== undefined && k.tx_bytes !== undefined) {
        // The same list again (only the traffic counters were reloaded): keep the last speed.
        if (same) {
          const last = this.#out.get(c.mac);
          if (last) out.set(c.mac, last);
        } else {
          const s = { at: now, down: k.tx_bytes, up: k.rx_bytes };
          const p = this.#wifi.get(c.mac);
          this.#wifi.set(c.mac, s);
          if (p && s.at > p.at && s.down >= p.down && s.up >= p.up) out.set(c.mac, rate(p, s));
        }
        continue;
      }
      const x = tclients.get(c.mac) ?? (c.ipv4 ? tclients.get(c.ipv4) : undefined);
      if (!x) continue;
      // The router's speed over its last sample (#316).
      if (x.rate) {
        out.set(c.mac, { down: x.rate.down * 8, up: x.rate.up * 8 });
        continue;
      }
      // Older routers: the 30-day sum, which only drops once an hour. Not the 24-hour one: a sliding
      // window loses old traffic as new comes in, so it went "backwards" all the time and a busy
      // device never had a speed (#316).
      const d = x.month;
      const s = { at: tnow, down: d.down, up: d.up };
      const h = this.#traffic.get(c.mac);
      if (!h) {
        this.#traffic.set(c.mac, { last: s });
        continue;
      }
      if (s.down !== h.last.down || s.up !== h.last.up) {
        if (s.down < h.last.down || s.up < h.last.up) this.#traffic.set(c.mac, { last: s });
        else this.#traffic.set(c.mac, { last: s, prev: h.last });
      }
      const cur = this.#traffic.get(c.mac)!;
      // Nothing moved for two minutes: idle.
      if (cur.prev && tnow - cur.last.at <= 120 && cur.last.at > cur.prev.at)
        out.set(c.mac, rate(cur.prev, cur.last));
      else if (cur.prev || tnow - cur.last.at > 120) out.set(c.mac, { down: 0, up: 0 });
    }
    this.#out = out;
    return out;
  }
}

function rate(a: Sample, b: Sample): Speed {
  const dt = b.at - a.at;
  return { down: ((b.down - a.down) * 8) / dt, up: ((b.up - a.up) * 8) / dt };
}

// ── CSV ────────────────────────────────────────────────────────────────────

const cell = (v: string | number | undefined) => {
  const s = v === undefined ? '' : String(v);
  // Quote anything with a separator, quote or newline; neutralise spreadsheet formulas.
  const safe = /^[=+\-@\t\r]/.test(s) && !/^-?\d/.test(s) ? `'${s}` : s;
  return /[",\n\r]/.test(safe) ? `"${safe.replace(/"/g, '""')}"` : safe;
};

/** CSV of the given rows (what is on screen: filtered and sorted), raw numbers for spreadsheets. */
export function toCsv(rows: Row[]): string {
  const head = [
    'name',
    'vendor',
    'ip',
    'mac',
    'network',
    'connection',
    'signal_dbm',
    'down_mbps',
    'up_mbps',
    'usage_24h_bytes',
    'online',
    'blocked',
    'new',
  ].map((k) => t(`clients.csv.${k}`));
  const lines = rows.map((r) =>
    [
      r.name,
      r.vendor,
      r.ip,
      r.mac,
      networkLabel(r),
      r.connection,
      r.signal,
      r.speed ? mbps(r.speed.down) : undefined,
      r.speed ? mbps(r.speed.up) : undefined,
      r.usage,
      r.online ? 'yes' : 'no',
      r.blocked ? 'yes' : 'no',
      r.isNew ? 'yes' : 'no',
    ]
      .map(cell)
      .join(','),
  );
  return [head.map(cell).join(','), ...lines].join('\r\n') + '\r\n';
}

// ── view state (sorting, filter, search, columns), kept for the browser session ─

export interface View {
  sort: SortKey;
  dir: SortDir;
  filter: Filter;
  q: string;
  hidden: ColumnKey[];
}

export const DEFAULT_VIEW: View = { sort: 'usage', dir: 'desc', filter: 'all', q: '', hidden: [] };
const KEY = 'orbo.clients.view';
const SORTS: SortKey[] = ['name', 'ip', 'network', 'connection', 'signal', 'speed', 'usage'];

export function loadView(store: Pick<Storage, 'getItem'> | undefined = safeSession()): View {
  try {
    const v = JSON.parse(store?.getItem(KEY) ?? 'null') as Partial<View> | null;
    if (!v || typeof v !== 'object') return { ...DEFAULT_VIEW };
    return {
      sort: SORTS.includes(v.sort as SortKey) ? (v.sort as SortKey) : DEFAULT_VIEW.sort,
      dir: v.dir === 'asc' || v.dir === 'desc' ? v.dir : DEFAULT_VIEW.dir,
      filter: FILTERS.includes(v.filter as Filter) ? (v.filter as Filter) : 'all',
      q: typeof v.q === 'string' ? v.q.slice(0, 100) : '',
      hidden: Array.isArray(v.hidden) ? v.hidden.filter((c) => COLUMNS.includes(c)) : [],
    };
  } catch {
    return { ...DEFAULT_VIEW };
  }
}

export function saveView(v: View, store: Pick<Storage, 'setItem'> | undefined = safeSession()): void {
  try {
    store?.setItem(KEY, JSON.stringify(v));
  } catch {
    // Private mode or storage full: the view just is not remembered.
  }
}

function safeSession(): Storage | undefined {
  try {
    return typeof sessionStorage === 'undefined' ? undefined : sessionStorage;
  } catch {
    return undefined;
  }
}
