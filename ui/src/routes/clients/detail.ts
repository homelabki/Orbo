// Client detail (#39): pure helpers for the device page. Staging, the week schedule, usage history,
// pending changes and activity times. No Svelte.
import type {
  ApplyStatus,
  ClientDetail,
  ParentalDay,
  ParentalGroup,
  PendingChange,
  Result,
  RouterEvent,
  TrafficSeries,
  UciSection,
} from '$api';
import { t } from '$i18n';
import { describeError } from '$lib/states/describe';

export const mac12 = (mac: string) => mac.replace(/:/g, '').toLowerCase();

/** `#/clients/3c-22-fb-90-11-ae` and other spellings → "3C:22:FB:90:11:AE"; null when not a MAC. */
export function parseMac(s: string): string | null {
  let raw = s;
  try {
    raw = decodeURIComponent(s);
  } catch {
    // keep as is
  }
  const hex = raw.trim().replace(/[:.-]/g, '').toUpperCase();
  return /^[0-9A-F]{12}$/.test(hex) ? hex.match(/../g)!.join(':') : null;
}

/** Message for a failed stage (fixed IP, block, limit), or null on success. Field codes come separately. */
export function stageError(r: Result<ApplyStatus>): string | null {
  if (r.ok) return null;
  if (r.error.kind === 'conflict') return t('apply.conflict.stage');
  if (r.error.kind === 'invalid' && r.error.fields && Object.keys(r.error.fields).length) return null;
  const d = describeError(r.error);
  return `${d.reason} ${d.fix}`;
}

/** Field error text for a `fields` code of `orbo.clients` ("out-of-range", "exists", …). */
export const fieldText = (field: 'ip' | 'mac' | 'down' | 'up' | 'name', code: string | undefined) =>
  code ? t(`clients.err.${field}.${code}`) : undefined;

export function fieldsOf(r: Result<unknown>): Record<string, string> {
  return !r.ok && r.error.fields ? r.error.fields : {};
}

/** Which parts of this device have staged changes that are not applied yet. */
export function pendingParts(
  changes: PendingChange[] | null,
  c: Pick<ClientDetail, 'mac' | 'sections'>,
): { fixed: boolean; block: boolean; limit: boolean } {
  const m = mac12(c.mac);
  const host = new Set([c.sections.host, `orbo_${m}`].filter(Boolean));
  const block = new Set([...(c.sections.block ?? []), `orbo_block_${m}`]);
  const limit = new Set([c.sections.limit, `orbo_limit_${m}`].filter(Boolean));
  const has = (cfg: string, set: Set<string | undefined>) =>
    !!changes?.some((x) => x.config === cfg && set.has(x.section));
  return { fixed: has('dhcp', host), block: has('firewall', block), limit: has('firewall', limit) };
}

// ── schedule ──────────────────────────────────────────────────────────────

/** Display order of the week (Monday first, like the board). */
export const WEEK: ParentalDay[] = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
const ORDER: ParentalDay[] = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];

const hours = (hhmm: string) => {
  const [h, m] = hhmm.split(':').map(Number);
  return (h ?? 0) + (m ?? 0) / 60;
};

/** Offline blocks per day in hours [from, to), from the group's enabled schedules. Overnight windows wrap. */
export function weekBlocks(group: Pick<ParentalGroup, 'schedules'>): Record<ParentalDay, [number, number][]> {
  const out = Object.fromEntries(ORDER.map((d) => [d, []])) as unknown as Record<
    ParentalDay,
    [number, number][]
  >;
  for (const s of group.schedules) {
    if (!s.enabled) continue;
    const a = hours(s.start),
      b = hours(s.stop);
    for (const d of s.days) {
      if (b > a) out[d].push([a, b]);
      else {
        if (a < 24) out[d].push([a, 24]);
        if (b > 0) out[ORDER[(ORDER.indexOf(d) + 1) % 7]!].push([0, b]);
      }
    }
  }
  for (const d of ORDER) out[d].sort((x, y) => x[0] - y[0]);
  return out;
}

// ── usage history ─────────────────────────────────────────────────────────

/** Last `days` daily buckets of a 30-day client series, in GB, with day labels ("Mon 16", …, "Today"). */
export function usageDays(
  s: TrafficSeries,
  days: 7 | 30,
): { down: number[]; up: number[]; labels: string[]; totalDown: number; totalUp: number; busiest?: string } {
  const n = Math.min(days, s.down.length);
  const from = s.down.length - n;
  const down = s.down.slice(from).map((b) => b / 1e9);
  const up = s.up.slice(from).map((b) => b / 1e9);
  const dayLabel = (i: number) => {
    if (i === n - 1) return t('clients.detail.today');
    const d = new Date((s.start + (from + i) * s.step) * 1000 + 12 * 3600_000);
    return d.toLocaleDateString(undefined, { weekday: 'short', day: 'numeric' });
  };
  const labels = down.map((_, i) => dayLabel(i));
  let best = -1;
  down.forEach((v, i) => {
    if (i < n - 1 && (best < 0 || v + up[i]! > down[best]! + up[best]!)) best = i;
  });
  const busiest =
    best >= 0 && down[best]! + up[best]! > 0
      ? new Date((s.start + (from + best) * s.step) * 1000 + 12 * 3600_000).toLocaleDateString(undefined, {
          weekday: 'long',
        })
      : undefined;
  return {
    down,
    up,
    labels,
    totalDown: s.down.slice(from).reduce((a, b) => a + b, 0),
    totalUp: s.up.slice(from).reduce((a, b) => a + b, 0),
    ...(busiest ? { busiest } : {}),
  };
}

/** Labels to show under the chart: at most `max`, always the first and last. */
export function sparseLabels(labels: string[], max = 7): string[] {
  if (labels.length <= max) return labels;
  const step = (labels.length - 1) / (max - 1);
  return Array.from({ length: max }, (_, i) => labels[Math.round(i * step)]!);
}

// ── activity ──────────────────────────────────────────────────────────────

/** "13:52" today, "Yesterday", else "14 Aug". `now` and `ts` in seconds. */
export function when(ts: number, now: number): string {
  const d = new Date(ts * 1000);
  const today = new Date(now * 1000);
  const sameDay = (a: Date, b: Date) => a.toDateString() === b.toDateString();
  if (sameDay(d, today))
    return d.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', hour12: false });
  const y = new Date(today);
  y.setDate(y.getDate() - 1);
  if (sameDay(d, y)) return t('clients.detail.yesterday');
  return d.toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
}

export const eventText = (e: RouterEvent) => t(e.key, e.params);

/** UCI text of one section, as in /etc/config (Advanced details). */
export function uciText(s: UciSection | undefined): string {
  if (!s) return '';
  const q = (v: string) => `'${v.replace(/'/g, `'\\''`)}'`;
  const head = `config ${s['.type']}${s['.anonymous'] ? '' : ` ${q(s['.name'])}`}`;
  const lines = Object.entries(s)
    .filter(([k]) => !k.startsWith('.'))
    .flatMap(([k, v]) =>
      Array.isArray(v) ? v.map((x) => `\tlist ${k} ${q(String(x))}`) : [`\toption ${k} ${q(String(v))}`],
    );
  return [head, ...lines].join('\n');
}

/** "1st", "2nd", "3rd", "4th" … for "3rd busiest today". */
export function ordinal(n: number): string {
  const s = n % 100;
  // `first` is n = 1 alone: French says 1er but 21e (#173).
  const k =
    n === 1
      ? 'first'
      : s >= 11 && s <= 13
        ? 'th'
        : n % 10 === 1
          ? 'st'
          : n % 10 === 2
            ? 'nd'
            : n % 10 === 3
              ? 'rd'
              : 'th';
  return t(`clients.ordinal.${k}`, { n });
}
