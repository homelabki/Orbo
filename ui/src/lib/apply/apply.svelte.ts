// Safe apply, app-wide (#13). Screens stage their edits here; the shell shows the pending banner, the
// countdown and the outcome. The router owns the state and the timer (docs/api.md › orbo.apply), this store
// only mirrors it:
//
//   const r = await apply.stage([{ op: 'set', config: 'wireless', section: 'radio1', values: { channel: '36' } }],
//                               t('wifi.label.channel'));
//
// - `status()` is read when the shell starts (boot, login, reload) and after every action.
// - While the router is applying, confirming or rolling back, it is polled every second, and only then.
// - The countdown is the router's `seconds_left`, re-synced on each poll and counted down locally in between,
//   so it matches the router's timer and keeps moving while a poll is slow or the connection is lost.
// - After a revert or rollback the router stages the changes again; `outcome` explains what happened and the
//   banner offers Try again (apply them again) or Discard.
import {
  backend as defaultBackend,
  type ApiError,
  type ApplyStatus,
  type Backend,
  type ChangeOp,
  type PendingChange,
  type Result,
} from '$api';
import { t } from '$i18n';
import { connection as globalConnection, type Connection } from '$lib/states/connection.svelte';
import { toast as defaultToast, type ToastItem } from '$lib/toast.svelte';

export const POLL_MS = 1000;
/** How often the local countdown re-renders between polls. */
export const TICK_MS = 250;
export const DEFAULT_TIMEOUT = 60;
const SEEN_KEY = 'orbo.apply.seen';

export type ApplyAction = 'stage' | 'discard' | 'apply' | 'keep' | 'revert';
export type Outcome = NonNullable<ApplyStatus['last']> & {
  /** The router staged the changes again: Try again and Discard make sense. */
  restored: boolean;
};

export interface ApplyStoreOptions {
  backend?: Backend;
  connection?: Connection | null;
  toast?: (item: Omit<ToastItem, 'id'>) => unknown;
  /** Remembers which outcome the user already acted on, across reloads. Default: sessionStorage. */
  storage?: Pick<Storage, 'getItem' | 'setItem'> | null;
  now?: () => number;
}

const isActive = (s: ApplyStatus['state'] | undefined) =>
  s === 'applying' || s === 'confirming' || s === 'rolling-back';
const keyOf = (last: ApplyStatus['last']) => (last ? `${last.outcome}@${last.at}` : '');

function sessionStore(): Pick<Storage, 'getItem' | 'setItem'> | null {
  try {
    return typeof sessionStorage === 'undefined' ? null : sessionStorage;
  } catch {
    return null;
  }
}

export class ApplyStore {
  /** Last answer from `orbo.apply status` (or an action). Null until the first one. */
  status = $state.raw<ApplyStatus | null>(null);
  /** The staged changes with their labels, for the banner summary and the review. */
  changes = $state.raw<PendingChange[] | null>(null);
  /** The action in flight. */
  busy = $state<ApplyAction | null>(null);
  /** The last failed action (not stage: its caller shows field errors). Cleared by the next action. */
  error = $state.raw<{ action: ApplyAction; error: ApiError } | null>(null);
  /** How the last change set ended, while the user has not acted on it (revert, rollback, failure). */
  outcome = $state.raw<Outcome | null>(null);
  /** The change set being confirmed belongs to another session (found out when Keep or Revert conflicted). */
  foreign = $state(false);
  /** The review dialog is open. */
  reviewOpen = $state(false);
  /** Rollback timeout of the last apply seen, seconds (for "nobody confirmed within 60 seconds"). */
  appliedTimeout = $state(DEFAULT_TIMEOUT);

  #now = $state(0);
  #syncedAt = 0;
  #api: Backend;
  #connection: Connection | null;
  #toast: NonNullable<ApplyStoreOptions['toast']>;
  #storage: ApplyStoreOptions['storage'];
  #clock: () => number;
  #running = false;
  #poll: ReturnType<typeof setTimeout> | undefined;
  #ticker: ReturnType<typeof setInterval> | undefined;
  #seq = 0;
  #diffSeq = 0;

  constructor(opts: ApplyStoreOptions = {}) {
    this.#api = opts.backend ?? defaultBackend;
    this.#connection = opts.connection === undefined ? globalConnection : opts.connection;
    this.#toast = opts.toast ?? defaultToast;
    this.#storage = opts.storage === undefined ? sessionStore() : opts.storage;
    this.#clock = opts.now ?? Date.now;
  }

  get state(): ApplyStatus['state'] {
    return this.status?.state ?? 'idle';
  }
  /** Applying, confirming or rolling back: the countdown banner shows and the store polls. */
  get active(): boolean {
    return isActive(this.state) || this.busy === 'apply';
  }
  /** Staged changes waiting for Review and apply. */
  get pending(): number {
    return this.state === 'staged' ? (this.status?.changes ?? 0) : 0;
  }
  get timeout(): number {
    return this.status?.timeout ?? DEFAULT_TIMEOUT;
  }
  /** Router's `seconds_left`, counted down locally since the last answer. */
  get secondsLeft(): number {
    const s = this.status?.seconds_left;
    if (s === undefined) return this.timeout;
    return Math.max(0, s - Math.floor(Math.max(0, this.#now - this.#syncedAt) / 1000));
  }

  /** Read the state from the router and keep it in sync. Returns the stop function (the shell calls it). */
  start(): () => void {
    this.#running = true;
    void this.refresh();
    const off = this.#connection?.onRestored(() => void this.refresh());
    return () => {
      this.#running = false;
      off?.();
      this.#stopTimers();
      this.#seq++;
    };
  }

  /** Read `status` now. */
  refresh = async (): Promise<void> => {
    const seq = ++this.#seq;
    clearTimeout(this.#poll);
    this.#poll = undefined;
    const r = await this.#api.apply.status();
    if (seq !== this.#seq) return;
    this.#report(r);
    if (r.ok) this.#accept(r.data);
    this.#schedule();
  };

  /** Stage a labelled change set. The caller shows `fields` errors; a conflict means an apply is pending. */
  async stage(ops: ChangeOp[], label?: string): Promise<Result<ApplyStatus>> {
    const r = await this.#run('stage', () => this.#api.apply.stage(ops, label));
    if (r.ok) this.#acknowledge();
    else if (r.error.kind === 'conflict') void this.refresh();
    return r;
  }

  /* parental (#57) */
  /** Stage through a plugin method that stages itself (`orbo.parental pause`, …); handled like `stage`. */
  async stageVia(call: () => Promise<Result<ApplyStatus>>): Promise<Result<ApplyStatus>> {
    const r = await this.#run('stage', call);
    if (r.ok) this.#acknowledge();
    else if (r.error.kind === 'conflict') void this.refresh();
    return r;
  }
  /* /parental (#57) */

  /**
   * vpn screen (#52): a plugin write that stages through `orbo.apply` itself (`orbo.vpn addPeer`, …).
   * Same bookkeeping as `stage()`; `statusOf` picks the `ApplyStatus` out of a bigger reply.
   */
  async stageVia<T>(
    call: () => Promise<Result<T>>,
    statusOf: (d: T) => ApplyStatus = (d) => d as ApplyStatus,
  ): Promise<Result<T>> {
    let out: Result<T> | undefined;
    const r = await this.#run('stage', async () => {
      out = await call();
      return out.ok ? { ok: true, data: statusOf(out.data) } : out;
    });
    if (r.ok) this.#acknowledge();
    else if (r.error.kind === 'conflict') void this.refresh();
    return out!;
  }

  discard = async (): Promise<void> => {
    const r = await this.#run('discard', () => this.#api.apply.discard());
    if (r.ok) {
      this.#acknowledge();
      this.reviewOpen = false;
      this.#toast({ title: t('apply.discarded'), tone: 'info' });
    } else this.#fail('discard', r.error);
  };

  /** Apply with rollback; also "Try again" after a revert or rollback. */
  apply = async (timeout = DEFAULT_TIMEOUT): Promise<void> => {
    const r = await this.#run('apply', () => this.#api.apply.apply(timeout));
    if (r.ok) {
      this.#acknowledge();
      this.foreign = false;
      this.reviewOpen = false;
    } else this.#fail('apply', r.error);
  };

  keep = async (): Promise<void> => {
    const r = await this.#run('keep', () => this.#api.apply.keep());
    if (!r.ok) this.#fail('keep', r.error);
  };

  revert = async (): Promise<void> => {
    const r = await this.#run('revert', () => this.#api.apply.revert());
    if (!r.ok) this.#fail('revert', r.error);
  };

  /** Hide the outcome banner (when there is nothing left to try again). */
  dismiss = (): void => {
    this.#acknowledge();
  };

  openReview = (): void => {
    this.reviewOpen = true;
    void this.loadChanges();
  };

  closeReview = (): void => {
    this.reviewOpen = false;
  };

  /** Reload the staged changes (`diff`). */
  async loadChanges(): Promise<void> {
    const seq = ++this.#diffSeq;
    const r = await this.#api.apply.diff();
    if (seq !== this.#diffSeq) return;
    this.#report(r);
    if (r.ok) this.changes = r.data;
  }

  async #run(action: ApplyAction, call: () => Promise<Result<ApplyStatus>>): Promise<Result<ApplyStatus>> {
    this.busy = action;
    if (action !== 'stage') this.error = null;
    this.#seq++; // an older status poll must not overwrite this answer
    clearTimeout(this.#poll);
    this.#poll = undefined;
    let r: Result<ApplyStatus>;
    try {
      r = await call();
    } finally {
      this.busy = null;
    }
    this.#report(r);
    if (r.ok) this.#accept(r.data);
    this.#schedule();
    return r;
  }

  #fail(action: ApplyAction, error: ApiError) {
    if (error.kind === 'conflict') {
      // The router's state moved on (another session, LuCI, the timer): read it, then explain.
      void this.refresh().then(() => {
        // Still confirming although our keep, revert or apply was refused: it is someone else's apply.
        if (this.state === 'confirming' && action !== 'discard') this.foreign = true;
        else if (action === 'apply' || action === 'discard') this.error = { action, error };
      });
      return;
    }
    this.error = { action, error };
  }

  #accept(s: ApplyStatus) {
    const was = this.status;
    const wasActive = isActive(was?.state);
    const wasForeign = this.foreign;
    this.status = s;
    if (s.timeout) this.appliedTimeout = s.timeout;
    this.#syncedAt = this.#clock();
    this.#now = this.#syncedAt;

    if (isActive(s.state)) {
      this.outcome = null;
    } else {
      this.foreign = false;
      const last = s.last;
      const key = keyOf(last);
      // Another session's change set ended: not ours to report.
      if (wasActive && wasForeign) this.#markSeen(key);
      if (last && key !== this.#seen()) {
        if (last.outcome === 'kept') {
          if (wasActive)
            this.#toast({
              title: t('apply.kept'),
              body: t(last.changes === 1 ? 'apply.keptBody.one' : 'apply.keptBody.other', {
                n: last.changes,
              }),
              tone: 'success',
            });
          this.#markSeen(key);
          this.outcome = null;
        } else {
          this.outcome = { ...last, restored: s.state === 'staged' };
        }
      } else this.outcome = null;
    }

    // Keep the labels for the banner in step with what is staged.
    if (s.state === 'staged') {
      if (this.changes === null || this.changes.length !== s.changes || was?.state !== 'staged')
        void this.loadChanges();
    } else if (s.state === 'idle') {
      this.changes = [];
      this.reviewOpen = false;
    }
  }

  /** The user acted after an outcome (staged, discarded, applied again, dismissed): stop showing it. */
  #acknowledge() {
    this.#markSeen(keyOf(this.status?.last));
    this.outcome = null;
  }

  #seen(): string {
    try {
      return this.#storage?.getItem(SEEN_KEY) ?? '';
    } catch {
      return '';
    }
  }

  #markSeen(key: string) {
    if (!key) return;
    try {
      this.#storage?.setItem(SEEN_KEY, key);
    } catch {
      /* not remembered: the outcome shows again after a reload */
    }
  }

  #report(r: Result<unknown>) {
    this.#connection?.report(r);
  }

  #schedule() {
    clearTimeout(this.#poll);
    this.#poll = undefined;
    if (!this.#running || !isActive(this.state)) {
      this.#stopTicker();
      return;
    }
    this.#poll = setTimeout(() => void this.refresh(), POLL_MS);
    this.#ticker ??= setInterval(() => (this.#now = this.#clock()), TICK_MS);
  }

  #stopTicker() {
    if (this.#ticker !== undefined) clearInterval(this.#ticker);
    this.#ticker = undefined;
  }

  #stopTimers() {
    clearTimeout(this.#poll);
    this.#poll = undefined;
    this.#stopTicker();
  }
}

export function createApplyStore(opts?: ApplyStoreOptions): ApplyStore {
  return new ApplyStore(opts);
}

/** The app-wide store. */
export const apply = createApplyStore();
