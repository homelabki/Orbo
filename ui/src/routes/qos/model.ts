// QoS / SQM screen (#60): pure helpers. The smart queue is sqm-scripts' /etc/config/sqm, one `queue`
// section per line (keyed by the line's device); edits become `orbo.apply` ops (safe apply).
import type { ChangeOp, SpeedtestLine, SpeedtestResult, UciConfig, UciSection } from '$api';

export type Qdisc = 'cake' | 'fq_codel';
export type LinkLayer = 'ethernet' | 'atm' | 'vdsl' | 'none';

export const QDISCS: Qdisc[] = ['cake', 'fq_codel'];
export const LINK_LAYERS: LinkLayer[] = ['ethernet', 'atm', 'vdsl', 'none'];
/** Shaped speed as a share of the measured one. */
export const SHAPE = 0.95;

export interface QueueForm {
  enabled: boolean;
  /** Mbit/s, as typed. */
  down: string;
  up: string;
  qdisc: Qdisc;
  link: LinkLayer;
}

export interface Queue {
  /** UCI section name, or null when none exists yet for the line. */
  section: string | null;
  device: string;
  iface?: string;
  form: QueueForm;
}

const str = (v: unknown) => (typeof v === 'string' ? v : Array.isArray(v) ? String(v[0] ?? '') : '');

export function queues(cfg: UciConfig | undefined): UciSection[] {
  return Object.values(cfg ?? {}).filter((s) => s['.type'] === 'queue');
}

/** sqm `linklayer` + `overhead` → the board's choice (VDSL is Ethernet framing with 34 bytes). */
export function linkOf(s: UciSection | undefined): LinkLayer {
  const ll = str(s?.linklayer) || 'none';
  if (ll === 'atm') return 'atm';
  if (ll === 'ethernet') return str(s?.overhead) === '34' ? 'vdsl' : 'ethernet';
  return 'none';
}

const mbps = (kbit: string) => {
  const n = Number(kbit);
  return Number.isFinite(n) && n > 0 ? String(Math.round(n / 100) / 10) : '';
};

export function formOf(s: UciSection | undefined, fallback?: SpeedtestResult): QueueForm {
  const q = str(s?.qdisc);
  return {
    enabled: s ? str(s.enabled) === '1' : false,
    down: s ? mbps(str(s.download)) : fallback ? String(Math.round((fallback.down_bps * SHAPE) / 1e6)) : '',
    up: s ? mbps(str(s.upload)) : fallback ? String(Math.round((fallback.up_bps * SHAPE) / 1e6)) : '',
    qdisc: q === 'fq_codel' ? 'fq_codel' : 'cake',
    link: s ? linkOf(s) : 'ethernet',
  };
}

/** The queue of `line` (by device), or a new one to create for it. */
export function queueFor(cfg: UciConfig | undefined, line: SpeedtestLine, last?: SpeedtestResult): Queue {
  const s = queues(cfg).find((q) => str(q.interface) === line.device);
  return { section: s?.['.name'] ?? null, device: line.device, iface: line.iface, form: formOf(s, last) };
}

export type FormErrors = Partial<Record<'down' | 'up', 'required' | 'bad-value'>>;

export function validate(f: QueueForm): FormErrors {
  const out: FormErrors = {};
  for (const k of ['down', 'up'] as const) {
    const v = f[k].trim();
    const n = Number(v);
    if (!v) {
      if (f.enabled) out[k] = 'required';
    } else if (!/^\d+(\.\d+)?$/.test(v) || n <= 0 || n > 100_000) out[k] = 'bad-value';
  }
  return out;
}

const kbit = (mb: string) => String(Math.round(Number(mb) * 1000));

/** Ops that make the queue match the form (empty when nothing changes). */
export function opsFor(q: Queue, f: QueueForm, cfg: UciConfig | undefined): ChangeOp[] {
  const values: Record<string, string> = {
    enabled: f.enabled ? '1' : '0',
    qdisc: f.qdisc,
    script: f.qdisc === 'cake' ? 'piece_of_cake.qos' : 'simple.qos',
    linklayer: f.link === 'none' ? 'none' : f.link === 'atm' ? 'atm' : 'ethernet',
  };
  if (f.down.trim()) values.download = kbit(f.down);
  if (f.up.trim()) values.upload = kbit(f.up);
  if (f.link !== 'none') values.overhead = f.link === 'vdsl' ? '34' : '44';

  if (!q.section) {
    if (!f.enabled) return [];
    const name = `orbo_${q.device.replace(/[^A-Za-z0-9_]/g, '_')}`;
    return [
      {
        op: 'add',
        config: 'sqm',
        type: 'queue',
        name,
        values: { ...values, interface: q.device, verbosity: '5' },
      },
    ];
  }
  const cur: UciSection = cfg?.[q.section] ?? ({} as UciSection);
  const changed = Object.fromEntries(Object.entries(values).filter(([k, v]) => str(cur[k]) !== v));
  const ops: ChangeOp[] = [];
  if (Object.keys(changed).length)
    ops.push({ op: 'set', config: 'sqm', section: q.section, values: changed });
  if (f.link === 'none' && cur.overhead !== undefined)
    ops.push({ op: 'delete', config: 'sqm', section: q.section, options: ['overhead'] });
  return ops;
}

/** The latest result per kind: with the smart queue on the line, and without it. */
export function beforeAfter(history: SpeedtestResult[], iface: string) {
  const mine = history.filter((r) => r.iface === iface && r.bloat_ms !== undefined);
  return { with: mine.find((r) => r.sqm), without: mine.find((r) => !r.sqm) };
}

export const gradeTone = (g: string | undefined) =>
  g === 'A' || g === 'B' ? 'success' : g === 'C' || g === 'D' ? 'warning' : g ? 'danger' : 'neutral';

/** Mbit/s, whole numbers from 10 up. */
export const mbit = (bps: number) => (bps >= 1e7 ? Math.round(bps / 1e6) : Math.round(bps / 1e5) / 10);

/** Whole local days between `ts` (seconds) and `now` (ms): 0 today, 1 yesterday. */
export function daysAgo(ts: number, now: number): number {
  const day = (ms: number) => {
    const d = new Date(ms);
    return Date.UTC(d.getFullYear(), d.getMonth(), d.getDate());
  };
  return Math.round((day(now) - day(ts * 1000)) / 86_400_000);
}
