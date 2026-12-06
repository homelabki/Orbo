// events (#63): the demo's event log, mirroring router/lib/orbo/events.uc (filters, ordering, summary)
// and router/ucode/orbo-events.uc (validation errors). Seeded with the day on the Logs board (relative
// to when the demo started, so "today" is always today), plus live safe-apply events.
import type { ApiError } from '../api/errors';
import type {
  ApplyStatus,
  EventFilter,
  EventList,
  EventSeverity,
  EventSummary,
  EventType,
  RouterEvent,
} from '../api/types';
import type { ApplyMachine } from './apply';
import { CLIENTS } from './fixtures';
import { changesOf } from './uci';

export const EVENT_TYPES: EventType[] = [
  'dhcp',
  'wan-failover',
  'firewall-block',
  'apply',
  'update',
  'interface',
  'device',
  'system',
];
export const DEFAULT_LIMIT = 100;
export const MAX_LIMIT = 500;
/** Default `summary` window, seconds. */
export const SUMMARY_WINDOW = 86400;
const MAX_ALERTS = 3;
/** Live events kept in the demo state (the router keeps 2 × 32 KiB). */
export const MAX_LIVE = 200;

const MAC = /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/;

const client = (name: string) => {
  const c = CLIENTS.find((x) => x.name === name);
  if (!c) throw new Error(`demo client ${name}`);
  return c;
};
const pixel = client('Pixel 8');
const ipad = client('Kids iPad');
const esp = client('ESP-3F2A');

interface Seed extends Omit<RouterEvent, 'id' | 'ts'> {
  /** Minutes before the demo started (the board's "now" is 14:02). */
  ago: number;
}

/** The Logs board, today and yesterday. Times are 14:02 minus `ago`. */
// prettier-ignore
const SEEDS: Seed[] = [
  { ago: 1290, type: 'apply', severity: 'success', key: 'events.apply.kept.labels', params: { changes: 2, what: 'Guest Wi-Fi' } },
  { ago: 632, type: 'system', severity: 'info', key: 'events.system.backup', params: {} },
  { ago: 482, type: 'update', severity: 'info', key: 'events.update.available', params: { name: 'OpenWrt', version: '25.12.1' } },
  { ago: 382, type: 'dhcp', severity: 'info', key: 'events.dhcp.lease', params: { mac: esp.mac.toLowerCase(), ip: esp.ip, name: esp.hostname, device: 'br-lan.30' }, mac: esp.mac.toLowerCase() },
  { ago: 290, type: 'wan-failover', severity: 'warning', key: 'events.wan.offline', params: { iface: 'wan', device: 'wan' }, iface: 'wan' },
  { ago: 286, type: 'wan-failover', severity: 'success', key: 'events.wan.online', params: { iface: 'wan', device: 'wan' }, iface: 'wan' },
  { ago: 41, type: 'apply', severity: 'success', key: 'events.apply.kept.one', params: { changes: 1 } },
  { ago: 22, type: 'firewall-block', severity: 'warning', key: 'events.firewall.blocked', params: { src: '45.9.20.4', proto: 'tcp', zone: 'wan', action: 'drop', port: 23, count: 3 }, count: 3 },
  { ago: 10, type: 'dhcp', severity: 'info', key: 'events.dhcp.lease', params: { mac: ipad.mac.toLowerCase(), ip: ipad.ip, name: ipad.hostname, device: 'br-lan.1' }, mac: ipad.mac.toLowerCase() },
  { ago: 4, type: 'dhcp', severity: 'info', key: 'events.dhcp.lease', params: { mac: pixel.mac.toLowerCase(), ip: pixel.ip, name: pixel.hostname, device: 'br-lan.1' }, mac: pixel.mac.toLowerCase() },
];

/** The board's "now": 14:02, in minutes after midnight. Seeds with a smaller `ago` happened today. */
const BOARD_NOW = 14 * 60 + 2;

/**
 * The seeded events for a demo that started at `startMs`, oldest first: `ago` minutes before the start,
 * but today's seeds never before the start's local midnight and yesterday's never after it (#333), so a
 * demo started just after midnight still has the board's today. Seeds clamped to the same second keep
 * their order through their ids.
 */
export function seededEvents(startMs: number): RouterEvent[] {
  const start = Math.floor(startMs / 1000);
  const midnight = Math.floor(new Date(startMs).setHours(0, 0, 0, 0) / 1000);
  return SEEDS.map(({ ago, ...e }, i) => ({
    ...e,
    params: { ...e.params },
    id: `l${1000 + i}`,
    ts:
      ago <= BOARD_NOW
        ? Math.max(start - ago * 60, midnight)
        : Math.min(start - ago * 60, midnight - (ago - BOARD_NOW) * 60),
  }));
}

/** What a safe-apply transition records, like `apply_events` in router/lib/orbo/events.uc. */
export interface ApplyMark {
  confirming: boolean;
  changes: number;
  /** Labels of the change set being confirmed. */
  labels?: string[];
  timeout?: number;
  last?: ApplyStatus['last'];
}

export function applyMark(m: ApplyMachine): ApplyMark {
  const own = (m.phase === 'confirming' || m.phase === 'rolling-back') && !m.foreign;
  return {
    confirming: own,
    changes: m.foreign?.changes ?? changesOf(m.sets).length,
    ...(m.timeout !== undefined ? { timeout: m.timeout } : {}),
    ...(m.last ? { last: { ...m.last } } : {}),
  };
}

const OUTCOME: Record<NonNullable<ApplyStatus['last']>['outcome'], [EventSeverity, string]> = {
  kept: ['success', 'events.apply.kept'],
  reverted: ['info', 'events.apply.reverted'],
  'rolled-back': ['warning', 'events.apply.rolled-back'],
  failed: ['error', 'events.apply.failed'],
};

/** Like the router: `<base>.labels` naming what changed, `<base>.one` for one change, else `<base>`. */
function applyKey(base: string, params: Record<string, string | number>, what: string[]): string {
  if (what.length) {
    params.what = [...new Set(what)].slice(0, 5).join(', ');
    return `${base}.labels`;
  }
  return params.changes === 1 ? `${base}.one` : base;
}

/** Events (without ids) for `prev` → `next`, `now` in Unix seconds. */
export function applyEvents(prev: ApplyMark, next: ApplyMark, now: number): Omit<RouterEvent, 'id'>[] {
  const out: Omit<RouterEvent, 'id'>[] = [];
  if (next.confirming && !prev.confirming) {
    const params = { changes: next.changes, timeout: next.timeout ?? 60 };
    const key = applyKey('events.apply.started', params, next.labels ?? []);
    out.push({ ts: now, type: 'apply', severity: 'info', key, params });
  }
  const l = next.last;
  const p = prev.last;
  if (l && (l.at !== p?.at || l.outcome !== p?.outcome)) {
    const [severity, base] = OUTCOME[l.outcome];
    const params: Record<string, string | number> = {
      changes: l.changes,
      ...(l.reason ? { reason: l.reason } : {}),
    };
    out.push({ ts: l.at, type: 'apply', severity, key: applyKey(base, params, l.labels ?? []), params });
  }
  return out;
}

type Query = { types: EventType[] | null; client: string | null; since: number | null; limit: number };

/** Validates a filter like `query()` in router/lib/orbo/events.uc. */
export function eventQuery(f: EventFilter = {}): Query | ApiError {
  const fields: Record<string, string> = {};
  const q: Query = { types: null, client: null, since: null, limit: DEFAULT_LIMIT };
  if (f.type !== undefined) {
    const list = Array.isArray(f.type) ? f.type : [f.type];
    if (list.length) {
      q.types = [];
      list.forEach((t, i) => {
        if (EVENT_TYPES.includes(t)) q.types!.push(t);
        else fields[Array.isArray(f.type) ? `type.${i}` : 'type'] = 'bad-value';
      });
    }
  }
  if (f.client) {
    const m = f.client.trim().toLowerCase();
    if (MAC.test(m)) q.client = m;
    else fields.client = 'bad-value';
  }
  if (f.since) {
    if (!Number.isInteger(f.since) || f.since < 0) fields.since = 'bad-value';
    else q.since = f.since;
  }
  if (f.limit) {
    if (!Number.isInteger(f.limit) || f.limit < 1 || f.limit > MAX_LIMIT) fields.limit = 'out-of-range';
    else q.limit = f.limit;
  }
  return Object.keys(fields).length ? { kind: 'invalid', message: 'invalid filter', fields } : q;
}

const newestFirst = (a: RouterEvent, b: RouterEvent) =>
  b.ts - a.ts || (a.id < b.id ? 1 : a.id > b.id ? -1 : 0);

export function selectEvents(events: RouterEvent[], q: Query): EventList {
  const out = events
    .filter(
      (e) =>
        (!q.types || q.types.includes(e.type)) &&
        (!q.client || e.mac === q.client || e.params.mac === q.client) &&
        (q.since === null || e.ts >= q.since),
    )
    .sort(newestFirst);
  return { events: out.slice(0, q.limit), more: out.length > q.limit };
}

const isAlert = (e: RouterEvent) =>
  e.type !== 'firewall-block' && (e.severity === 'warning' || e.severity === 'error' || e.type === 'update');

export function summarize(events: RouterEvent[], since: number): EventSummary {
  const recent = events.filter((e) => e.ts >= since).sort(newestFirst);
  const by_type: EventSummary['by_type'] = {};
  const by_severity: EventSummary['by_severity'] = {};
  for (const e of recent) {
    by_type[e.type] = (by_type[e.type] ?? 0) + 1;
    by_severity[e.severity] = (by_severity[e.severity] ?? 0) + 1;
  }
  return {
    since,
    total: recent.length,
    by_type,
    by_severity,
    alerts: recent.filter(isAlert).slice(0, MAX_ALERTS),
  };
}
