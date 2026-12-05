// In-memory UCI with a staged delta, the way rpcd keeps one per session: committed configs plus a
// list of staged ops replayed on top. `uci get` returns the replayed view.
import type { ChangeOp, PendingChange, UciConfig, UciSection, UciValue } from '../api/types';
import { anonName } from './fixtures/uci';

export type Configs = Record<string, UciConfig>;

/** A staged op. `add` always carries its section name; generated names are marked anonymous. */
export type StagedOp = ChangeOp & { anonymous?: boolean };

export interface ChangeSet {
  label?: string;
  ops: StagedOp[];
}

const NAME = /^[A-Za-z0-9_]+$/;
/** Section types may contain "-" (`wifi-iface`, `bridge-vlan`), like TYPE in router/lib/orbo/safeapply.uc. */
const TYPE = /^[A-Za-z0-9_-]+$/;

export const cloneConfigs = (c: Configs): Configs => JSON.parse(JSON.stringify(c)) as Configs;

function ordered(cfg: UciConfig): UciSection[] {
  return Object.values(cfg).sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));
}

function reindex(cfg: UciConfig, sections: UciSection[]) {
  for (const k of Object.keys(cfg)) delete cfg[k];
  sections.forEach((s, i) => {
    s['.index'] = i;
    cfg[s['.name']] = s;
  });
}

function isValue(v: unknown): v is UciValue {
  return typeof v === 'string' || (Array.isArray(v) && v.every((x) => typeof x === 'string'));
}

/** Replay change sets on a copy of `base`. Assumes the ops were validated when staged. */
export function replay(base: Configs, sets: ChangeSet[]): Configs {
  const out = cloneConfigs(base);
  for (const set of sets) for (const op of set.ops) applyOp(out, op, {});
  return out;
}

/**
 * Apply one op in place. Structural problems go into `fields` (keyed `config.section[.option]`,
 * values are i18n key suffixes) and the op is skipped. Returns the touched `[config, section]`.
 */
function applyOp(cfgs: Configs, op: StagedOp, fields: Record<string, string>): [string, string] | null {
  const cfg = cfgs[op.config];
  if (!cfg) {
    fields[op.config] = 'unknown-config';
    return null;
  }
  switch (op.op) {
    case 'set': {
      const key = `${op.config}.${op.section}`;
      const s = cfg[op.section];
      if (!s) {
        fields[key] = 'not-found';
        return null;
      }
      let bad = false;
      for (const [opt, v] of Object.entries(op.values ?? {})) {
        if (!NAME.test(opt)) bad = !!(fields[`${key}.${opt}`] = 'invalid-name');
        else if (!isValue(v)) bad = !!(fields[`${key}.${opt}`] = 'invalid-value');
      }
      if (bad) return null;
      for (const [opt, v] of Object.entries(op.values ?? {})) {
        if (v === '' || (Array.isArray(v) && v.length === 0)) delete s[opt];
        else s[opt] = Array.isArray(v) ? [...v] : v;
      }
      return [op.config, op.section];
    }
    case 'add': {
      const name = op.name ?? '';
      const key = `${op.config}.${name}`;
      if (!TYPE.test(op.type)) {
        fields[`${op.config}.${name || op.type}`] = 'invalid-type';
        return null;
      }
      if (!NAME.test(name)) {
        fields[key] = 'invalid-name';
        return null;
      }
      if (cfg[name]) {
        fields[key] = 'exists';
        return null;
      }
      const sections = ordered(cfg);
      const s: UciSection = { '.anonymous': !!op.anonymous, '.type': op.type, '.name': name };
      sections.push(s);
      reindex(cfg, sections);
      if (op.values) {
        const sub: Record<string, string> = {};
        applyOp(cfgs, { op: 'set', config: op.config, section: name, values: op.values }, sub);
        Object.assign(fields, sub);
        if (Object.keys(sub).length) return null;
      }
      return [op.config, name];
    }
    case 'delete': {
      const key = `${op.config}.${op.section}`;
      if (!cfg[op.section]) {
        fields[key] = 'not-found';
        return null;
      }
      if (op.options?.length) {
        for (const opt of op.options) delete cfg[op.section]![opt];
        return [op.config, op.section];
      }
      reindex(
        cfg,
        ordered(cfg).filter((s) => s['.name'] !== op.section),
      );
      return null;
    }
    case 'order': {
      const sections = ordered(cfg);
      for (const [i, name] of op.sections.entries()) {
        const at = sections.findIndex((s) => s['.name'] === name);
        if (at < 0) {
          fields[`${op.config}.${name}`] = 'not-found';
          continue;
        }
        const [s] = sections.splice(at, 1);
        sections.splice(Math.min(i, sections.length), 0, s!);
      }
      reindex(cfg, sections);
      return null;
    }
    default:
      fields[(op as { config: string }).config] = 'invalid-op';
      return null;
  }
}

/* ── semantic checks on the resulting sections ─────────────────────────── */

const IPV4 = /^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/;
const MAC = /^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$/;
const HOSTNAME = /^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/;
const LEASETIME = /^(\d+[smhdw]?|infinite)$/;
const INT = /^\d+$/;

const isIpv4Cidr = (v: string) => {
  const [ip, mask, extra] = v.split('/');
  return (
    extra === undefined && IPV4.test(ip ?? '') && (mask === undefined || (INT.test(mask) && +mask <= 32))
  );
};
const str = (v: unknown) => (typeof v === 'string' ? v : undefined);
const bytes = (s: string) => new TextEncoder().encode(s).length;

/** Error code for one option of a section, or undefined. */
function check(config: string, s: UciSection, opt: string): string | undefined {
  const v = s[opt];
  const t = s['.type'];
  if (v === undefined) return undefined;
  const one = str(v);
  if (config === 'wireless' && t === 'wifi-iface') {
    if (opt === 'ssid')
      return one === undefined || bytes(one) < 1 ? 'required' : bytes(one) > 32 ? 'too-long' : undefined;
    if (opt === 'key') {
      const enc = str(s.encryption) ?? 'none';
      if (enc === 'none' || enc.startsWith('owe')) return undefined;
      if (one === undefined) return 'invalid-value';
      if (/^[0-9A-Fa-f]{64}$/.test(one)) return undefined;
      return one.length < 8 ? 'too-short' : one.length > 63 ? 'too-long' : undefined;
    }
  }
  if (config === 'wireless' && t === 'wifi-device') {
    if (opt === 'channel') return one === 'auto' || (one && INT.test(one)) ? undefined : 'invalid-channel';
    if (opt === 'txpower') return one && INT.test(one) && +one <= 30 ? undefined : 'invalid-value';
  }
  if (config === 'network' && t === 'interface') {
    if (opt === 'ipaddr') {
      const list = Array.isArray(v) ? v : [one ?? ''];
      return list.every(isIpv4Cidr) ? undefined : 'invalid-ip';
    }
    if (opt === 'netmask' || opt === 'gateway') return one && IPV4.test(one) ? undefined : 'invalid-ip';
    if (opt === 'metric' || opt === 'mtu') return one && INT.test(one) ? undefined : 'not-a-number';
  }
  if (config === 'dhcp') {
    if (opt === 'start' || opt === 'limit') return one && INT.test(one) ? undefined : 'not-a-number';
    if (opt === 'leasetime') return one && LEASETIME.test(one) ? undefined : 'invalid-leasetime';
    if (t === 'host' && opt === 'ip') return one && IPV4.test(one) ? undefined : 'invalid-ip';
    if (t === 'host' && opt === 'mac') {
      const list = Array.isArray(v) ? v : (one ?? '').split(/\s+/);
      return list.every((m) => MAC.test(m)) ? undefined : 'invalid-mac';
    }
  }
  if (config === 'system' && t === 'system' && opt === 'hostname')
    return one && HOSTNAME.test(one) ? undefined : 'invalid-hostname';
  if (config === 'firewall' && /^(src_dport|dest_port)$/.test(opt)) {
    const ok = (one ?? '').split(/[\s-]+/).every((p) => INT.test(p) && +p >= 1 && +p <= 65535);
    return ok ? undefined : 'invalid-port';
  }
  return undefined;
}

export interface StageResult {
  ok: boolean;
  ops: StagedOp[];
  fields: Record<string, string>;
}

/**
 * Validate a change set against `current` (committed + already staged). All or nothing: on any
 * error, `ok` is false and nothing should be kept. `newName` names anonymous `add`s.
 */
export function stageOps(
  current: Configs,
  ops: ChangeOp[],
  newName: (config: string, type: string) => string,
): StageResult {
  const work = cloneConfigs(current);
  const fields: Record<string, string> = {};
  const staged: StagedOp[] = [];
  const touched = new Map<string, Set<string>>();
  if (!Array.isArray(ops) || ops.length === 0) return { ok: false, ops: [], fields: { ops: 'required' } };
  for (const [i, raw] of ops.entries()) {
    // wwan band (#286): like orbo.apply stage, a wireless `device` must name a section that exists.
    const dev =
      (raw.op === 'set' || raw.op === 'add') && raw.config === 'wireless' ? raw.values?.device : undefined;
    if (typeof dev === 'string' && dev && Object.keys(current.wireless ?? {}).length && !work.wireless?.[dev])
      fields[`ops.${i}.values.device`] = 'not-found';
    const op: StagedOp =
      raw.op === 'add' && !raw.name
        ? { ...raw, name: newName(raw.config, raw.type), anonymous: true }
        : { ...raw };
    const hit = applyOp(work, op, fields);
    staged.push(op);
    if (hit && (op.op === 'set' || op.op === 'add')) {
      const k = hit.join('.');
      const set = touched.get(k) ?? new Set();
      Object.keys(op.values ?? {}).forEach((o) => set.add(o));
      touched.set(k, set);
    }
  }
  for (const [k, opts] of touched) {
    const [config, section] = k.split('.') as [string, string];
    const s = work[config]?.[section];
    if (!s) continue;
    // Re-check the key whenever encryption changes too.
    if (opts.has('encryption')) opts.add('key');
    for (const opt of opts) {
      const e = check(config, s, opt);
      if (e) fields[`${k}.${opt}`] = e;
    }
  }
  const ok = Object.keys(fields).length === 0;
  return { ok, ops: ok ? staged : [], fields };
}

/* ── idempotent staging (#245), like orbo.apply stage ──────────────────── */

const isEmpty = (v: UciValue | undefined | null) =>
  v === undefined || v === null || v === '' || (Array.isArray(v) && v.length === 0);

function sameValue(a: UciValue | undefined | null, b: UciValue | undefined | null): boolean {
  if (isEmpty(a) || isEmpty(b)) return isEmpty(a) && isEmpty(b);
  if (Array.isArray(a) || Array.isArray(b))
    return Array.isArray(a) && Array.isArray(b) && a.length === b.length && a.every((x, i) => x === b[i]);
  return a === b;
}

/** Earlier ops without what `incoming` rewrites: its options, deleted sections, reordered configs. */
function dropTargets(sets: ChangeSet[], incoming: StagedOp[]): ChangeSet[] {
  const opts = new Set<string>();
  const sections = new Set<string>();
  const ordered = new Set<string>();
  for (const op of incoming) {
    if (op.op === 'set') for (const k of Object.keys(op.values)) opts.add(`${op.config}.${op.section}.${k}`);
    else if (op.op === 'delete' && op.options)
      for (const k of op.options) opts.add(`${op.config}.${op.section}.${k}`);
    else if (op.op === 'delete') sections.add(`${op.config}.${op.section}`);
    else if (op.op === 'order') ordered.add(op.config);
  }
  const out: ChangeSet[] = [];
  for (const set of sets) {
    const ops: StagedOp[] = [];
    for (const op of set.ops) {
      if (op.op === 'order') {
        if (!ordered.has(op.config)) ops.push(op);
        continue;
      }
      const sec = `${op.config}.${op.op === 'add' ? op.name : op.section}`;
      if (sections.has(sec)) continue;
      if (op.op === 'set') {
        const values = Object.fromEntries(
          Object.entries(op.values).filter(([k]) => !opts.has(`${sec}.${k}`)),
        );
        if (Object.keys(values).length) ops.push({ ...op, values });
      } else if (op.op === 'delete' && op.options) {
        const options = op.options.filter((k) => !opts.has(`${sec}.${k}`));
        if (options.length) ops.push({ ...op, options });
      } else if (op.op === 'add' && op.values) {
        const values = Object.fromEntries(
          Object.entries(op.values).filter(([k]) => !opts.has(`${sec}.${k}`)),
        );
        ops.push({ ...op, values });
      } else ops.push(op);
    }
    if (ops.length) out.push({ ...set, ops });
  }
  return out;
}

/**
 * The session's change sets after staging `incoming`: the pending changes of what it targets are
 * dropped first, then only what still differs from that view is kept (last write of an option wins).
 */
export function stageIdempotent(committed: Configs, sets: ChangeSet[], incoming: ChangeSet): ChangeSet[] {
  const earlier = dropTargets(sets, incoming.ops);
  const sim = replay(committed, earlier);
  const last = new Map<string, number>();
  incoming.ops.forEach((op, i) => {
    if (op.op === 'set')
      for (const k of Object.keys(op.values)) last.set(`${op.config}.${op.section}.${k}`, i);
    else if (op.op === 'delete' && op.options)
      for (const k of op.options) last.set(`${op.config}.${op.section}.${k}`, i);
  });
  const net: StagedOp[] = [];
  incoming.ops.forEach((op, i) => {
    const cfg = (sim[op.config] ??= {});
    if (op.op === 'set') {
      const sec = cfg[op.section];
      const values: Record<string, UciValue> = {};
      for (const [k, v] of Object.entries(op.values)) {
        if (last.get(`${op.config}.${op.section}.${k}`) !== i) continue;
        if (!sec || !sameValue(sec[k] as UciValue | undefined, v)) values[k] = v;
        if (sec) {
          if (isEmpty(v)) delete sec[k];
          else sec[k] = v;
        }
      }
      if (Object.keys(values).length) net.push({ ...op, values });
    } else if (op.op === 'delete' && op.options) {
      const sec = cfg[op.section];
      const options = op.options.filter(
        (k) => last.get(`${op.config}.${op.section}.${k}`) === i && (!sec || sec[k] !== undefined),
      );
      for (const k of options) if (sec) delete sec[k];
      if (options.length) net.push({ ...op, options });
    } else if (op.op === 'delete') {
      if (cfg[op.section]) {
        delete cfg[op.section];
        net.push(op);
      }
    } else if (op.op === 'order') {
      if (op.sections.some((name, j) => cfg[name]?.['.index'] !== j)) net.push(op);
    } else {
      if (op.name) cfg[op.name] = { '.anonymous': !!op.anonymous, '.type': op.type, '.name': op.name };
      net.push(op);
    }
  });
  return net.length ? [...earlier, { ...incoming, ops: net }] : earlier;
}

/** `uci changes`, one line per option, with the label of the change set it came from. */
export function changesOf(sets: ChangeSet[]): PendingChange[] {
  const out: PendingChange[] = [];
  for (const { label, ops } of sets) {
    const push = (c: Omit<PendingChange, 'label'>) => out.push(label ? { ...c, label } : c);
    for (const op of ops) {
      switch (op.op) {
        case 'set':
          for (const [option, value] of Object.entries(op.values))
            push({ config: op.config, op: 'set', section: op.section, option, value });
          break;
        case 'add':
          push({ config: op.config, op: 'add', section: op.name!, value: op.type });
          for (const [option, value] of Object.entries(op.values ?? {}))
            push({ config: op.config, op: 'set', section: op.name!, option, value });
          break;
        case 'delete':
          if (op.options?.length)
            for (const option of op.options)
              push({ config: op.config, op: 'remove', section: op.section, option });
          else push({ config: op.config, op: 'remove', section: op.section });
          break;
        case 'order':
          op.sections.forEach((section, i) =>
            push({ config: op.config, op: 'order', section, value: String(i) }),
          );
          break;
      }
    }
  }
  return out;
}

/** Name for a new anonymous section, unique within `cfg`. */
export function freshAnonName(cfg: UciConfig | undefined, type: string, counter: number): string {
  let i = counter;
  let n = anonName(type, i);
  while (cfg?.[n]) n = anonName(type, ++i);
  return n;
}
