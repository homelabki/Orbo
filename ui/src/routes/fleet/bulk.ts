// fleet bulk (#172): one setting or one firmware image for several other Orbo routers, from the
// browser, router by router through each one's own /ubus and session. A setting goes through that
// router's safe apply (stage → apply with rollback → checks → keep); a router that stops answering
// or fails a check is never kept, so rpcd rolls it back by itself. A firmware image is uploaded,
// checked with `sysupgrade -T` and flashed (settings kept) on one router at a time.
import type { ApiError, ApplyStatus, Backend, ChangeOp, Result, UciConfig } from '$api';
import type { FleetMember } from '$api/contract';
import { t } from '$i18n';
import { describeError } from '$lib/states/describe';
import { upload } from '../maintenance/upload';
import { routerOps, systemSection } from '../settings/model';
import { readNets } from '../wifi/model';

export type BulkSetting =
  { kind: 'timezone'; zonename: string; tz?: string } | { kind: 'wifi-key'; ssid: string; key: string };

/** Where a router is in the run; the last one is its result. */
export type BulkStep =
  | 'waiting'
  | 'working'
  | 'checking'
  | 'uploading'
  | 'restarting'
  | 'done'
  | 'unchanged'
  | 'skipped'
  | 'reverted'
  | 'failed';

export interface BulkProgress {
  step: BulkStep;
  /** Plain-language detail for the result (why it was skipped, reverted, …). */
  detail?: string;
  /** Upload progress, 0–100. */
  pct?: number;
}

export interface BulkOptions {
  sleep?: (ms: number) => Promise<void>;
  now?: () => number;
  /** Rollback timeout asked from each router, seconds. */
  timeout?: number;
}

const realSleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

/** The UCI config a setting reads and changes. */
export const configOf = (s: BulkSetting) => (s.kind === 'timezone' ? 'system' : 'wireless');

/** A Wi-Fi password: 8–63 characters, or 64 hex digits (like the Wi-Fi screen). */
export const keyOk = (k: string) => /^[0-9A-Fa-f]{64}$/.test(k) || (k.length >= 8 && k.length <= 63);

/** The ops for one router's config; `null` when it has nothing this setting applies to. */
export function bulkOps(s: BulkSetting, cfg: UciConfig): ChangeOp[] | null {
  if (s.kind === 'timezone') {
    const c = { system: cfg };
    const sys = systemSection(c);
    if (!sys) return null;
    return routerOps(c, String(sys.hostname ?? ''), s.zonename, s.tz);
  }
  const nets = readNets({ wireless: cfg }).filter((n) => n.ssid === s.ssid && n.encryption !== 'none');
  if (!nets.length) return null;
  return nets
    .filter((n) => n.key_ !== s.key)
    .flatMap((n) => n.ifaces)
    .map((i) => ({ op: 'set', config: 'wireless', section: i.section, values: { key: s.key } }));
}

/** The label staged with the change, shown in that router's own review list. */
export const bulkLabel = (s: BulkSetting) =>
  s.kind === 'timezone'
    ? t('fleet.bulk.label.tz', { zone: s.zonename })
    : t('fleet.bulk.label.key', { ssid: s.ssid });

const why = (e: ApiError) => {
  if (e.kind === 'conflict') return t('fleet.bulk.busy');
  const d = describeError(e);
  return `${d.reason} ${d.fix}`;
};
const failed = (e: ApiError): BulkProgress => ({ step: 'failed', detail: why(e) });
const lost = (e: ApiError) => e.kind === 'network' || e.kind === 'timeout';

const settled = (s: ApplyStatus) =>
  s.checks.length > 0 && s.checks.every((c) => c.status === 'ok' || c.status === 'skipped');
const failing = (s: ApplyStatus) => s.checks.some((c) => c.status === 'fail');

/**
 * One router: read its config, stage, apply with rollback, wait until its checks pass, keep.
 * Never keeps when the router stops answering, a check fails or the time runs out.
 */
export async function applyOne(
  m: FleetMember,
  s: BulkSetting,
  onStep: (p: BulkProgress) => void,
  o: BulkOptions = {},
): Promise<BulkProgress> {
  const sleep = o.sleep ?? realSleep;
  const now = o.now ?? Date.now;
  const timeout = o.timeout ?? 60;
  onStep({ step: 'working' });
  const cfg = await m.uci.get(configOf(s));
  if (!cfg.ok) return failed(cfg.error);
  const ops = bulkOps(s, cfg.data);
  if (!ops)
    return {
      step: 'skipped',
      detail: s.kind === 'wifi-key' ? t('fleet.bulk.noMatch', { ssid: s.ssid }) : t('fleet.bulk.noSystem'),
    };
  if (!ops.length) return { step: 'unchanged' };
  const staged = await m.apply.stage(ops, bulkLabel(s));
  if (!staged.ok) return failed(staged.error);
  const applied = await m.apply.apply(timeout);
  if (!applied.ok) {
    await m.apply.discard();
    return failed(applied.error);
  }
  onStep({ step: 'checking' });
  const end = now() + timeout * 1000;
  let misses = 0;
  while (now() < end) {
    await sleep(1000);
    const st = await m.apply.status();
    if (!st.ok) {
      if (!lost(st.error)) return failed(st.error);
      if (++misses >= 3) return { step: 'reverted', detail: t('fleet.bulk.lost') };
      continue;
    }
    misses = 0;
    if (st.data.state !== 'confirming' || failing(st.data))
      return { step: 'reverted', detail: t('fleet.bulk.checkFailed') };
    if (settled(st.data)) {
      const k = await m.apply.keep();
      return k.ok && k.data.last?.outcome === 'kept'
        ? { step: 'done' }
        : { step: 'reverted', detail: t('fleet.bulk.lost') };
    }
  }
  return { step: 'reverted', detail: t('fleet.bulk.lost') };
}

/** How long to wait for a router to come back after sysupgrade, ms. */
export const RESTART_MAX_MS = 10 * 60_000;
const PING_MS = 5000;

/**
 * One router: upload the image, `sysupgrade -T`, flash keeping settings, then wait until it went
 * away and answers again (`ping`: any answer but a network error means it is back).
 */
export async function upgradeOne(
  m: FleetMember,
  image: Uint8Array,
  ping: () => Promise<Result<unknown>>,
  onStep: (p: BulkProgress) => void,
  o: BulkOptions = {},
): Promise<BulkProgress> {
  const sleep = o.sleep ?? realSleep;
  const now = o.now ?? Date.now;
  onStep({ step: 'uploading', pct: 0 });
  const st = await m.maintenance.status();
  if (!st.ok) return failed(st.error);
  if (image.length > st.data.upload_max) return { step: 'skipped', detail: t('fleet.bulk.fw.tooBig') };
  // upload() only calls uploadStart, uploadChunk and uploadCancel, which a member has.
  const up = await upload(m as unknown as Pick<Backend, 'maintenance'>, 'firmware', image, {
    chunkMax: st.data.chunk_max,
    onProgress: (sent, total) => onStep({ step: 'uploading', pct: Math.round((100 * sent) / total) }),
  });
  if (!up.ok) return failed(up.error);
  onStep({ step: 'checking' });
  const check = await m.maintenance.firmwareCheck();
  if (!check.ok) return failed(check.error);
  if (!check.data.check?.ok) {
    await m.maintenance.uploadCancel();
    return {
      step: 'skipped',
      detail: [t('fleet.bulk.fw.rejected'), ...(check.data.check?.messages ?? [])].join(' '),
    };
  }
  const flash = await m.maintenance.sysupgrade({ keep: true });
  if (!flash.ok) return failed(flash.error);
  onStep({ step: 'restarting' });
  const end = now() + RESTART_MAX_MS;
  let gone = false;
  while (now() < end) {
    await sleep(PING_MS);
    const r = await ping();
    const down = !r.ok && lost(r.error);
    if (down && !gone) {
      gone = true;
      onStep({ step: 'restarting', detail: t('fleet.bulk.fw.offline') });
    } else if (!down && gone) return { step: 'done', detail: t('fleet.bulk.fw.back') };
  }
  return { step: 'failed', detail: t('fleet.bulk.fw.notBack') };
}

/** Runs `job` on each target in turn, reporting every step. */
export async function runAll<T>(
  targets: T[],
  job: (target: T, onStep: (p: BulkProgress) => void) => Promise<BulkProgress>,
  report: (target: T, p: BulkProgress) => void,
): Promise<void> {
  for (const x of targets) report(x, { step: 'waiting' });
  for (const x of targets) report(x, await job(x, (p) => report(x, p)));
}

export const STEP_TONE: Record<BulkStep, 'neutral' | 'success' | 'warning' | 'danger' | 'info'> = {
  waiting: 'neutral',
  working: 'info',
  checking: 'info',
  uploading: 'info',
  restarting: 'info',
  done: 'success',
  unchanged: 'success',
  skipped: 'warning',
  reverted: 'danger',
  failed: 'danger',
};

/** True once every target has a result. */
export const finished = (steps: BulkProgress[]) =>
  steps.every((p) => ['done', 'unchanged', 'skipped', 'reverted', 'failed'].includes(p.step));
