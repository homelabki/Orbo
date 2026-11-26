// Parental controls screen (#57): the caller's view of /etc/config/orbo_parental (committed + staged,
// from `uci get`), device names, the weekly timeline and times in the router's own time zone.
// What the router enforces right now comes from `orbo.parental status` (Page.svelte joins the two).
import type {
  DhcpLease,
  HostHints,
  ParentalDay,
  ParentalFilter,
  ParentalGroupInput,
  ParentalStatus,
  UciConfig,
  UciSection,
} from '$api';
import { t } from '$i18n';

export const DAYS: ParentalDay[] = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
/** Display order of the timeline and the day pickers (the design starts the week on Monday). */
export const WEEK: ParentalDay[] = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];

export interface Group {
  id: string;
  name: string;
  enabled: boolean;
  macs: string[];
  filter: ParentalFilter;
  paused: boolean;
  pause_until?: number;
}

export interface Schedule {
  id: string;
  group: string;
  name: string;
  enabled: boolean;
  days: ParentalDay[];
  start: string;
  stop: string;
}

export interface Override {
  id: string;
  mac: string;
  name?: string;
  paused: boolean;
  pause_until?: number;
}

export interface Model {
  groups: Group[];
  schedules: Schedule[];
  devices: Override[];
}

const MAC = /^[0-9A-Fa-f]{2}([:-][0-9A-Fa-f]{2}){5}$/;
const HHMM = /^([01][0-9]|2[0-3]):([0-5][0-9])$/;

export const normMac = (v: unknown): string | null =>
  typeof v === 'string' && MAC.test(v.trim()) ? v.trim().replace(/-/g, ':').toUpperCase() : null;

const list = (v: unknown): string[] => (Array.isArray(v) ? v : typeof v === 'string' ? v.split(/\s+/) : []);
const str = (s: UciSection, k: string): string | undefined =>
  typeof s[k] === 'string' && s[k] !== '' ? (s[k] as string) : undefined;
const secs = (v: string | undefined): number | undefined =>
  v && /^[0-9]+$/.test(v) && Number(v) > 0 ? Number(v) : undefined;

export function minutesOf(v: string): number | null {
  const m = HHMM.exec(v);
  return m ? Number(m[1]) * 60 + Number(m[2]) : null;
}

/** The model of `uci get orbo_parental` (the caller's view), in config order. */
export function parse(raw: UciConfig | undefined): Model {
  const all = Object.values(raw ?? {}).sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));
  const out: Model = { groups: [], schedules: [], devices: [] };
  for (const s of all) {
    const type = s['.type'];
    if (type === 'group') {
      const macs: string[] = [];
      for (const m of list(s.mac)) {
        const n = normMac(m);
        if (n && !macs.includes(n)) macs.push(n);
      }
      const paused = str(s, 'paused') === '1';
      const until = secs(str(s, 'pause_until'));
      out.groups.push({
        id: s['.name'],
        name: str(s, 'name') ?? s['.name'],
        enabled: str(s, 'enabled') !== '0',
        macs,
        filter: str(s, 'filter') === 'adult' ? 'adult' : 'off',
        paused,
        ...(paused && until ? { pause_until: until } : {}),
      });
    } else if (type === 'schedule') {
      const start = str(s, 'start') ?? '';
      const stop = str(s, 'stop') ?? '';
      const days = DAYS.filter((d) => list(s.day).includes(d));
      if (minutesOf(start) === null || minutesOf(stop) === null || !days.length) continue;
      out.schedules.push({
        id: s['.name'],
        group: str(s, 'group') ?? '',
        name: str(s, 'name') ?? s['.name'],
        enabled: str(s, 'enabled') !== '0',
        days,
        start,
        stop,
      });
    } else if (type === 'device') {
      const mac = normMac(s.mac);
      if (!mac || out.devices.some((d) => d.mac === mac)) continue;
      const paused = str(s, 'paused') === '1';
      const until = secs(str(s, 'pause_until'));
      out.devices.push({
        id: s['.name'],
        mac,
        paused,
        ...(str(s, 'name') ? { name: str(s, 'name') } : {}),
        ...(paused && until ? { pause_until: until } : {}),
      });
    }
  }
  const ids = new Set(out.groups.map((g) => g.id));
  out.schedules = out.schedules.filter((s) => ids.has(s.group));
  return out;
}

/** The input `setGroup` replaces a group with, with `patch` on top. */
export const groupInput = (g: Group, patch: Partial<ParentalGroupInput> = {}): ParentalGroupInput => ({
  id: g.id,
  name: g.name,
  macs: g.macs,
  enabled: g.enabled,
  filter: g.filter,
  ...patch,
});

/* ── devices ─────────────────────────────────────────────────────────── */

export interface Known {
  mac: string;
  name: string;
  ip?: string;
  /** Has a DHCP lease now. */
  online: boolean;
}

/** Every device the router knows (leases, host hints) plus the ones the parental config names. */
export function known(
  leases: DhcpLease[] | undefined,
  hints: HostHints | undefined,
  model: Model,
): Map<string, Known> {
  const out = new Map<string, Known>();
  for (const l of leases ?? []) {
    const mac = normMac(l.macaddr);
    if (!mac) continue;
    out.set(mac, { mac, name: l.hostname || mac, ip: l.ipaddr, online: true });
  }
  for (const [m, h] of Object.entries(hints ?? {})) {
    const mac = normMac(m);
    if (!mac) continue;
    const k = out.get(mac);
    out.set(mac, {
      mac,
      name: k?.name && k.name !== mac ? k.name : h.name || mac,
      ip: k?.ip ?? h.ipaddrs?.[0],
      online: k?.online ?? false,
    });
  }
  for (const d of model.devices) {
    const k = out.get(d.mac);
    out.set(d.mac, { mac: d.mac, ip: k?.ip, online: k?.online ?? false, name: d.name ?? k?.name ?? d.mac });
  }
  for (const g of model.groups)
    for (const mac of g.macs) if (!out.has(mac)) out.set(mac, { mac, name: mac, online: false });
  return out;
}

/* ── time in the router's zone ───────────────────────────────────────── */

export interface Local {
  /** 0 = Sunday. */
  day: number;
  /** Minutes since local midnight. */
  minute: number;
  /** Local calendar date, `YYYY-MM-DD`. */
  date: string;
}

const formats = new Map<string, Intl.DateTimeFormat>();

function format(zone: string | undefined): Intl.DateTimeFormat {
  const k = zone ?? '';
  let f = formats.get(k);
  if (!f) {
    const o: Intl.DateTimeFormatOptions = {
      weekday: 'short',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      hourCycle: 'h23',
    };
    try {
      f = new Intl.DateTimeFormat('en-US', { ...o, timeZone: zone });
    } catch {
      f = new Intl.DateTimeFormat('en-US', o); // unknown zone name: the browser's own zone
    }
    formats.set(k, f);
  }
  return f;
}

const WEEKDAY: Record<string, number> = { Sun: 0, Mon: 1, Tue: 2, Wed: 3, Thu: 4, Fri: 5, Sat: 6 };

/** Unix seconds `ts` on the router's wall clock (`zone`: `system.@system[0].zonename`). */
export function local(ts: number, zone?: string): Local {
  const p: Record<string, string> = {};
  for (const x of format(zone).formatToParts(new Date(ts * 1000))) p[x.type] = x.value;
  const hour = Number(p.hour) % 24;
  return {
    day: WEEKDAY[p.weekday ?? 'Sun'] ?? 0,
    minute: hour * 60 + Number(p.minute),
    date: `${p.year}-${p.month}-${p.day}`,
  };
}

export const hhmm = (m: number) =>
  `${String(Math.floor(m / 60) % 24).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`;

/** "tonight at 21:00", "today at 15:00", "tomorrow at 07:00", "on Monday at 21:00". */
export function when(ts: number, now: number, zone?: string): string {
  const a = local(ts, zone);
  const n = local(now, zone);
  const time = hhmm(a.minute);
  if (a.date === n.date)
    return t(a.minute >= 17 * 60 ? 'parental.when.tonight' : 'parental.when.today', { time });
  if (a.date === local(now + 86400, zone).date) return t('parental.when.tomorrow', { time });
  if (ts - now < 7 * 86400)
    return t('parental.when.day', { day: t(`parental.day.long.${DAYS[a.day]}`), time });
  return t('parental.when.date', { date: a.date, time });
}

/* ── schedules ───────────────────────────────────────────────────────── */

/** "Sun–Thu", "Every day", "Mon, Wed, Fri" (a run can wrap past Saturday: "Fri–Sun"). */
export function dayRange(days: ParentalDay[]): string {
  const idx = DAYS.map((d, i) => (days.includes(d) ? i : -1)).filter((i) => i >= 0);
  const short = (i: number) => t(`parental.day.${DAYS[i]}`);
  if (idx.length === 7) return t('parental.days.all');
  if (idx.length === 0) return '';
  // A single circular run: exactly one selected day whose previous day is not selected.
  const starts = idx.filter((i) => !idx.includes((i + 6) % 7));
  if (starts.length === 1 && idx.length >= 2) {
    const first = starts[0]!;
    return `${short(first)}–${short((first + idx.length - 1) % 7)}`;
  }
  // Monday-first order for lists.
  return WEEK.filter((d) => days.includes(d))
    .map((d) => short(DAYS.indexOf(d)))
    .join(', ');
}

export const scheduleWhen = (s: Pick<Schedule, 'days' | 'start' | 'stop'>) =>
  `${dayRange(s.days)} · ${s.start}–${s.stop}`;

export interface Block {
  /** Minutes since midnight, [from, to). */
  from: number;
  to: number;
  label: string;
  /** The label sits at the end (a block that started the day before). */
  end: boolean;
}

/** Offline blocks per day (0 = Sunday) for the enabled schedules; overnight windows spill into the next day. */
export function blocks(schedules: Schedule[]): Block[][] {
  const raw: [number, number][][] = DAYS.map(() => []);
  for (const s of schedules) {
    if (!s.enabled) continue;
    const a = minutesOf(s.start)!;
    const b = minutesOf(s.stop)!;
    for (const d of s.days) {
      const i = DAYS.indexOf(d);
      if (b > a) raw[i]!.push([a, b]);
      else {
        raw[i]!.push([a, 1440]);
        if (b > 0) raw[(i + 1) % 7]!.push([0, b]);
      }
    }
  }
  return raw.map((segs) => {
    const sorted = segs.sort((x, y) => x[0] - y[0]);
    const merged: [number, number][] = [];
    for (const s of sorted) {
      const last = merged[merged.length - 1];
      if (last && s[0] <= last[1]) last[1] = Math.max(last[1], s[1]);
      else merged.push([s[0], s[1]]);
    }
    return merged.map(([from, to]) => {
      if (from === 0 && to === 1440) return { from, to, label: t('parental.timeline.allDay'), end: false };
      if (from === 0) return { from, to, label: t('parental.timeline.until', { time: hhmm(to) }), end: true };
      return { from, to, label: hhmm(from), end: false };
    });
  });
}

/** The timeline's text alternative: "Offline Mon 00:00–07:00 and 21:00–24:00, …". */
export function timelineText(days: Block[][]): string {
  const parts = WEEK.map((d) => {
    const b = days[DAYS.indexOf(d)]!;
    if (!b.length) return null;
    const spans = b.map((x) => `${hhmm(x.from)}–${x.to === 1440 ? '24:00' : hhmm(x.to)}`);
    return `${t(`parental.day.long.${d}`)} ${spans.join(t('parental.timeline.and'))}`;
  }).filter((x) => x !== null);
  return parts.length ? t('parental.timeline.aria', { list: parts.join('; ') }) : t('parental.timeline.none');
}

/* ── state ───────────────────────────────────────────────────────────── */

export type Tone = 'success' | 'warning' | 'info' | 'neutral';

export interface GroupView {
  /** What the router enforces now (absent: the group is not applied yet). */
  state?: ParentalStatus['groups'][number]['state'];
  scheduleName?: string;
  tone: Tone;
  badge: string;
}

export function groupView(g: Group, status: ParentalStatus | undefined, model: Model): GroupView {
  const st = status?.groups.find((x) => x.id === g.id)?.state;
  if (!status || !st) return { tone: 'neutral', badge: t('parental.badge.new') };
  if (!g.enabled) return { state: st, tone: 'neutral', badge: t('parental.badge.off') };
  const scheduleName = st.schedule
    ? (model.schedules.find((s) => s.id === st.schedule)?.name ?? st.schedule)
    : undefined;
  if (st.blocked && st.reason === 'pause')
    return { state: st, tone: 'warning', badge: t('parental.badge.paused') };
  if (st.blocked) return { state: st, scheduleName, tone: 'info', badge: t('parental.badge.offline') };
  return { state: st, tone: 'success', badge: t('parental.badge.online') };
}

/** The screen's headline for the first group (a paused or offline group wins). */
export function headline(
  groups: Group[],
  status: ParentalStatus | undefined,
  model: Model,
  zone?: string,
): { title: string; tone: Tone; badge: string } {
  if (!groups.length)
    return { title: t('parental.head.empty'), tone: 'neutral', badge: t('parental.badge.none') };
  const views = groups.map((g) => ({ g, v: groupView(g, status, model) }));
  const pick =
    views.find((x) => x.g.enabled && x.v.state?.blocked) ?? views.find((x) => x.g.enabled) ?? views[0]!;
  const { g, v } = pick;
  const now = status?.now ?? Math.floor(Date.now() / 1000);
  const st = v.state;
  let title: string;
  if (!g.enabled) title = t('parental.head.off', { name: g.name });
  else if (!st) title = t('parental.head.pending', { name: g.name });
  else if (st.blocked && st.reason === 'pause')
    title = st.until
      ? t('parental.head.pausedUntil', { name: g.name, when: when(st.until, now, zone) })
      : t('parental.head.paused', { name: g.name });
  else if (st.blocked)
    title = st.until
      ? t('parental.head.offlineUntil', {
          name: g.name,
          schedule: v.scheduleName ?? '',
          when: when(st.until, now, zone),
        })
      : t('parental.head.offline', { name: g.name, schedule: v.scheduleName ?? '' });
  else
    title = st.next_pause
      ? t('parental.head.online', { name: g.name, when: when(st.next_pause, now, zone) })
      : t('parental.head.onlineNoPause', { name: g.name });
  return { title, tone: v.tone, badge: v.badge };
}

/** A device's own line in the Devices table. */
export function deviceState(
  mac: string,
  status: ParentalStatus | undefined,
  model: Model,
  online = true,
): { tone: Tone; label: string; paused: boolean } {
  const own = model.devices.find((d) => d.mac === mac);
  if (own?.paused) return { tone: 'warning', label: t('parental.badge.paused'), paused: true };
  if (status?.blocked.includes(mac))
    return { tone: 'info', label: t('parental.badge.offline'), paused: false };
  if (!online) return { tone: 'neutral', label: t('parental.badge.away'), paused: false };
  return { tone: 'success', label: t('parental.badge.online'), paused: false };
}

/* ── advanced details ────────────────────────────────────────────────── */

const quote = (v: string) => `'${v.replace(/'/g, `'\\''`)}'`;

/** /etc/config/orbo_parental as `uci export` prints it. */
export function uciText(raw: UciConfig | undefined): string {
  const all = Object.values(raw ?? {}).sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));
  const out: string[] = [];
  for (const s of all) {
    out.push(`config ${s['.type']}${s['.anonymous'] ? '' : ` ${quote(s['.name'])}`}`);
    for (const [k, v] of Object.entries(s)) {
      if (k.startsWith('.')) continue;
      if (Array.isArray(v)) for (const x of v) out.push(`\tlist ${k} ${quote(String(x))}`);
      else out.push(`\toption ${k} ${quote(String(v))}`);
    }
    out.push('');
  }
  return out.join('\n').trim();
}
