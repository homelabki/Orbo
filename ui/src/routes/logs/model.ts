// Logs & events (#62): pure helpers. Events are grouped by local day and filtered by kind; the
// system log is kept in a bounded buffer (10 000 lines) that merges each poll by logd id.
import type { EventType, LogEntry, RouterEvent } from '$api';
import type { IconName } from '$lib/icons';

/* ── events ──────────────────────────────────────────────────────────── */

export type Chip = 'all' | 'internet' | 'devices' | 'security' | 'system';
export const CHIPS: Chip[] = ['all', 'internet', 'devices', 'security', 'system'];

const KIND: Record<EventType, Exclude<Chip, 'all'>> = {
  interface: 'internet',
  'wan-failover': 'internet',
  dhcp: 'devices',
  device: 'devices',
  'firewall-block': 'security',
  apply: 'system',
  update: 'system',
  system: 'system',
};

export const kindOf = (e: RouterEvent) => KIND[e.type] ?? 'system';
export const matches = (e: RouterEvent, chip: Chip) => chip === 'all' || kindOf(e) === chip;

const ICON: Record<EventType, IconName> = {
  interface: 'internet',
  'wan-failover': 'internet',
  dhcp: 'clients',
  device: 'lan',
  'firewall-block': 'firewall',
  apply: 'check',
  update: 'refresh',
  system: 'settings',
};

export function iconOf(e: RouterEvent): IconName {
  if (e.key.startsWith('events.speedtest')) return 'qos';
  if (e.key.startsWith('events.parental')) return 'parental';
  if (e.key === 'events.system.backup') return 'backup';
  return ICON[e.type] ?? 'info';
}

export type Tone = 'success' | 'warning' | 'danger' | 'info' | 'neutral';

export function toneOf(e: RouterEvent): Tone {
  if (e.type === 'firewall-block') return 'danger';
  if (e.severity === 'error') return 'danger';
  if (e.severity === 'warning') return 'warning';
  if (e.severity === 'success') return 'success';
  return e.type === 'dhcp' || e.type === 'system' ? 'neutral' : 'info';
}

/** The badge's i18n key: what happened, in one word. */
export function badgeOf(e: RouterEvent): string {
  // Apply events come as `<key>`, `<key>.one` (one change) or `<key>.labels` (what changed).
  const k = e.key.replace(/^(events\.apply\.[a-z-]+)\.(one|labels)$/, '$1');
  if (k === 'events.apply.kept') return 'logs.badge.kept';
  if (k === 'events.apply.reverted') return 'logs.badge.undone';
  if (k === 'events.apply.rolled-back') return 'logs.badge.rolledBack';
  if (k === 'events.apply.failed') return 'logs.badge.failed';
  if (k === 'events.apply.started') return 'logs.badge.applying';
  if (k === 'events.wan.offline') return 'logs.badge.failover';
  if (k === 'events.wan.online' || k === 'events.iface.up') return 'logs.badge.online';
  if (k === 'events.iface.down' || k === 'events.iface.failed' || k === 'events.wan.lost')
    return 'logs.badge.offline';
  if (e.type === 'firewall-block') return 'logs.badge.blocked';
  if (e.type === 'update') return 'logs.badge.update';
  if (e.type === 'dhcp' || e.type === 'device') return 'logs.badge.devices';
  return 'logs.badge.system';
}

export interface Day {
  /** Local midnight, ms. */
  start: number;
  events: RouterEvent[];
}

const midnight = (ms: number) => {
  const d = new Date(ms);
  return new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
};

/** Newest first, one group per local day. */
export function byDay(events: RouterEvent[]): Day[] {
  const out: Day[] = [];
  for (const e of [...events].sort((a, b) => b.ts - a.ts)) {
    const start = midnight(e.ts * 1000);
    const last = out.at(-1);
    if (last?.start === start) last.events.push(e);
    else out.push({ start, events: [e] });
  }
  return out;
}

/** 0 today, 1 yesterday, … (local days). */
export const daysAgo = (start: number, now: number) => Math.round((midnight(now) - start) / 86_400_000);

/* ── system log ──────────────────────────────────────────────────────── */

export const LEVELS = ['emerg', 'alert', 'crit', 'err', 'warn', 'notice', 'info', 'debug'] as const;
const FACILITIES = [
  'kern',
  'user',
  'mail',
  'daemon',
  'auth',
  'syslog',
  'lpr',
  'news',
  'uucp',
  'cron',
  'authpriv',
  'ftp',
  'ntp',
  'security',
  'console',
  'cron',
];

export type LevelFilter = 'all' | 'err' | 'warn' | 'info';

export interface LogLine {
  id: number;
  time: number;
  level: number;
  /** `daemon.info` */
  tag: string;
  /** Program before the first colon: `dnsmasq`, `hostapd`, `kernel`. */
  service: string;
  msg: string;
}

export function toLine(e: LogEntry): LogLine {
  const level = e.priority & 7;
  const fac = e.priority >> 3;
  const facility = fac < 16 ? FACILITIES[fac]! : `local${fac - 16}`;
  const svc = /^([A-Za-z0-9_.-]+)(?:\[\d+\])?:/.exec(e.msg)?.[1] ?? '';
  return { id: e.id, time: e.time, level, tag: `${facility}.${LEVELS[level]}`, service: svc, msg: e.msg };
}

/** Level filter: errors and worse, warnings and worse, or notices/info and worse. */
export function levelOk(l: LogLine, f: LevelFilter): boolean {
  if (f === 'all') return true;
  return l.level <= (f === 'err' ? 3 : f === 'warn' ? 4 : 6);
}

export function filterLines(lines: LogLine[], text: string, level: LevelFilter, service: string): LogLine[] {
  const q = text.trim().toLowerCase();
  return lines.filter(
    (l) =>
      levelOk(l, level) &&
      (service === 'all' || l.service === service) &&
      (!q || l.msg.toLowerCase().includes(q) || l.tag.includes(q)),
  );
}

/** The most frequent services, for the service picker. */
export function services(lines: LogLine[], max = 12): string[] {
  const n = new Map<string, number>();
  for (const l of lines) if (l.service) n.set(l.service, (n.get(l.service) ?? 0) + 1);
  return [...n.entries()]
    .sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))
    .slice(0, max)
    .map(([s]) => s)
    .sort();
}

export const MAX_LINES = 10_000;

/**
 * Merges a `log read` reply into `buf` (oldest first): lines with a higher id are appended, at
 * most MAX_LINES are kept. An id that went backwards means logd restarted: the reply replaces it.
 */
export function merge(buf: LogLine[], reply: LogEntry[], max = MAX_LINES): LogLine[] {
  if (!reply.length) return buf;
  const last = buf.at(-1)?.id ?? -1;
  let out: LogLine[];
  if (!buf.length || reply.at(-1)!.id < last) {
    out = reply.map(toLine);
  } else {
    const fresh = reply.filter((e) => e.id > last);
    if (!fresh.length) return buf;
    out = buf.concat(fresh.map(toLine));
  }
  return out.length > max ? out.slice(out.length - max) : out;
}

/** "Sun Nov 22 13:40:02 2026", like logread. */
export function stamp(ms: number): string {
  const d = new Date(ms);
  const p = (n: number) => String(n).padStart(2, '0');
  const day = d.toLocaleDateString('en-US', { weekday: 'short' });
  const mon = d.toLocaleDateString('en-US', { month: 'short' });
  return `${day} ${mon} ${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())} ${d.getFullYear()}`;
}

export const asText = (lines: LogLine[]) =>
  lines.map((l) => `${stamp(l.time)} ${l.tag} ${l.msg}`).join('\n') + '\n';

/** Which rows of a fixed-height list are on screen (plus `over` rows either side). */
export function windowOf(count: number, scrollTop: number, height: number, row: number, over = 10) {
  const from = Math.max(0, Math.floor(scrollTop / row) - over);
  const to = Math.min(count, Math.ceil((scrollTop + height) / row) + over);
  return { from, to };
}
