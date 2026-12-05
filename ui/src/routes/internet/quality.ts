// Connection quality over time (#254): what the Internet card's graph and the dashboard's summary
// show from `orbo.wan quality`. Pure, no Svelte.
//
// One Internet unless dual WAN (#217): outside dual WAN the router measured only the uplink in use
// each minute, so every uplink's samples merge into one "Internet" line (wired, then Wi-Fi: one
// line). With dual WAN each uplink is its own line and a change of the uplink carrying the traffic
// is a failover.
import type { ConnectionQuality, QualityLive, QualitySample, UplinkId, WanOverview } from '$api';
import { isDual } from '$lib/uplinks';

export type LineId = UplinkId | 'internet';

export interface Line {
  id: LineId;
  samples: QualitySample[];
}

/** A stretch of minutes without Internet on a line (down, or every ping lost). */
export interface Outage {
  line: LineId;
  from: number;
  /** End of the last minute out (exclusive), seconds. */
  to: number;
  /** Still out at the newest sample. */
  ongoing: boolean;
}

/** The uplink carrying the traffic changed (dual WAN). */
export interface Failover {
  t: number;
  from: UplinkId;
  to: UplinkId;
}

export interface Stats {
  /** Median latency of the measured minutes, ms. */
  ms?: number;
  /** Mean jitter, ms. */
  jitter?: number;
  /** Lost pings over the period, percent. */
  loss?: number;
  outages: number;
  /** Minutes without Internet. */
  outageMinutes: number;
  /** Seconds without Internet (#308: short outages of the live view). */
  outageSeconds: number;
  /** Minutes with a sample. */
  minutes: number;
}

const ORDER: UplinkId[] = ['wan', 'wan2', 'wwan'];

const isOut = (s: QualitySample) => s.state === 'down' || (s.loss ?? 0) >= 100;

/** Lines to show: one per uplink with dual WAN, else the merged "internet" line. */
export function lines(q: ConnectionQuality, ov?: WanOverview): Line[] {
  const ups = [...q.uplinks].sort((a, b) => ORDER.indexOf(a.interface) - ORDER.indexOf(b.interface));
  if (ov && isDual(ov)) return ups.map((u) => ({ id: u.interface, samples: u.samples }));
  if (!ups.length) return [];
  const byT = new Map<number, QualitySample>();
  for (const u of ups)
    for (const s of u.samples) {
      const had = byT.get(s.t);
      // Two uplinks in the same minute (the setup just switched): the one that was up wins.
      if (!had || (isOut(had) && !isOut(s))) byT.set(s.t, s);
    }
  return [{ id: 'internet', samples: [...byT.values()].sort((a, b) => a.t - b.t) }];
}

/** Samples with `t` in [from, to). */
export const within = (samples: QualitySample[], from: number, to: number) =>
  samples.filter((s) => s.t >= from && s.t < to);

/** Outages of a line: runs of minutes out. A gap of more than 2 minutes without samples ends one. */
export function outages(line: Line, step = 60): Outage[] {
  const out: Outage[] = [];
  let cur: Outage | null = null;
  const last = line.samples[line.samples.length - 1];
  for (const s of line.samples) {
    if (isOut(s)) {
      if (cur && s.t - cur.to <= 2 * step) cur.to = s.t + step;
      else {
        cur = { line: line.id, from: s.t, to: s.t + step, ongoing: false };
        out.push(cur);
      }
    } else cur = null;
  }
  const end = out[out.length - 1];
  if (end && last && isOut(last) && end.to === last.t + step) end.ongoing = true;
  return out;
}

/**
 * Failovers with dual WAN: minutes where the uplink carrying the traffic (the first one `up`, in
 * wan, wan2, wwan order) is not the one of the previous minute. A minute with none up is skipped.
 */
export function failovers(q: ConnectionQuality): Failover[] {
  const active = new Map<number, UplinkId>();
  for (const id of ORDER) {
    const u = q.uplinks.find((x) => x.interface === id);
    for (const s of u?.samples ?? [])
      if (s.state === 'up' && (s.loss ?? 0) < 100 && !active.has(s.t)) active.set(s.t, id);
  }
  const out: Failover[] = [];
  let prev: UplinkId | undefined;
  for (const t of [...active.keys()].sort((a, b) => a - b)) {
    const id = active.get(t)!;
    if (prev && id !== prev) out.push({ t, from: prev, to: id });
    prev = id;
  }
  return out;
}

function median(xs: number[]): number | undefined {
  if (!xs.length) return undefined;
  const s = [...xs].sort((a, b) => a - b);
  const m = s.length >> 1;
  return s.length % 2 ? s[m] : (s[m - 1]! + s[m]!) / 2;
}

const mean = (xs: number[]) => (xs.length ? xs.reduce((a, b) => a + b, 0) / xs.length : undefined);
const r1 = (v: number | undefined) => (v === undefined ? undefined : Math.round(v * 10) / 10);

/** Summary of a line's samples (already cut to the period), `step` seconds apart. */
export function stats(samples: QualitySample[], line: LineId = 'internet', step = 60): Stats {
  const ms = samples.flatMap((s) => (s.ms === undefined ? [] : [s.ms]));
  const jit = samples.flatMap((s) => (s.jitter === undefined ? [] : [s.jitter]));
  const loss = samples.flatMap((s) => (s.loss === undefined ? [] : [s.loss]));
  const outs = outages({ id: line, samples }, step);
  const out = outs.reduce((a, o) => a + (o.to - o.from), 0);
  return {
    ...(ms.length ? { ms: r1(median(ms)) } : {}),
    ...(jit.length ? { jitter: r1(mean(jit)) } : {}),
    ...(loss.length ? { loss: r1(mean(loss)) } : {}),
    outages: outs.length,
    outageMinutes: Math.round(out / 60),
    outageSeconds: out,
    minutes: samples.length,
  };
}

/** Chart points: `n` buckets over [from, to); NaN where nothing was measured (a gap in the line). */
export interface Buckets {
  ms: number[];
  jitter: number[];
  loss: number[];
  /** Start of each point, seconds (NaN for padding): the tooltips (#308). */
  t: number[];
}

export function buckets(samples: QualitySample[], from: number, to: number, n: number): Buckets {
  const size = (to - from) / n;
  const acc = Array.from({ length: n }, () => ({
    ms: [] as number[],
    jitter: [] as number[],
    loss: [] as number[],
  }));
  for (const s of samples) {
    const i = Math.floor((s.t - from) / size);
    const b = acc[i];
    if (!b) continue;
    if (s.ms !== undefined) b.ms.push(s.ms);
    if (s.jitter !== undefined) b.jitter.push(s.jitter);
    if (s.loss !== undefined) b.loss.push(s.loss);
    else if (s.state === 'down') b.loss.push(100);
  }
  const v = (xs: number[]) => (xs.length ? r1(mean(xs))! : NaN);
  return {
    ms: acc.map((b) => v(b.ms)),
    jitter: acc.map((b) => v(b.jitter)),
    loss: acc.map((b) => v(b.loss)),
    t: acc.map((_, i) => from + i * size),
  };
}

/** Position of time `t` in [from, to), 0-1, clamped. */
export const at = (t: number, from: number, to: number) => Math.min(1, Math.max(0, (t - from) / (to - from)));

/* ── shorter periods and the live view (#308) ──────────────────────── */

export type Range = 'live' | '5m' | '15m' | '1h' | '24h';

export const RANGES: Range[] = ['live', '5m', '15m', '1h', '24h'];

/** Seconds the live view covers. */
export const LIVE_WINDOW = 60;

/**
 * Seconds a period covers, seconds between its samples, and its chart points: one per sample up to
 * an hour (minute samples), 5-minute points over 24 hours, one per live round.
 */
export function period(range: Range): { seconds: number; step: number; points: number } {
  switch (range) {
    case 'live':
      return { seconds: LIVE_WINDOW, step: 2, points: LIVE_WINDOW / 2 };
    case '5m':
      return { seconds: 300, step: 60, points: 5 };
    case '15m':
      return { seconds: 900, step: 60, points: 15 };
    case '1h':
      return { seconds: 3600, step: 60, points: 60 };
    case '24h':
      return { seconds: 86400, step: 60, points: 288 };
  }
}

/**
 * Chart points of the live view: one per round (the last `n`), padded with gaps on the left so the
 * line comes in from the right. Rounds are not on a fixed grid (each starts when the UI calls), so
 * they are not bucketed by time.
 */
export function series(samples: QualitySample[], n: number): Buckets {
  const last = samples.slice(-n);
  const pad = Array.from({ length: n - last.length }, () => NaN);
  const loss = (s: QualitySample) => s.loss ?? (s.state === 'down' ? 100 : NaN);
  return {
    ms: [...pad, ...last.map((s) => s.ms ?? NaN)],
    jitter: [...pad, ...last.map((s) => s.jitter ?? NaN)],
    loss: [...pad, ...last.map(loss)],
    t: [...pad, ...last.map((s) => s.t)],
  };
}

/**
 * Adds a live round to those kept in the browser: a round without `t` (none yet, or off) is skipped,
 * the same round twice is kept once, rounds older than `window` seconds before the newest are dropped.
 */
export function liveAdd(rounds: QualityLive[], r: QualityLive, window = LIVE_WINDOW): QualityLive[] {
  if (r.t === undefined) return rounds;
  const t = r.t;
  const kept = rounds.filter((x) => x.t !== undefined && x.t !== t && x.t > t - window && x.t <= t);
  return [...kept, r].sort((a, b) => a.t! - b.t!);
}

/**
 * Live rounds as `ConnectionQuality` (one sample per round and uplink), so `lines`, `stats` and
 * `outages` work on them. Jitter: the change from the uplink's previous round.
 */
export function liveQuality(rounds: QualityLive[]): ConnectionQuality {
  const by = new Map<UplinkId, { targets: string[]; samples: QualitySample[] }>();
  for (const r of rounds)
    for (const p of r.uplinks) {
      const u = by.get(p.interface) ?? { targets: p.targets, samples: [] };
      if (p.targets.length) u.targets = p.targets;
      const prev = u.samples[u.samples.length - 1];
      const s: QualitySample = { t: r.t!, state: p.state };
      if (p.ms !== undefined) s.ms = p.ms;
      if (p.loss !== undefined) s.loss = p.loss;
      if (p.ms !== undefined && prev?.ms !== undefined) s.jitter = r1(Math.abs(p.ms - prev.ms))!;
      u.samples.push(s);
      by.set(p.interface, u);
    }
  const last = rounds[rounds.length - 1];
  return {
    enabled: true,
    interval: last?.interval ?? 2,
    count: 1,
    uplinks: [...by].map(([id, u]) => ({ interface: id, targets: u.targets, samples: u.samples })),
    ...(last?.t !== undefined ? { updated: last.t } : {}),
  };
}
