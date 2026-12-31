// change history (#399): the demo's `orbo.history`, following router/lib/orbo/history.uc in short (section
// names are stable here, so nothing has to be found again). Three seeded entries agree with the demo home
// and with the seeded backups (./backups.ts): a port forward, a change made in LuCI, the Guest Wi-Fi.
import type {
  ChangeOp,
  HistoryChange,
  HistoryEntry,
  HistoryPage,
  UciConfig,
  UciSection,
  UciValue,
  UndoReason,
} from '../api/types';
import { idOf } from './backups';
import type { ChangeSet, Configs } from './uci';

export const HIDDEN = '(hidden)';
/** The router hides every option it does not know to be harmless; the demo only has these. */
const SECRET = /key|pass|pwd|psk|secret|token|pin|hash|auth|user/;
const isSecret = (o: string) => SECRET.test(o) && o !== 'public_key';
const MAX = 60;

type Stored = Omit<HistoryEntry, 'undo'>;

export interface MockHistory {
  kept?: Stored[];
  /** The copy taken when the change set waiting for Keep was applied. */
  backup?: string;
}

const own = (s: UciSection) => Object.entries(s).filter(([o]) => !o.startsWith('.')) as [string, UciValue][];
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);
const show = (o: string, v: UciValue) => (isSecret(o) ? HIDDEN : v);
const order = (c: UciConfig | undefined) =>
  Object.values(c ?? {})
    .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0))
    .map((s) => s['.name']);

function section(config: string, s: UciSection): HistoryChange {
  const c: HistoryChange = { config, change: 'changed', section: s['.name'], type: s['.type'] };
  if (s['.anonymous']) {
    c.anonymous = true;
    if (typeof s.name === 'string') c.name = s.name;
  }
  return c;
}

/** What differs between two configurations, as the router records it. */
export function diff(before: Configs, after: Configs, sets: ChangeSet[] = []): HistoryChange[] {
  const labels = new Map<string, string>();
  for (const set of sets)
    for (const op of set.ops)
      if (set.label && op.op !== 'order')
        labels.set(`${op.config}.${op.op === 'add' ? op.name : op.section}`, set.label);
  const out: HistoryChange[] = [];
  const whole = (s: UciSection) => Object.fromEntries(own(s).map(([o, v]) => [o, show(o, v)]));
  for (const config of Object.keys(after).sort()) {
    const a = before[config] ?? {};
    const b = after[config] ?? {};
    const push = (c: HistoryChange) => {
      const label = labels.get(`${config}.${c.section}`);
      out.push(label ? { ...c, label } : c);
    };
    for (const n of order(a))
      if (!b[n]) push({ ...section(config, a[n]!), change: 'removed', values: whole(a[n]!) });
    for (const n of order(b)) {
      const s = b[n]!;
      const p = a[n];
      if (!p) {
        push({ ...section(config, s), change: 'added', values: whole(s) });
        continue;
      }
      for (const o of new Set([...own(p), ...own(s)].map(([k]) => k))) {
        const x = p[o] as UciValue | undefined;
        const y = s[o] as UciValue | undefined;
        if (same(x, y)) continue;
        push({
          ...section(config, s),
          option: o,
          change: x === undefined ? 'added' : y === undefined ? 'removed' : 'changed',
          ...(x === undefined ? {} : { before: show(o, x) }),
          ...(y === undefined ? {} : { after: show(o, y) }),
        });
      }
    }
    const was = order(a).filter((n) => b[n]);
    if (
      !same(
        was,
        order(b).filter((n) => a[n]),
      )
    )
      out.push({ config, change: 'moved' });
  }
  return out;
}

export function record(
  st: MockHistory,
  before: Configs,
  after: Configs,
  sets: ChangeSet[],
  user: string,
  t: number,
): void {
  const changes = diff(before, after, sets);
  const backup = st.backup;
  delete st.backup;
  if (!changes.length) return;
  const kept = (st.kept ??= []);
  kept.push({
    id: (kept.at(-1)?.id ?? 3) + 1,
    time: Math.floor(t / 1000),
    source: 'orbo',
    user,
    labels: [...new Set(sets.map((s) => s.label).filter((l): l is string => !!l))].slice(0, 5),
    count: changes.length,
    changes,
    ...(backup ? { backup } : {}),
  });
  if (kept.length > MAX) kept.splice(0, kept.length - MAX);
}

/** `daysAgo` at h:m, local time (the seeded backups use the same moments). */
function at(start: number, daysAgo: number, h: number, m: number): number {
  const d = new Date(start - daysAgo * 86_400_000);
  return d.setHours(h, m, 0, 0);
}

function seeded(start: number, cfg: Configs): Stored[] {
  const nas = Object.values(cfg.firewall ?? {}).find((s) => s.name === 'NAS photos')!;
  const wifi = at(start, 3, 18, 40);
  const fwd = at(start, 1, 21, 12);
  const guest = ['guest_2g', 'guest_5g'].flatMap((n): HistoryChange[] => {
    const base = { ...section('wireless', cfg.wireless![n]!), label: 'Wi-Fi' };
    return [
      { ...base, option: 'ssid', before: 'Orbo-Visitors', after: 'Orbo-Guest' },
      { ...base, option: 'key', before: HIDDEN, after: HIDDEN },
    ];
  });
  const e = (id: number, ms: number, label: string, changes: HistoryChange[]): Stored => ({
    id,
    time: Math.floor(ms / 1000),
    source: 'orbo',
    user: 'root',
    labels: [label],
    count: changes.length,
    changes,
    backup: idOf(ms),
  });
  return [
    e(1, wifi, 'Wi-Fi', guest),
    { id: 2, time: Math.floor(at(start, 2, 10, 5) / 1000), source: 'outside', configs: ['system'] },
    e(3, fwd, 'Port forwarding', [
      {
        ...section('firewall', nas),
        label: 'Port forwarding',
        option: 'dest_port',
        before: '5000',
        after: '5001',
      },
    ]),
  ];
}

/** Newest first. */
export function entries(st: MockHistory, start: number, cfg: Configs): Stored[] {
  return [...seeded(start, cfg), ...(st.kept ?? [])].reverse();
}

const sectionOf = (c: HistoryChange) => `${c.config}.${c.section}`;
const touches = (x: HistoryChange, y: HistoryChange) =>
  sectionOf(x) === sectionOf(y) && (!x.option || !y.option || x.option === y.option);
const overlap = (a: Stored, b: Stored) => !!a.changes?.some((x) => b.changes?.some((y) => touches(x, y)));

function reverts(x: HistoryChange, u: HistoryChange): boolean {
  if (sectionOf(x) !== sectionOf(u) || x.option !== u.option || x.change === 'moved') return false;
  if (x.option) return x.before !== HIDDEN && same(x.before, u.after);
  return x.change === 'added'
    ? u.change === 'removed'
    : u.change === 'added' && same(x.values, u.values) && !Object.values(x.values ?? {}).includes(HIDDEN);
}

/** Entries put back by a later one (`by`), and every id of such pairs (`off`). */
function cancelled(list: Stored[]) {
  const by = new Map<number, number>();
  const off = new Set<number>();
  list.forEach((u, i) => {
    if (off.has(u.id) || !u.changes) return;
    for (const e of list.slice(i + 1)) {
      if (off.has(e.id) || !e.changes) continue;
      if (
        e.changes.length === u.changes.length &&
        e.changes.every((x) => u.changes!.some((y) => reverts(x, y)))
      ) {
        by.set(e.id, u.id);
        off.add(e.id).add(u.id);
        return;
      }
      if (overlap(e, u)) return;
    }
  });
  return { by, off };
}

type Plan = { ops: ChangeOp[] } | { reason: UndoReason; by?: number };

/** How to undo entry `id` of `list` (newest first), or why not; null when there is no such entry. */
export function undoPlan(list: Stored[], id: number, cfg: Configs): Plan | null {
  const i = list.findIndex((e) => e.id === id);
  const e = list[i];
  if (!e) return null;
  if (!e.changes) return { reason: 'outside' };
  const { by, off } = cancelled(list);
  const undone = by.get(id);
  if (undone !== undefined) return { reason: 'undone', by: undone };
  for (const c of e.changes) {
    if (c.change === 'moved') return { reason: 'order' };
    if (c.before === HIDDEN || (c.change === 'removed' && Object.values(c.values ?? {}).includes(HIDDEN)))
      return { reason: 'hidden' };
  }
  // The first one after it.
  const later = list
    .slice(0, i)
    .reverse()
    .find((l) => !off.has(l.id) && overlap(e, l));
  if (later) return { reason: 'changed', by: later.id };
  const ops: ChangeOp[] = [];
  for (const c of e.changes) {
    const name = c.section!;
    const s = cfg[c.config]?.[name];
    if (!c.option && c.change === 'removed') {
      if (s) return { reason: 'changed' };
      const values = c.values ?? {};
      ops.push({
        op: 'add',
        config: c.config,
        type: c.type!,
        ...(c.anonymous ? {} : { name }),
        ...(Object.keys(values).length ? { values } : {}),
      });
      continue;
    }
    if (!s) return { reason: 'gone' };
    if (!c.option) {
      if (own(s).length !== Object.keys(c.values ?? {}).length) return { reason: 'changed' };
      ops.push({ op: 'delete', config: c.config, section: name });
    } else {
      if (c.after !== HIDDEN && !same(s[c.option], c.after)) return { reason: 'changed' };
      ops.push(
        c.before === undefined
          ? { op: 'delete', config: c.config, section: name, options: [c.option] }
          : { op: 'set', config: c.config, section: name, values: { [c.option]: c.before } },
      );
    }
  }
  return { ops };
}

export function page(
  list: Stored[],
  cfg: Configs,
  backups: string[],
  o: { before?: number; limit?: number } = {},
): HistoryPage {
  const from = o.before ? list.filter((e) => e.id < o.before!) : list;
  const limit = o.limit || 20;
  return {
    entries: from.slice(0, limit).map((e) => {
      const { backup, ...rest } = e;
      const plan = undoPlan(list, e.id, cfg)!;
      return {
        ...rest,
        ...(backup && backups.includes(backup) ? { backup } : {}),
        undo: 'ops' in plan ? { possible: true } : { possible: false, ...plan },
      };
    }),
    more: from.length > limit,
  };
}
