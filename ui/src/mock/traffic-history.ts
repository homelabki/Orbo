// Traffic history for `orbo.traffic` (#41) in the demo home, following router/lib/orbo/traffic.uc:
// same buckets, ranges, steps and validation. Everything is a pure function of the clock.
//
// Where the numbers come from (Traffic and Main boards, Clients fixture):
// - Last 24 h: 58.2 GB over WAN (52.1 down, 6.1 up), spread over the day with the Traffic board's
//   hourly profile (busiest hour 20:00-21:00, Paris time like the rest of the demo). Every client
//   uses its `usage24h` from the fixture, split down/up like its live speeds, so the Clients screen
//   and the Traffic screen agree. "Router itself" is what is left: total minus the networks.
// - Older days: the board's 30-day bars (busiest 64.5 GB, weekends higher), same hourly shape.
// - The last hour at 1-minute resolution and `rate` come from the live device counters
//   (runtime.ts), so they match "Download now" and the dashboard chart. The design's live rate
//   (~300 Mbit/s) is far above its daily average (~5 Mbit/s); the boards show both, so does the mock.
import type {
  TrafficBytes,
  TrafficClient,
  TrafficInterface,
  TrafficPeriod,
  TrafficQuery,
  TrafficSeries,
  TrafficStep,
  TrafficSummary,
} from '../api/types';
import { CLIENTS, PORTS, type DemoClient } from './fixtures';
import * as rt from './runtime';
import { mbps } from './traffic';

const GB = 1e9;
const HOUR = 3600;
const DAY = 86_400;

/** Traffic board, GB per hour from 14:00 local time: download and upload. */
// prettier-ignore
const PROFILE_DOWN = [1.6, 1.7, 2.0, 2.6, 3.4, 4.6, 6.0, 5.6, 3.8, 2.2, 1.1, 0.5, 0.3, 0.6, 0.2, 0.2, 0.6, 1.5, 1.9, 2.0, 2.2, 2.3, 2.6, 2.6];
// prettier-ignore
const PROFILE_UP = [0.2, 0.2, 0.2, 0.3, 0.3, 0.4, 0.4, 0.4, 0.3, 0.2, 0.1, 0.1, 0.1, 0.5, 0.05, 0.05, 0.1, 0.2, 0.3, 0.4, 0.4, 0.3, 0.3, 0.3];
const PROFILE_START = 14;
const DOWN_DAY = PROFILE_DOWN.reduce((a, b) => a + b, 0) * GB; // 52.1 GB
const UP_DAY = PROFILE_UP.reduce((a, b) => a + b, 0) * GB; // 6.1 GB

/** Traffic board, GB per day for the 29 days before today (oldest first). */
// prettier-ignore
const PAST_DAYS = [58, 61, 42, 40, 43, 41, 49, 60, 64, 41, 39, 44, 42, 50, 63, 66, 43, 40, 45, 41, 51, 62, 65, 44, 42, 43, 40, 52, 61]
  .map((v, i) => v - 1.5 - (i === 2 ? 0.3 : 0));

export const RANGES = { '1h': HOUR, '24h': DAY, '30d': 30 * DAY } as const;
const STEPS: Record<keyof typeof RANGES, { it: number[]; c: number[] }> = {
  '1h': { it: [60, 300], c: [300] },
  '24h': { it: [60, 300, 3600], c: [300, 3600] },
  '30d': { it: [3600, 86400], c: [3600, 86400] },
};
const DEFAULT_STEP = { '1h': 60, '24h': 3600, '30d': 86400 } as const;
/** Hours in the router's hourly ring (30 days). */
const H1_LEN = 720;

/** Router's local time: the demo router is in Europe/Paris (see runtime.ts systemInfo). */
const offset = (t: number) => rt.parisOffset(t * 1000);
const localHour = (t: number) => Math.floor(((t + offset(t)) % DAY) / HOUR);
const localDay = (t: number) => Math.floor((t + offset(t)) / DAY);
const floorTo = (t: number, step: number) => t - (t % step);

/* ── who gets what ───────────────────────────────────────────────────── */

/** Clients with traffic and their 24 h bytes, split like their live speeds (80/20 when idle). */
export function clientDay(c: DemoClient): TrafficBytes {
  const share = c.down + c.up > 0 ? c.down / (c.down + c.up) : 0.8;
  return { down: Math.round(c.usage24h * share), up: Math.round(c.usage24h * (1 - share)) };
}

const active = () => CLIENTS.filter((c) => c.usage24h > 0);

/** The Cable uplink only carries health checks (fixtures: PORTS mean, of the demo home at load time). */
const WAN2_DAY = {
  down: Math.round(mbps(PORTS[1]!.mean![0]) * DAY),
  up: Math.round(mbps(PORTS[1]!.mean![1]) * DAY),
};

/** 24 h bytes of every series key: `t`, `i:<interface>`, `c:<mac>`. */
function dayBases(): Record<string, TrafficBytes> {
  const out: Record<string, TrafficBytes> = {
    t: { down: DOWN_DAY, up: UP_DAY },
    'i:wan': { down: DOWN_DAY - WAN2_DAY.down, up: UP_DAY - WAN2_DAY.up },
    'i:wan2': WAN2_DAY,
  };
  for (const net of ['lan', 'guest', 'iot'] as const) {
    const sum = { down: 0, up: 0 };
    for (const c of active().filter((x) => x.network === net)) {
      const d = clientDay(c);
      sum.down += d.down;
      sum.up += d.up;
    }
    out[`i:${net}`] = sum;
  }
  for (const c of active()) out[`c:${c.mac}`] = clientDay(c);
  return out;
}

/* ── the hourly model ────────────────────────────────────────────────── */

/** Share of a day's bytes in the hour starting at `b`, before scaling: [down, up]. */
function hourShape(b: number): [number, number] {
  const i = (localHour(b) - PROFILE_START + 24) % 24;
  return [(PROFILE_DOWN[i]! * GB) / DOWN_DAY, (PROFILE_UP[i]! * GB) / UP_DAY];
}

/**
 * How busy the day of hour `b` was compared with the last 24 h: 1 inside the last 24 h (so the
 * rolling 24 h total is always exactly the fixture's), the board's bar further back, 0 before
 * the 30 days of history.
 */
function dayFactor(b: number, now: number): number {
  if (b + HOUR > now - DAY) return 1;
  const ago = localDay(now) - localDay(b);
  if (ago < 1 || ago > PAST_DAYS.length) return 0;
  return PAST_DAYS[PAST_DAYS.length - ago]! / ((DOWN_DAY + UP_DAY) / GB);
}

/** Bytes of `base` (a 24 h total) in [b, b + step) at `now`; the running bucket counts what has happened so far. */
function bucket(base: TrafficBytes, b: number, step: number, now: number): [number, number] {
  if (b > now) return [0, 0];
  let d = 0;
  let u = 0;
  for (let h = floorTo(b, HOUR); h < b + step; h += HOUR) {
    const lo = Math.max(h, b);
    const hi = Math.min(h + HOUR, b + step, now);
    if (hi <= lo) continue;
    const [sd, su] = hourShape(h);
    const f = dayFactor(h, now) * ((hi - lo) / HOUR);
    d += base.down * sd * f;
    u += base.up * su * f;
  }
  return [Math.round(d), Math.round(u)];
}

/** Sum of `base` over [from, to): exact for the rolling 24 h window. */
function windowSum(base: TrafficBytes, from: number, to: number): TrafficBytes {
  let d = 0;
  let u = 0;
  for (let h = floorTo(from, HOUR); h < to; h += HOUR) {
    const lo = Math.max(h, from);
    const hi = Math.min(h + HOUR, to);
    const [sd, su] = hourShape(h);
    const f = dayFactor(h, to) * ((hi - lo) / HOUR);
    d += base.down * sd * f;
    u += base.up * su * f;
  }
  return { down: Math.round(d), up: Math.round(u) };
}

/** The last 30 local days of `base`, oldest first, today so far last. */
function days(base: TrafficBytes, now: number): { start: number; values: [number, number][] } {
  const today = localDay(now);
  const first = today - 29;
  const values: [number, number][] = Array.from({ length: 30 }, () => [0, 0]);
  for (let h = floorTo(now, HOUR) - (H1_LEN - 1) * HOUR; h <= now; h += HOUR) {
    const i = localDay(h) - first;
    if (i < 0 || i >= 30) continue;
    const [d, u] = bucket(base, h, HOUR, now);
    values[i]![0] += d;
    values[i]![1] += u;
  }
  const guess = first * DAY;
  return { start: guess - offset(guess), values };
}

/* ── the live model (last hour, rate) ────────────────────────────────── */

/** Interface → device and role, from the running config. */
function ifaceDevices(ctx: rt.RuntimeCtx): Record<string, { device?: string; role: 'wan' | 'lan' }> {
  const out: Record<string, { device?: string; role: 'wan' | 'lan' }> = {};
  for (const i of rt.interfaces(ctx)) {
    if (i.interface === 'loopback' || i.interface === 'wan6') continue;
    const role = i.interface === 'wan' || i.interface === 'wan2' ? 'wan' : 'lan';
    out[i.interface] = i.up && i.l3_device ? { device: i.l3_device, role } : { role };
  }
  return out;
}

type IfaceMap = ReturnType<typeof ifaceDevices>;

/**
 * The live counters only move once the demo has started (runtime.ts extrapolates the time before
 * it as a flat average). For the last hour the model is moved back by a whole number of both of
 * its wave periods (300 s and 47 s), so it already runs then and the rate now is unchanged.
 */
const LIVE_SHIFT_MS = 300 * 47 * 7 * 1000;
const liveCtx = (ctx: rt.RuntimeCtx): rt.RuntimeCtx => ({ ...ctx, start: ctx.start - LIVE_SHIFT_MS });

/** Live counters of one key at time `t` (seconds): [down, up] cumulative. */
function liveCounter(ctx: rt.RuntimeCtx, map: IfaceMap, key: string, t: number): [number, number] {
  const devs = rt.devices({ ...liveCtx(ctx), now: t * 1000 });
  const one = (name: string): [number, number] => {
    const i = map[name];
    const s = i?.device ? devs[i.device]?.statistics : undefined;
    if (!s) return [0, 0];
    return i!.role === 'wan' ? [s.rx_bytes, s.tx_bytes] : [s.tx_bytes, s.rx_bytes];
  };
  if (key === 't') {
    const a = one('wan');
    const b = one('wan2');
    return [a[0] + b[0], a[1] + b[1]];
  }
  return one(key.slice(2));
}

function liveBuckets(ctx: rt.RuntimeCtx, key: string, start: number, step: number, n: number, now: number) {
  const map = ifaceDevices(ctx);
  const down: number[] = [];
  const up: number[] = [];
  let prev = liveCounter(ctx, map, key, start);
  for (let i = 0; i < n; i++) {
    const end = Math.min(start + (i + 1) * step, now);
    const cur = end > start + i * step ? liveCounter(ctx, map, key, end) : prev;
    down.push(Math.max(0, cur[0] - prev[0]));
    up.push(Math.max(0, cur[1] - prev[1]));
    prev = cur;
  }
  return { down, up };
}

/* ── the views ───────────────────────────────────────────────────────── */

export type SeriesCheck =
  | { ok: true; q: Required<Omit<TrafficQuery, 'id'>> & { id?: string } }
  | { ok: false; fields: Record<string, string> };

/** Same rules as series_query() in router/lib/orbo/traffic.uc. */
export function checkQuery(q: TrafficQuery = {}): SeriesCheck {
  const fields: Record<string, string> = {};
  const scope = q.scope ?? 'total';
  const range = q.range ?? '24h';
  if (!['total', 'interface', 'client'].includes(scope)) fields.scope = 'bad-value';
  if (!(range in RANGES)) fields.range = 'bad-value';
  if (scope !== 'total' && (typeof q.id !== 'string' || !q.id)) fields.id = 'required';
  else if (scope !== 'total' && q.id!.length > 64) fields.id = 'too-long';
  let step = q.step as number | undefined;
  if (!step) step = scope === 'client' && range === '1h' ? 300 : DEFAULT_STEP[range as keyof typeof RANGES];
  else if (
    !Object.keys(fields).length &&
    !STEPS[range as keyof typeof RANGES][scope === 'client' ? 'c' : 'it'].includes(step)
  )
    fields.step = 'bad-value';
  if (Object.keys(fields).length) return { ok: false, fields };
  return {
    ok: true,
    q: { scope, range, step: step as TrafficStep, ...(scope === 'total' ? {} : { id: q.id! }) },
  };
}

const keyOf = (q: { scope: string; id?: string }) =>
  q.scope === 'total' ? 't' : q.scope === 'interface' ? `i:${q.id}` : `c:${q.id}`;

/** `orbo.traffic series`. `now` in seconds; `q` already checked. */
export function series(
  ctx: rt.RuntimeCtx,
  q: Extract<SeriesCheck, { ok: true }>['q'],
  now: number,
): TrafficSeries {
  const key = keyOf(q);
  const base = dayBases()[key] ?? { down: 0, up: 0 };
  const out: TrafficSeries = {
    scope: q.scope,
    ...(q.id !== undefined ? { id: q.id } : {}),
    range: q.range,
    step: q.step,
    start: 0,
    down: [],
    up: [],
  };
  if (q.step === 86400) {
    const d = days(base, now);
    out.start = d.start;
    out.down = d.values.map((v) => v[0]);
    out.up = d.values.map((v) => v[1]);
    return out;
  }
  const n = RANGES[q.range] / q.step;
  out.start = floorTo(now, q.step) - (n - 1) * q.step;
  if (q.range === '1h' && key[0] !== 'c' && (key === 't' || key.slice(2) in ifaceDevices(ctx))) {
    const live = liveBuckets(ctx, key, out.start, q.step, n, now);
    out.down = live.down;
    out.up = live.up;
    return out;
  }
  for (let i = 0; i < n; i++) {
    const [d, u] = bucket(base, out.start + i * q.step, q.step, now);
    out.down.push(d);
    out.up.push(u);
  }
  return out;
}

const monthOf = (base: TrafficBytes, now: number) =>
  windowSum(base, floorTo(now, HOUR) - (H1_LEN - 1) * HOUR, now);

/** Speed now of one client (#316): bytes/s over the last closed 5-minute bucket, as the router's last sample. */
function clientRate(base: TrafficBytes, now: number): TrafficBytes {
  const b = floorTo(now, 300) - 300;
  const [d, u] = bucket(base, b, 300, now);
  return { down: Math.round(d / 300), up: Math.round(u / 300) };
}

/** `orbo.traffic summary`. */
export function summary(
  ctx: rt.RuntimeCtx,
  now: number,
  limit: number,
  source: 'nft' | 'nlbwmon',
): TrafficSummary {
  const bases = dayBases();
  const total = bases.t!;

  const devs = ifaceDevices(ctx);
  const last = floorTo(now, 60) - 60;
  const a = liveCounter(ctx, devs, 't', last);
  const b = liveCounter(ctx, devs, 't', last + 60);
  const rate = { down: Math.round((b[0] - a[0]) / 60), up: Math.round((b[1] - a[1]) / 60) };

  let busiest: TrafficPeriod | undefined;
  for (let h = floorTo(now, HOUR) - 23 * HOUR; h <= now; h += HOUR) {
    const [d, u] = bucket(total, h, HOUR, now);
    if (!busiest || d + u > busiest.down + busiest.up) busiest = { start: h, down: d, up: u };
  }

  const month = days(total, now);
  let bday: TrafficPeriod | undefined;
  month.values.forEach(([d, u], i) => {
    if (i < month.values.length - 1 && (!bday || d + u > bday.down + bday.up))
      bday = { start: month.start + i * DAY, down: d, up: u };
  });
  const monthSum = month.values.reduce((s, [d, u]) => ({ down: s.down + d, up: s.up + u }), {
    down: 0,
    up: 0,
  });

  const interfaces: TrafficInterface[] = Object.keys(devs)
    .filter((name) => bases[`i:${name}`])
    .sort()
    .map((name) => ({
      name,
      ...(devs[name]!.device ? { device: devs[name]!.device } : {}),
      role: devs[name]!.role,
      day: windowSum(bases[`i:${name}`]!, now - DAY, now),
      month: monthOf(bases[`i:${name}`]!, now),
    }));

  const clients: TrafficClient[] = active()
    .map((c) => ({
      id: c.mac,
      mac: c.mac,
      ip: c.ip,
      day: windowSum(clientDay(c), now - DAY, now),
      month: monthOf(clientDay(c), now),
      rate: clientRate(clientDay(c), now),
    }))
    .sort((x, y) => y.day.down + y.day.up - x.day.down - x.day.up || (x.id < y.id ? -1 : 1));

  return {
    now,
    source,
    since: month.start,
    rate,
    day: { ...windowSum(total, now - DAY, now), ...(busiest ? { busiest_hour: busiest } : {}) },
    month: {
      ...monthSum,
      days: month.values.filter(([d, u]) => d + u > 0).length,
      ...(bday ? { busiest_day: bday } : {}),
    },
    interfaces,
    clients: limit > 0 ? clients.slice(0, limit) : clients,
    clients_total: clients.length,
  };
}
