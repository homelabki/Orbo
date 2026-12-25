// data allowance (#363): the demo's monthly limits, mirroring router/lib/orbo/allowance.uc (same checks, same
// field codes). The demo home watches its cable line; every line uses a little data as time passes.
import type { ApiErrorKind } from '../api/errors';
import type { AllowanceInput, AllowanceStatus, UplinkAllowance, UplinkId } from '../api/types';

const MB = 1e6;
const MAX_MB = 1e9;
/** Bytes a second used in the demo. */
const RATE = 20_000;

export interface MockLimit {
  limit: number;
  reset_day: number;
  cutoff: boolean;
  lifted: boolean;
  /** Bytes used at `at` (clock ms). */
  used: number;
  at: number;
}

export type MockAllowance = Partial<Record<UplinkId, MockLimit>>;

export function demoAllowance(t: number): MockAllowance {
  return { wan2: { limit: 200e9, reset_day: 1, cutoff: false, lifted: false, used: 124.4e9, at: t } };
}

/** Local midnight of the reset day of month `m`, the last day in a shorter month. */
const resetOf = (y: number, m: number, day: number) =>
  new Date(y, m, Math.min(day, new Date(y, m + 1, 0).getDate())).getTime();

export function period(day: number, t: number): { start: number; end: number } {
  const d = new Date(t);
  const m = d.getMonth() - (t < resetOf(d.getFullYear(), d.getMonth(), day) ? 1 : 0);
  // resetOf wants a real month: normalise -1 and 12.
  const at = (n: number) => {
    const f = new Date(d.getFullYear(), n, 1);
    return resetOf(f.getFullYear(), f.getMonth(), day);
  };
  return { start: at(m) / 1000, end: at(m + 1) / 1000 };
}

const usedAt = (a: MockLimit, t: number) => Math.round(a.used + (Math.max(0, t - a.at) / 1000) * RATE);

export function view(st: MockAllowance, ids: UplinkId[], t: number): AllowanceStatus {
  return {
    now: Math.floor(t / 1000),
    clock: true,
    uplinks: ids.map((id): UplinkAllowance => {
      const a = st[id];
      if (!a) return { interface: id, enabled: false };
      const cut = a.cutoff && usedAt(a, t) >= a.limit && !a.lifted;
      return {
        interface: id,
        enabled: true,
        limit: a.limit,
        reset_day: a.reset_day,
        cutoff: a.cutoff,
        used: usedAt(a, t),
        ...period(a.reset_day, t),
        state: cut ? 'cut' : a.lifted && a.cutoff ? 'lifted' : 'open',
      };
    }),
  };
}

const inRange = (n: number | undefined, lo: number, hi: number) =>
  n !== undefined && Number.isInteger(n) && n >= lo && n <= hi;

/** Applies `orbo.allowance set`; what is wrong, or null. */
export function set(
  st: MockAllowance,
  i: AllowanceInput,
  ids: UplinkId[],
  t: number,
): { kind: ApiErrorKind; message: string; fields: Record<string, string> } | null {
  if (!i.enabled) {
    delete st[i.uplink];
    return null;
  }
  const fields: Record<string, string> = {};
  if (!inRange(i.limit_mb, 1, MAX_MB)) fields.limit_mb = 'out-of-range';
  if (!inRange(i.reset_day, 1, 31)) fields.reset_day = 'out-of-range';
  if (i.correct && !inRange(i.used_mb, 0, MAX_MB)) fields.used_mb = 'out-of-range';
  if (Object.keys(fields).length)
    return { kind: 'invalid', message: 'invalid data allowance, nothing changed', fields };
  if (!ids.includes(i.uplink))
    return { kind: 'not-found', message: `no uplink ${i.uplink}`, fields: { uplink: 'not-found' } };
  const old = st[i.uplink];
  const limit = i.limit_mb! * MB;
  const used = i.correct ? i.used_mb! * MB : old ? usedAt(old, t) : 0;
  st[i.uplink] = {
    limit,
    reset_day: i.reset_day!,
    cutoff: !!i.cutoff,
    lifted: !!old?.lifted && used >= limit,
    used,
    at: t,
  };
  return null;
}
