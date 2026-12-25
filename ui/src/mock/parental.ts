// parental (#58): `orbo.parental` in the browser, following router/lib/orbo/parental.uc: the same
// UCI model (/etc/config/orbo_parental), schedule windows, pause expiry, validation fields and
// staged ops. The demo router is in Europe/Paris (see runtime.ts); the router parses the POSIX TZ
// string from system.@system[0].timezone instead.
import type {
  ChangeOp,
  ParentalDay,
  ParentalDevice,
  ParentalDnsHook,
  ParentalFilter,
  ParentalGroup,
  ParentalGroupInput,
  ParentalSchedule,
  ParentalScheduleInput,
  ParentalState,
  ParentalStatus,
  UciConfig,
  UciSection,
  UciValue,
} from '../api/types';
import { parisOffset } from './runtime';

export const CONFIG = 'orbo_parental';
export const DAYS: ParentalDay[] = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
const FILTERS: ParentalFilter[] = ['off', 'adult'];
const WEEK = 10080;
const MAX_GROUPS = 16;
const MAX_SCHEDULES = 64;
const MAX_MACS = 64;
const MAX_DEVICES = 128;
const MAX_NAME = 64;
export const MAX_PAUSE = 10080;

const MAC = /^[0-9A-Fa-f]{2}([:-][0-9A-Fa-f]{2}){5}$/;
const ID = /^[a-z0-9_]{1,32}$/;
const HHMM = /^([01][0-9]|2[0-3]):([0-5][0-9])$/;

type Fields = Record<string, string>;
/** [ops, label] or [null, fields], like the router's *_ops(). */
export type Built = [ChangeOp[], string] | [null, Fields];

interface Cfg {
  groups: Omit<ParentalGroup, 'dns_tag' | 'schedules' | 'state'>[];
  schedules: ParentalSchedule[];
  devices: (Omit<ParentalDevice, 'groups' | 'state'> & { id: string })[];
}

export function normMac(v: unknown): string | null {
  return typeof v === 'string' && MAC.test(v.trim()) ? v.trim().replace(/-/g, ':').toUpperCase() : null;
}

const minutes = (v: unknown): number | null => {
  const m = typeof v === 'string' ? HHMM.exec(v) : null;
  return m ? Number(m[1]) * 60 + Number(m[2]) : null;
};
const hhmm = (m: number) =>
  `${String(Math.floor(m / 60)).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`;
const list = (v: unknown): string[] => (Array.isArray(v) ? v : typeof v === 'string' ? v.split(/\s+/) : []);
const isName = (v: unknown): v is string =>
  typeof v === 'string' &&
  v.trim().length > 0 &&
  v.length <= MAX_NAME &&
  ![...v].some((c) => c.charCodeAt(0) < 32 || c.charCodeAt(0) === 127);
const num = (v: unknown): number | undefined => {
  const n = typeof v === 'string' && /^[0-9]+$/.test(v) ? Number(v) : NaN;
  return n > 0 ? n : undefined;
};
const opt = (s: UciSection, k: string): string | undefined =>
  typeof s[k] === 'string' ? (s[k] as string) : undefined;

export const dnsTag = (id: string) => `orbo_parental_${id}`;

function slug(name: string): string {
  return name
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '_')
    .replace(/^_+|_+$/g, '')
    .slice(0, 24);
}

function uniqueId(raw: UciConfig, base: string): string {
  if (!(base in raw)) return base;
  for (let i = 2; ; i++) if (!(`${base}_${i}` in raw)) return `${base}_${i}`;
}

/** The validated model from `uci get orbo_parental` (invalid entries dropped). */
export function parse(raw: UciConfig | undefined): Cfg {
  const secs = Object.values(raw ?? {}).sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));
  const out: Cfg = { groups: [], schedules: [], devices: [] };
  for (const s of secs) {
    if (s['.type'] !== 'group' || out.groups.length >= MAX_GROUPS) continue;
    const macs: string[] = [];
    for (const m of list(s.mac)) {
      const n = normMac(m);
      if (n && !macs.includes(n) && macs.length < MAX_MACS) macs.push(n);
    }
    const paused = opt(s, 'paused') === '1';
    const until = num(s.pause_until);
    const filter = opt(s, 'filter') as ParentalFilter | undefined;
    out.groups.push({
      id: s['.name'],
      name: isName(s.name) ? s.name : s['.name'],
      enabled: opt(s, 'enabled') !== '0',
      macs,
      filter: filter && FILTERS.includes(filter) ? filter : 'off',
      paused,
      ...(paused && until ? { pause_until: until } : {}),
    });
  }
  const ids = new Set(out.groups.map((g) => g.id));
  for (const s of secs) {
    if (s['.type'] !== 'schedule' || !ids.has(opt(s, 'group') ?? '') || out.schedules.length >= MAX_SCHEDULES)
      continue;
    const start = minutes(s.start);
    const stop = minutes(s.stop);
    const days = DAYS.filter((d) => list(s.day).includes(d));
    if (start === null || stop === null || !days.length) continue;
    out.schedules.push({
      id: s['.name'],
      group: opt(s, 'group')!,
      name: isName(s.name) ? s.name : s['.name'],
      enabled: opt(s, 'enabled') !== '0',
      days,
      start: hhmm(start),
      stop: hhmm(stop),
    });
  }
  for (const s of secs) {
    if (s['.type'] !== 'device' || out.devices.length >= MAX_DEVICES) continue;
    const mac = normMac(s.mac);
    if (!mac || out.devices.some((d) => d.mac === mac)) continue;
    const paused = opt(s, 'paused') === '1';
    const until = num(s.pause_until);
    out.devices.push({
      id: s['.name'],
      mac,
      paused,
      ...(isName(s.name) ? { name: s.name } : {}),
      ...(paused && until ? { pause_until: until } : {}),
    });
  }
  return out;
}

function windows(s: Pick<ParentalSchedule, 'days' | 'start' | 'stop'>): [number, number][] {
  const a = minutes(s.start)!;
  const b = minutes(s.stop)!;
  const len = b > a ? b - a : b + 1440 - a;
  return s.days.map((d) => [DAYS.indexOf(d) * 1440 + a, DAYS.indexOf(d) * 1440 + a + len]);
}

const inside = (w: [number, number], x: number) =>
  (x >= w[0] && x < w[1]) || (x + WEEK >= w[0] && x + WEEK < w[1]);

/** Schedule state at week minute x: active schedule, minutes to the end of the block and to the next start. */
export function scheduleState<S extends Pick<ParentalSchedule, 'days' | 'start' | 'stop'>>(
  scheds: S[],
  x: number,
) {
  const ws = scheds.flatMap((s) => windows(s).map((w) => ({ w, s })));
  if (!ws.length) return { active: null, end: null, next: null };
  const active = ws.find((e) => inside(e.w, x))?.s ?? null;
  let from = 0;
  if (active) {
    let cur = x;
    let moved = true;
    while (moved && cur - x < WEEK) {
      moved = false;
      for (const e of ws) {
        const pos = cur % WEEK;
        const left = inside(e.w, pos) ? (pos >= e.w[0] ? e.w[1] - pos : e.w[1] - pos - WEEK) : 0;
        if (left > 0) {
          cur += left;
          moved = true;
        }
      }
    }
    if (cur - x >= WEEK) return { active, end: null, next: null };
    from = cur - x;
  }
  let next: number | null = null;
  for (const e of ws) {
    let d = (((e.w[0] - (x + from)) % WEEK) + WEEK) % WEEK;
    if (d === 0) d = WEEK;
    if (next === null || d < next) next = d;
  }
  return { active, end: active ? from : null, next: next === null ? null : from + next };
}

const pauseActive = (o: { paused: boolean; pause_until?: number }, now: number) =>
  o.paused && (o.pause_until === undefined || now < o.pause_until);

/** `orbo.parental status` at Unix time `now` (seconds), in the demo's Paris time. */
export function status(raw: UciConfig | undefined, now: number, timezone: string): ParentalStatus {
  const cfg = parse(raw);
  const local = now + parisOffset(now * 1000);
  const day = Math.floor(local / 86400);
  const x = (((day + 4) % 7) * 1440 + Math.floor((local % 86400) / 60)) % WEEK;
  const base = now - (local % 60);
  const at = (m: number | null) => (m === null ? undefined : base + m * 60);
  const blocked = new Set<string>();
  const groups: ParentalGroup[] = cfg.groups.map((g) => {
    const schedules = cfg.schedules.filter((s) => s.group === g.id);
    const ss = scheduleState(
      schedules.filter((s) => s.enabled),
      x,
    );
    const state: ParentalState = { blocked: false };
    if (g.enabled) {
      if (pauseActive(g, now)) {
        state.blocked = true;
        state.reason = 'pause';
        if (g.pause_until) state.until = g.pause_until;
      } else if (ss.active) {
        state.blocked = true;
        state.reason = 'schedule';
        state.schedule = ss.active.id;
        if (ss.end !== null) state.until = at(ss.end);
      }
      if (ss.next !== null) state.next_pause = at(ss.next);
    }
    if (state.blocked) g.macs.forEach((m) => blocked.add(m));
    return { ...g, dns_tag: dnsTag(g.id), schedules, state };
  });
  const devices: ParentalDevice[] = cfg.devices.map(({ id: _id, ...d }) => {
    const state: ParentalState = { blocked: pauseActive(d, now) };
    if (state.blocked) {
      state.reason = 'pause';
      if (d.pause_until) state.until = d.pause_until;
      blocked.add(d.mac);
    }
    return { ...d, groups: cfg.groups.filter((g) => g.macs.includes(d.mac)).map((g) => g.id), state };
  });
  const dns: ParentalDnsHook[] = cfg.groups
    .filter((g) => g.enabled && g.filter !== 'off' && g.macs.length)
    .map((g) => ({ group: g.id, tag: dnsTag(g.id), filter: g.filter, macs: [...g.macs] }));
  return {
    now,
    timezone,
    groups,
    devices,
    blocked: [...blocked].sort(),
    dns,
    cron: cronCount(cfg, now),
    synced_at: now,
  };
}

/** How many crontab lines the router would have (distinct transition times, pause ends). */
function cronCount(cfg: Cfg, now: number): number {
  const on = new Set(cfg.groups.filter((g) => g.enabled && g.macs.length).map((g) => g.id));
  const times = new Set<number>();
  for (const s of cfg.schedules)
    if (s.enabled && on.has(s.group))
      for (const w of windows(s)) for (const m of w) times.add((m % WEEK) % 1440);
  const once = new Set<number>();
  for (const g of cfg.groups)
    if (on.has(g.id) && g.paused && (g.pause_until ?? 0) > now) once.add(g.pause_until!);
  for (const d of cfg.devices) if (d.paused && (d.pause_until ?? 0) > now) once.add(d.pause_until!);
  return times.size + once.size;
}

/* ── validation ─────────────────────────────────────────────────────── */

export function checkGroup(g: ParentalGroupInput | undefined): Fields | null {
  if (!g || typeof g !== 'object') return { group: 'required' };
  const f: Fields = {};
  if (g.id !== undefined && (typeof g.id !== 'string' || !ID.test(g.id))) f['group.id'] = 'bad-name';
  if (!isName(g.name)) f['group.name'] = g.name === undefined || g.name === '' ? 'required' : 'bad-value';
  if (!Array.isArray(g.macs)) f['group.macs'] = 'required';
  else if (g.macs.length > MAX_MACS) f['group.macs'] = 'too-many';
  else {
    const seen = new Set<string>();
    g.macs.forEach((m, i) => {
      const n = normMac(m);
      if (!n) f[`group.macs.${i}`] = 'bad-value';
      else if (seen.has(n)) f[`group.macs.${i}`] = 'exists';
      else seen.add(n);
    });
  }
  if (g.filter !== undefined && !FILTERS.includes(g.filter)) f['group.filter'] = 'bad-value';
  if (g.enabled !== undefined && typeof g.enabled !== 'boolean') f['group.enabled'] = 'bad-value';
  return Object.keys(f).length ? f : null;
}

export function checkSchedule(s: ParentalScheduleInput | undefined): Fields | null {
  if (!s || typeof s !== 'object') return { schedule: 'required' };
  const f: Fields = {};
  if (s.id !== undefined && (typeof s.id !== 'string' || !ID.test(s.id))) f['schedule.id'] = 'bad-name';
  if (typeof s.group !== 'string' || !s.group) f['schedule.group'] = 'required';
  else if (!ID.test(s.group)) f['schedule.group'] = 'bad-name';
  if (!isName(s.name)) f['schedule.name'] = s.name === undefined || s.name === '' ? 'required' : 'bad-value';
  if (!Array.isArray(s.days) || !s.days.length) f['schedule.days'] = 'required';
  else s.days.forEach((d, i) => !DAYS.includes(d) && (f[`schedule.days.${i}`] = 'bad-value'));
  for (const k of ['start', 'stop'] as const)
    if (minutes(s[k]) === null) f[`schedule.${k}`] = s[k] === undefined ? 'required' : 'bad-value';
  if (s.enabled !== undefined && typeof s.enabled !== 'boolean') f['schedule.enabled'] = 'bad-value';
  return Object.keys(f).length ? f : null;
}

export function checkTarget(
  a: { group?: string; mac?: string; minutes?: number },
  pause: boolean,
): Fields | null {
  const f: Fields = {};
  const g = typeof a.group === 'string' && a.group.length > 0;
  const m = typeof a.mac === 'string' && a.mac.length > 0;
  if (g === m) f[g ? 'mac' : 'group'] = g ? 'bad-value' : 'required';
  else if (g && !ID.test(a.group!)) f.group = 'bad-name';
  else if (m && !normMac(a.mac)) f.mac = 'bad-value';
  if (
    pause &&
    a.minutes !== undefined &&
    (!Number.isInteger(a.minutes) || a.minutes < 0 || a.minutes > MAX_PAUSE)
  )
    f.minutes = 'out-of-range';
  return Object.keys(f).length ? f : null;
}

/* ── staged ops ─────────────────────────────────────────────────────── */

const secOf = (raw: UciConfig, id: string | undefined, t: string) =>
  id !== undefined && raw[id]?.['.type'] === t ? raw[id] : undefined;
const count = (raw: UciConfig, t: string) => Object.values(raw).filter((s) => s['.type'] === t).length;

export function groupOps(raw: UciConfig, g: ParentalGroupInput): Built {
  const macs = g.macs.map((m) => normMac(m)!);
  const values: Record<string, UciValue> = {
    name: g.name.trim(),
    enabled: g.enabled === false ? '0' : '1',
    filter: g.filter ?? 'off',
  };
  if (macs.length) values.mac = macs;
  if (g.id !== undefined) {
    const cur = secOf(raw, g.id, 'group');
    if (!cur) return [null, { 'group.id': 'not-found' }];
    const ops: ChangeOp[] = [{ op: 'set', config: CONFIG, section: g.id, values }];
    if (!macs.length && cur.mac !== undefined)
      ops.push({ op: 'delete', config: CONFIG, section: g.id, options: ['mac'] });
    return [ops, `Parental group ${values.name as string}`];
  }
  if (count(raw, 'group') >= MAX_GROUPS) return [null, { group: 'too-many' }];
  const id = uniqueId(raw, slug(g.name) || 'group');
  return [
    [{ op: 'add', config: CONFIG, type: 'group', name: id, values }],
    `Parental group ${values.name as string}`,
  ];
}

export function deleteGroupOps(raw: UciConfig, id: string): Built {
  const g = secOf(raw, id, 'group');
  if (!g) return [null, { id: 'not-found' }];
  const ops: ChangeOp[] = Object.values(raw)
    .filter((s) => s['.type'] === 'schedule' && s.group === id)
    .map((s) => ({ op: 'delete', config: CONFIG, section: s['.name'] }));
  ops.push({ op: 'delete', config: CONFIG, section: id });
  return [ops, `Delete parental group ${opt(g, 'name') ?? id}`];
}

export function scheduleOps(raw: UciConfig, s: ParentalScheduleInput): Built {
  if (!secOf(raw, s.group, 'group')) return [null, { 'schedule.group': 'not-found' }];
  const values: Record<string, UciValue> = {
    group: s.group,
    name: s.name.trim(),
    enabled: s.enabled === false ? '0' : '1',
    day: DAYS.filter((d) => s.days.includes(d)),
    start: s.start,
    stop: s.stop,
  };
  const label = `Schedule ${values.name as string}`;
  if (s.id !== undefined) {
    if (!secOf(raw, s.id, 'schedule')) return [null, { 'schedule.id': 'not-found' }];
    return [[{ op: 'set', config: CONFIG, section: s.id, values }], label];
  }
  if (count(raw, 'schedule') >= MAX_SCHEDULES) return [null, { schedule: 'too-many' }];
  const id = uniqueId(raw, `${s.group}_${slug(s.name) || 'schedule'}`.slice(0, 32));
  return [[{ op: 'add', config: CONFIG, type: 'schedule', name: id, values }], label];
}

export function deleteScheduleOps(raw: UciConfig, id: string): Built {
  const s = secOf(raw, id, 'schedule');
  if (!s) return [null, { id: 'not-found' }];
  return [[{ op: 'delete', config: CONFIG, section: id }], `Delete schedule ${opt(s, 'name') ?? id}`];
}

export function pauseOps(
  raw: UciConfig,
  a: { group?: string; mac?: string; minutes?: number },
  pause: boolean,
  now: number,
): Built {
  const values: Record<string, UciValue> = { paused: pause ? '1' : '0' };
  const timed = pause && !!a.minutes && a.minutes > 0;
  const verb = pause ? 'Pause' : 'Resume';
  if (timed) values.pause_until = String(now + a.minutes! * 60);
  if (a.group) {
    const g = secOf(raw, a.group, 'group');
    if (!g) return [null, { group: 'not-found' }];
    const ops: ChangeOp[] = [{ op: 'set', config: CONFIG, section: a.group, values }];
    if (!timed && g.pause_until !== undefined)
      ops.push({ op: 'delete', config: CONFIG, section: a.group, options: ['pause_until'] });
    return [ops, `${verb} ${opt(g, 'name') ?? a.group}`];
  }
  const mac = normMac(a.mac)!;
  const sec = Object.values(raw).find((s) => s['.type'] === 'device' && normMac(s.mac) === mac);
  if (!pause) return [sec ? [{ op: 'delete', config: CONFIG, section: sec['.name'] }] : [], `${verb} ${mac}`];
  if (sec) {
    const ops: ChangeOp[] = [{ op: 'set', config: CONFIG, section: sec['.name'], values }];
    if (!timed && sec.pause_until !== undefined)
      ops.push({ op: 'delete', config: CONFIG, section: sec['.name'], options: ['pause_until'] });
    return [ops, `${verb} ${mac}`];
  }
  if (count(raw, 'device') >= MAX_DEVICES) return [null, { mac: 'too-many' }];
  const id = uniqueId(raw, `dev_${mac.replace(/:/g, '').toLowerCase()}`);
  return [
    [{ op: 'add', config: CONFIG, type: 'device', name: id, values: { mac, ...values } }],
    `${verb} ${mac}`,
  ];
}
