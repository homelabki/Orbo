// Safe apply state machine, simulated per docs/api.md `orbo.apply` and router/ucode/orbo-apply.uc (the
// source of truth). Time-driven and lazy: nothing runs in the background, every call first `tick`s the
// machine to `now`, so a manual clock can fast-forward through a countdown and land on exactly the same
// result each time.
//
// Router behaviour mirrored here:
// - Every required check is `pending` for the first SETTLE_MS, then `ok`. A check that fails stays
//   `pending` for its grace period (wan 30 s, lan 20 s, ui 15 s, dns 20 s, capped at timeout − 5 s),
//   then turns `fail` and the router rolls back with `reason: "check:<id>"`.
// - A check that was already failing before apply is `skipped` with `detail: "down-before"`.
// - After `revert` or any rollback the changes go back to the session delta: `state` is `staged` again,
//   labels kept, so the UI can offer "Try again". After `keep` they are committed: `idle`.
// - `last` stays until the next change set ends (stage does not clear it).
// - Another session (a second browser, LuCI) can hold the pending apply: ours then conflicts.
import type { ApiError } from '../api/errors';
import type { ApplyStatus, HealthCheck, HealthCheckId } from '../api/types';
import { changesOf, stageIdempotent, type ChangeSet, type Configs } from './uci';

export const CHECK_ORDER: HealthCheckId[] = ['wan', 'lan', 'ui', 'dns'];
/** Services reload: every required check is `pending` this long after apply (router SETTLE). */
export const SETTLE_MS = 5000;
/** Seconds a required check may stay not-ok before it fails (router GRACE). */
export const GRACE: Record<HealthCheckId, number> = { wan: 30, lan: 20, ui: 15, dns: 20 };
const FAIL_DETAIL: Record<HealthCheckId, string> = {
  wan: 'no-default-route',
  lan: 'no-address',
  ui: 'not-listening',
  dns: 'not-running',
};
/** How long `rolling-back` lasts after a failed check before the router is back to `staged`. */
export const ROLLBACK_MS = 3000;
export const DEFAULT_TIMEOUT = 60;
export const MIN_TIMEOUT = 30;
export const MAX_TIMEOUT = 300;

export interface ApplyMachine {
  phase: 'idle' | 'staged' | 'confirming' | 'rolling-back';
  /** This session's change sets: staged, or being confirmed (unless `foreign`). */
  sets: ChangeSet[];
  /** ms, clock time of `apply`. */
  appliedAt?: number;
  /** seconds */
  timeout?: number;
  /** Check that fails during this apply (simulation). */
  failing?: HealthCheckId;
  /** Check that fails on the next apply (armed by tests and the demo hooks). */
  failNext?: HealthCheckId;
  /** Checks that were already down before this apply: shown `skipped`, never fail. */
  downBefore?: HealthCheckId[];
  /** Checks that are down before the next apply (demo hook). */
  downNext?: HealthCheckId[];
  /** ms, when `rolling-back` ends. */
  rollbackUntil?: number;
  /** The change set being confirmed belongs to another session (second browser, LuCI). */
  foreign?: { changes: number };
  last?: ApplyStatus['last'];
}

export const idleMachine = (): ApplyMachine => ({ phase: 'idle', sets: [] });

const conflict = (message: string): ApiError => ({ kind: 'conflict', message });
const invalid = (message: string, fields?: Record<string, string>): ApiError => ({
  kind: 'invalid',
  message,
  ...(fields ? { fields } : {}),
});

const ownCount = (m: ApplyMachine) => changesOf(m.sets).length;
const appliedCount = (m: ApplyMachine) => m.foreign?.changes ?? ownCount(m);

function finish(
  m: ApplyMachine,
  outcome: NonNullable<ApplyStatus['last']>['outcome'],
  atMs: number,
  reason?: string,
) {
  m.last = { outcome, at: Math.floor(atMs / 1000), changes: appliedCount(m), ...(reason ? { reason } : {}) };
  // Kept changes are committed; anything else goes back into the owner's session delta.
  if (outcome === 'kept' && !m.foreign) m.sets = [];
  m.phase = m.sets.length ? 'staged' : 'idle';
  delete m.appliedAt;
  delete m.timeout;
  delete m.failing;
  delete m.downBefore;
  delete m.rollbackUntil;
  delete m.foreign;
}

const deadlineOf = (m: ApplyMachine) => (m.appliedAt ?? 0) + (m.timeout ?? DEFAULT_TIMEOUT) * 1000;

/** ms after apply at which the failing check turns `fail` (its grace period). */
function failDelay(m: ApplyMachine): number {
  if (!m.failing) return Infinity;
  const timeout = m.timeout ?? DEFAULT_TIMEOUT;
  return Math.min(GRACE[m.failing], Math.max(SETTLE_MS / 1000, timeout - 5)) * 1000;
}

/** Advance the machine to `now`: health-check failure, auto rollback at 0, end of rolling-back. */
export function tick(m: ApplyMachine, now: number): void {
  if (m.phase === 'confirming' && m.appliedAt !== undefined) {
    const deadline = deadlineOf(m);
    const failAt = m.appliedAt + failDelay(m);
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
  return CHECK_ORDER.map((id): HealthCheck => {
    if (m.downBefore?.includes(id)) return { id, status: 'skipped', detail: 'down-before' };
    if (id === m.failing) {
      if (t >= failDelay(m)) return { id, status: 'fail', detail: FAIL_DETAIL[id] };
      return t >= SETTLE_MS ? { id, status: 'pending', detail: FAIL_DETAIL[id] } : { id, status: 'pending' };
    }
    return { id, status: t >= SETTLE_MS ? 'ok' : 'pending' };
  });
}

export function status(m: ApplyMachine, now: number): ApplyStatus {
  const active = m.phase === 'confirming' || m.phase === 'rolling-back';
  const out: ApplyStatus = {
    state: m.phase,
    changes: active ? appliedCount(m) : m.phase === 'idle' ? 0 : ownCount(m),
    checks: active ? checks(m, now) : [],
  };
  if (active) {
    out.timeout = m.timeout ?? DEFAULT_TIMEOUT;
    out.seconds_left = Math.max(0, Math.ceil((deadlineOf(m) - now) / 1000));
  }
  if (m.last) out.last = m.last;
  return out;
}

const busy = (m: ApplyMachine) => m.phase === 'confirming' || m.phase === 'rolling-back';

/**
 * Add a validated change set. With `committed`, staging is idempotent per option like the router
 * (#245): a value back to the committed one leaves nothing pending, a new one replaces the old.
 */
export function stage(m: ApplyMachine, set: ChangeSet, committed?: Configs): ApiError | null {
  if (busy(m)) return conflict('a change set is waiting for confirmation');
  if (committed) m.sets = stageIdempotent(committed, m.sets, set);
  else m.sets.push(set);
  m.phase = m.sets.length ? 'staged' : 'idle';
  return null;
}

export function discard(m: ApplyMachine): ApiError | null {
  if (busy(m)) return conflict('a change set is waiting for confirmation');
  m.sets = [];
  m.phase = 'idle';
  return null;
}

export function apply(m: ApplyMachine, now: number, timeout = DEFAULT_TIMEOUT): ApiError | null {
  if (m.phase === 'rolling-back') return conflict('busy: rolling-back');
  if (m.phase === 'confirming') return conflict('a change set is waiting for confirmation');
  if (!Number.isInteger(timeout) || timeout < MIN_TIMEOUT || timeout > MAX_TIMEOUT)
    return invalid(`timeout must be ${MIN_TIMEOUT}–${MAX_TIMEOUT} s`, { timeout: 'out-of-range' });
  if (m.sets.length === 0) return invalid('nothing staged', { changes: 'none' });
  m.phase = 'confirming';
  m.appliedAt = now;
  m.timeout = timeout;
  if (m.failNext) m.failing = m.failNext;
  if (m.downNext?.length) m.downBefore = m.downNext;
  // A check that was already down is not required, so it cannot fail.
  if (m.failing && m.downBefore?.includes(m.failing)) delete m.failing;
  delete m.failNext;
  delete m.downNext;
  return null;
}

/** Confirm. `commit` receives the change sets to write into the committed configs. */
export function keep(m: ApplyMachine, now: number, commit: (sets: ChangeSet[]) => void): ApiError | null {
  if (m.phase === 'rolling-back') return conflict('busy: rolling-back');
  if (m.phase !== 'confirming') return conflict('nothing is waiting for confirmation');
  if (m.foreign) return conflict('the change set belongs to another session');
  commit(m.sets);
  finish(m, 'kept', now);
  return null;
}

export function revert(m: ApplyMachine, now: number): ApiError | null {
  if (m.phase === 'rolling-back') return conflict('busy: rolling-back');
  if (m.phase !== 'confirming') return conflict('nothing is waiting for confirmation');
  if (m.foreign) return conflict('the change set belongs to another session');
  finish(m, 'reverted', now);
  return null;
}

/**
 * Another session (a second browser, LuCI) applies `changes` changes with rollback. Our own staged
 * changes stay staged; while it waits, our stage, discard and apply conflict, and so do keep and revert.
 */
export function foreignApply(m: ApplyMachine, now: number, changes = 1, timeout = DEFAULT_TIMEOUT): boolean {
  if (busy(m)) return false;
  m.phase = 'confirming';
  m.appliedAt = now;
  m.timeout = timeout;
  m.foreign = { changes };
  delete m.failing;
  delete m.downBefore;
  return true;
}

/** The router went away mid-confirm (reboot): rpcd's rollback restores the old config. */
export function interrupt(m: ApplyMachine, now: number): void {
  if (busy(m)) finish(m, 'rolled-back', now, 'reboot');
  // Staged deltas live in /tmp and are lost on reboot.
  m.sets = [];
  m.phase = 'idle';
}
