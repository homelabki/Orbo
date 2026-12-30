// speedtest (#61): the demo's speed test, mirroring router/lib/orbo/speedtest.uc and
// router/ucode/orbo-speedtest.uc. Seeded with the "Recent tests" of the QoS board (relative to when
// the demo started, so "today" is always today); a run takes RUN_S seconds of the mock's clock and
// goes through the same phases and progress as the router's.
import type {
  BufferbloatGrade,
  RouterEvent,
  SpeedSchedule,
  SpeedScheduleInput,
  SpeedtestEstimate,
  SpeedtestLine,
  SpeedtestResult,
  SpeedtestSettings,
  SpeedtestStatus,
} from '../api/types';
import { hash } from './clock';

export const MAX_HISTORY = 30;
export const SERVER = 'speed.cloudflare.com';
const DURATION = 10;
const LIMIT_MB = 1000;
const DB = '/etc/orbo/speedtest.json';

/** The demo home's lines: Fiber on `wan` (port 1), Cable on `wan2` (port 2). */
export const LINES: SpeedtestLine[] = [
  { iface: 'wan', device: 'wan', primary: true },
  { iface: 'wan2', device: 'lan1', primary: false },
];

/** Phase boundaries of a demo run, seconds after `start` (the router's run takes about as long). */
const PHASES: [SpeedtestStatus['phase'] & string, number, number][] = [
  ['starting', 0, 0.5],
  ['latency', 0.5, 5],
  ['download', 5, 15],
  ['upload', 15, 25],
];
export const RUN_S = 25;
/** Overall progress at the start of each phase, as in speedtest.uc `PHASES`. */
const PROGRESS: Record<string, [number, number]> = {
  starting: [0, 2],
  latency: [2, 15],
  download: [15, 57],
  upload: [57, 100],
};

export interface MockSpeedtest {
  /** Results of runs made in this demo, newest first (the seeded ones come after). */
  runs: SpeedtestResult[];
  /** The run in progress (ms). */
  current?: { started: number; iface: string };
  /** How the last run ended, when it did not produce a result. */
  ended?: { state: 'cancelled' | 'failed'; started: number; finished: number; iface: string };
  persist?: boolean;
  savedAt?: number;
  /** scheduled speed tests (#397): what was saved in this demo. */
  schedule?: SpeedScheduleInput;
}

/** Board rows: minutes before the demo started (its "now" is 14:02). */
// prettier-ignore
const SEEDS: (Omit<SpeedtestResult, 'ts' | 'server' | 'duration' | 'bytes' | 'bloat_ms' | 'grade' | 'loaded_ms' | 'device'> & { ago: number; loaded: number })[] = [
  { ago: 32, iface: 'wan', sqm: true, down_bps: 932_000_000, up_bps: 318_000_000, idle_ms: 8, jitter_ms: 0.4, loaded: 12 },
  { ago: 1012, iface: 'wan', sqm: true, down_bps: 918_000_000, up_bps: 316_000_000, idle_ms: 8, jitter_ms: 0.5, loaded: 13 },
  { ago: 4637, iface: 'wan', sqm: true, down_bps: 936_000_000, up_bps: 319_000_000, idle_ms: 7, jitter_ms: 0.3, loaded: 11 },
  { ago: 9762, iface: 'wan2', sqm: true, down_bps: 301_000_000, up_bps: 30_000_000, idle_ms: 14, jitter_ms: 1.1, loaded: 21 },
  { ago: 16917, iface: 'wan', sqm: false, down_bps: 941_000_000, up_bps: 321_000_000, idle_ms: 8, jitter_ms: 0.6, loaded: 94 },
];

/** Same thresholds as the router (speedtest.uc `GRADES`). */
export function grade(bloat: number): BufferbloatGrade {
  return bloat < 30 ? 'A' : bloat < 60 ? 'B' : bloat < 200 ? 'C' : bloat < 400 ? 'D' : 'F';
}

const deviceOf = (iface: string) => LINES.find((l) => l.iface === iface)?.device ?? iface;

function complete(
  r: Omit<SpeedtestResult, 'server' | 'duration' | 'bytes' | 'bloat_ms' | 'grade' | 'loaded_ms' | 'device'>,
  loaded: number,
): SpeedtestResult {
  const bloat = Math.max(0, loaded - (r.idle_ms ?? loaded));
  return {
    ...r,
    device: deviceOf(r.iface),
    server: SERVER,
    duration: DURATION,
    bytes: Math.round(((r.down_bps + r.up_bps) / 8) * DURATION),
    loaded_down_ms: loaded,
    loaded_up_ms: Math.max(r.idle_ms ?? 0, loaded - 1),
    loaded_ms: loaded,
    bloat_ms: bloat,
    grade: grade(bloat),
  };
}

export function seeded(startMs: number): SpeedtestResult[] {
  const start = Math.floor(startMs / 1000);
  return SEEDS.map(({ ago, loaded, ...r }) => complete({ ...r, ts: start - ago * 60 }, loaded));
}

export function history(st: MockSpeedtest, startMs: number): SpeedtestResult[] {
  return [...st.runs, ...seeded(startMs)].sort((a, b) => b.ts - a.ts).slice(0, MAX_HISTORY);
}

/** The result a demo run produces: close to the line's plan, a little different each time. */
export function resultOf(iface: string, startedMs: number, seed: number): SpeedtestResult {
  const j = (k: string, spread: number) => (hash(`${k}:${startedMs}`, seed) % (2 * spread + 1)) - spread;
  const fiber = iface !== 'wan2';
  return complete(
    {
      ts: Math.floor(startedMs / 1000),
      iface,
      sqm: true,
      down_bps: (fiber ? 930 + j('d', 8) : 300 + j('d', 4)) * 1_000_000,
      up_bps: (fiber ? 318 + j('u', 2) : 30 + j('u', 1)) * 1_000_000,
      idle_ms: fiber ? 8 : 14,
      jitter_ms: fiber ? 0.4 : 1.1,
    },
    fiber ? 12 + j('l', 1) : 21 + j('l', 2),
  );
}

export function estimate(last: SpeedtestResult | undefined): SpeedtestEstimate {
  const cap = LIMIT_MB * 1_000_000;
  if (last && last.down_bps > 0 && last.up_bps > 0) {
    const d = Math.min(cap, (last.down_bps / 8) * DURATION);
    const u = Math.min(cap, (last.up_bps / 8) * DURATION);
    return { bytes: Math.floor((d + u) * 1.05), basis: 'last' };
  }
  return { bytes: 2 * cap, basis: 'limit' };
}

/**
 * Ends the current run once its time is over: the result goes into `runs` and the event returned
 * goes to the event log (like `orbo-event record`). `now` in ms.
 */
export function settle(st: MockSpeedtest, now: number, seed: number): Omit<RouterEvent, 'id'> | null {
  const c = st.current;
  if (!c || now < c.started + RUN_S * 1000) return null;
  const r = resultOf(c.iface, c.started, seed);
  st.runs = [r, ...st.runs].slice(0, MAX_HISTORY);
  delete st.current;
  delete st.ended;
  if (st.persist) st.savedAt = Math.floor((c.started + RUN_S * 1000) / 1000);
  return {
    ts: Math.floor((c.started + RUN_S * 1000) / 1000),
    type: 'system',
    severity: 'info',
    key: 'events.speedtest.done',
    params: {
      iface: r.iface,
      down: Math.round(r.down_bps / 100_000) / 10,
      up: Math.round(r.up_bps / 100_000) / 10,
      grade: r.grade ?? '-',
    },
    iface: r.iface,
  };
}

export function status(st: MockSpeedtest, now: number, startMs: number, seed: number): SpeedtestStatus {
  const hist = history(st, startMs);
  const last = hist[0];
  const base = { server: SERVER, estimate: estimate(last), ...(last ? { last } : {}) };
  const c = st.current;
  if (c) {
    const s = (now - c.started) / 1000;
    const ph = PHASES.find(([, a, b]) => s >= a && s < b) ?? PHASES[PHASES.length - 1]!;
    const [name, a, b] = ph;
    const [p0, p1] = PROGRESS[name]!;
    const frac = Math.min(1, Math.max(0, (s - a) / (b - a)));
    const r = resultOf(c.iface, c.started, seed);
    const live: SpeedtestStatus['live'] = {};
    if (s >= 5) live.idle_ms = r.idle_ms;
    if (s >= 5.5) live.down_bps = Math.round(r.down_bps * Math.min(1, 0.6 + (s - 5) / 10));
    if (s >= 15.5) live.up_bps = Math.round(r.up_bps * Math.min(1, 0.6 + (s - 15) / 10));
    return {
      ...base,
      state: 'running',
      phase: name,
      progress: Math.floor(p0 + (p1 - p0) * frac),
      started: Math.floor(c.started / 1000),
      iface: c.iface,
      live,
    };
  }
  if (st.ended && (!last || st.ended.started / 1000 >= last.ts))
    return {
      ...base,
      state: st.ended.state,
      progress: 0,
      started: Math.floor(st.ended.started / 1000),
      finished: Math.floor(st.ended.finished / 1000),
      iface: st.ended.iface,
    };
  if (st.runs.length && last)
    return {
      ...base,
      state: 'done',
      progress: 100,
      started: last.ts,
      finished: last.ts + RUN_S,
      iface: last.iface,
    };
  return { ...base, state: 'idle', progress: 0 };
}

export function settings(st: MockSpeedtest, mwan3: boolean): SpeedtestSettings {
  return {
    persist: !!st.persist,
    db: DB,
    ...(st.persist && st.savedAt !== undefined ? { saved_at: st.savedAt } : {}),
    download_url: `https://${SERVER}/__down?bytes={bytes}`,
    upload_url: `https://${SERVER}/__up`,
    ping_host: '1.1.1.1',
    server: SERVER,
    duration: DURATION,
    streams: 4,
    limit_mb: LIMIT_MB,
    lines: LINES.map((l) => ({ ...l })),
    mwan3,
  };
}

/* ── scheduled speed tests (#397): settings only, no test runs by itself in the demo ── */

const OFF: SpeedScheduleInput = { enabled: false, frequency: 'daily', day: 'sun', time: '04:00', lines: [] };

/** What is wrong with `setSchedule` arguments, as router/lib/orbo/speedsched.uc `check_set`. */
export function scheduleIssues(st: MockSpeedtest, i: SpeedScheduleInput): Record<string, string> {
  const f: Record<string, string> = {};
  if (!/^([01]\d|2[0-3]):[0-5]\d$/.test(i.time)) f.time = 'bad-value';
  for (const l of i.lines)
    for (const k of ['down_kbit', 'up_kbit'] as const)
      if (l[k] !== 0 && (!Number.isInteger(l[k]) || l[k] < 100 || l[k] > 1e8))
        f[`lines.${l.iface}.${k}`] = 'out-of-range';
  if (i.enabled && !merged(st, i).some((l) => l.enabled)) f.lines = 'required';
  return f;
}

const merged = (st: MockSpeedtest, i: SpeedScheduleInput) => [
  ...i.lines,
  ...(st.schedule?.lines ?? []).filter((l) => !i.lines.some((x) => x.iface === l.iface)),
];

export function setSchedule(st: MockSpeedtest, i: SpeedScheduleInput) {
  st.schedule = { ...i, lines: merged(st, i).map((l) => ({ ...l })) };
}

export function schedule(
  st: MockSpeedtest,
  mwan3: boolean,
  metered: string[],
  results: SpeedtestResult[],
): SpeedSchedule {
  const s = st.schedule ?? OFF;
  return {
    enabled: s.enabled,
    frequency: s.frequency,
    day: s.day,
    time: s.time,
    server: SERVER,
    low_pct: 70,
    alert_after: 3,
    lines: LINES.map(({ iface, primary }) => ({
      down_kbit: 0,
      up_kbit: 0,
      allow_metered: false,
      enabled: false,
      ...s.lines.find((l) => l.iface === iface),
      iface,
      up: true,
      testable: primary || mwan3,
      metered: metered.includes(iface),
      estimate: estimate(results.find((r) => r.iface === iface)).bytes,
      low: 0,
    })),
  };
}
