// Safe apply state machine, simulated per docs/api.md `orbo.apply`. Time-driven and lazy: nothing
// runs in the background, every call first `tick`s the machine to `now`, so a manual clock can
// fast-forward through a countdown and land on exactly the same result each time.
import type { ApiError } from '../api/errors';
import type { ApplyStatus, HealthCheck, HealthCheckId } from '../api/types';
import { changesOf, type ChangeSet } from './uci';

/** When each health check turns from pending to ok, ms after apply. All done in ~3 s. */
export const CHECK_AT: Record<HealthCheckId, number> = { wan: 1000, lan: 1500, ui: 2200, dns: 3000 };
const CHECK_ORDER: HealthCheckId[] = ['wan', 'lan', 'ui', 'dns'];
const FAIL_DETAIL: Record<HealthCheckId, string> = {
  wan: 'no-default-route',
  lan: 'no-carrier',
  ui: 'no-response',
  dns: 'no-answer',
};
/** How long `rolling-back` lasts after a failed check before the router is back to idle. */
export const ROLLBACK_MS = 3000;
export const DEFAULT_TIMEOUT = 60;
export const MIN_TIMEOUT = 30;
export const MAX_TIMEOUT = 300;

export interface ApplyMachine {
  phase: 'idle' | 'staged' | 'confirming' | 'rolling-back';
  sets: ChangeSet[];
  /** ms, clock time of `apply`. */
  appliedAt?: number;
  /** seconds */
  timeout?: number;
  /** Check that fails during this apply (simulation). */
  failing?: HealthCheckId;
  /** Check that fails on the next apply (armed by tests and the demo hooks). */
  failNext?: HealthCheckId;
  /** ms, when `rolling-back` ends. */
  rollbackUntil?: number;
  last?: ApplyStatus['last'];
}

export const idleMachine = (): ApplyMachine => ({ phase: 'idle', sets: [] });

const conflict = (message: string): ApiError => ({ kind: 'conflict', message });
const invalid = (message: string, fields?: Record<string, string>): ApiError => ({
  kind: 'invalid',
  message,
  ...(fields ? { fields } : {}),
});

const count = (m: ApplyMachine) => changesOf(m.sets).length;

function finish(
  m: ApplyMachine,
  outcome: NonNullable<ApplyStatus['last']>['outcome'],
  atMs: number,
  reason?: string,
) {
  m.last = { outcome, at: Math.floor(atMs / 1000), changes: count(m), ...(reason ? { reason } : {}) };
  m.phase = 'idle';
  m.sets = [];
  delete m.appliedAt;
  delete m.timeout;
  delete m.failing;
  delete m.rollbackUntil;
}

/** Advance the machine to `now`: health-check failure, auto rollback at 0, end of rolling-back. */
export function tick(m: ApplyMachine, now: number): void {
  if (m.phase === 'confirming' && m.appliedAt !== undefined) {
    const deadline = m.appliedAt + (m.timeout ?? DEFAULT_TIMEOUT) * 1000;
    const failAt = m.failing ? m.appliedAt + CHECK_AT[m.failing] : Infinity;
    if (failAt <= now && failAt < deadline) {
      m.phase = 'rolling-back';
      m.rollbackUntil = failAt + ROLLBACK_MS;
    } else if (now >= deadline) {
      finish(m, 'rolled-back', deadline, 'timeout');
      return;
    }
  }
  if (m.phase === 'rolling-back' && now >= (m.rollbackUntil ?? 0)) {
    finish(m, 'rolled-back', m.rollbackUntil ?? now, m.failing ? `check:${m.failing}` : 'timeout');
  }
}

function checks(m: ApplyMachine, now: number): HealthCheck[] {
  if (m.appliedAt === undefined) return [];
  const t = now - m.appliedAt;
  const failAt = m.failing ? CHECK_AT[m.failing] : Infinity;
  return CHECK_ORDER.map((id): HealthCheck => {
    if (id === m.failing && t >= failAt) return { id, status: 'fail', detail: FAIL_DETAIL[id] };
    // Once a check failed, the ones still pending are not run.
    if (t >= failAt && t < CHECK_AT[id]) return { id, status: 'skipped' };
    return { id, status: t >= CHECK_AT[id] ? 'ok' : 'pending' };
  });
}

export function status(m: ApplyMachine, now: number): ApplyStatus {
  const out: ApplyStatus = {
    state: m.phase,
    changes: m.phase === 'idle' ? 0 : count(m),
    checks: m.phase === 'confirming' || m.phase === 'rolling-back' ? checks(m, now) : [],
  };
  if (m.phase === 'confirming' || m.phase === 'rolling-back') {
    out.timeout = m.timeout ?? DEFAULT_TIMEOUT;
    const deadline = m.phase === 'rolling-back' ? now : (m.appliedAt ?? now) + out.timeout * 1000;
    out.seconds_left = Math.max(0, Math.ceil((deadline - now) / 1000));
  }
  if (m.last) out.last = m.last;
  return out;
}

const busy = (m: ApplyMachine) => m.phase === 'confirming' || m.phase === 'rolling-back';

/** Add a validated change set. */
export function stage(m: ApplyMachine, set: ChangeSet): ApiError | null {
  if (busy(m)) return conflict('A change set is being applied; keep or revert it first');
  m.sets.push(set);
  m.phase = 'staged';
  delete m.last;
  return null;
}

export function discard(m: ApplyMachine): ApiError | null {
  if (busy(m)) return conflict('Changes are being applied; keep or revert them instead');
  m.sets = [];
  m.phase = 'idle';
  return null;
}

export function apply(m: ApplyMachine, now: number, timeout = DEFAULT_TIMEOUT): ApiError | null {
  if (busy(m)) return conflict('A change set is already being applied');
  if (m.phase !== 'staged' || m.sets.length === 0) return invalid('Nothing staged');
  if (!Number.isInteger(timeout) || timeout < MIN_TIMEOUT || timeout > MAX_TIMEOUT)
    return invalid(`timeout must be ${MIN_TIMEOUT}–${MAX_TIMEOUT} s`, { timeout: 'out-of-range' });
  m.phase = 'confirming';
  m.appliedAt = now;
  m.timeout = timeout;
  if (m.failNext) m.failing = m.failNext;
  delete m.failNext;
  return null;
}

/** Confirm. `commit` receives the change sets to write into the committed configs. */
export function keep(m: ApplyMachine, now: number, commit: (sets: ChangeSet[]) => void): ApiError | null {
  if (m.phase === 'rolling-back') return conflict('A health check failed; the router is rolling back');
  if (m.phase !== 'confirming') return invalid('Nothing to keep');
  commit(m.sets);
  finish(m, 'kept', now);
  return null;
}

export function revert(m: ApplyMachine, now: number): ApiError | null {
  if (m.phase === 'rolling-back') return null;
  if (m.phase !== 'confirming') return invalid('Nothing to revert');
  finish(m, 'reverted', now);
  return null;
}

/** The router went away mid-confirm (reboot): rpcd's rollback restores the old config. */
export function interrupt(m: ApplyMachine, now: number): void {
  if (busy(m)) finish(m, 'rolled-back', now, 'reboot');
  else if (m.phase === 'staged') {
    // Staged deltas live in /tmp and are lost on reboot.
    m.sets = [];
    m.phase = 'idle';
  }
}
