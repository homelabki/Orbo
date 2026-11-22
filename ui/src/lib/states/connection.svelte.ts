// Is the router reachable? Any code feeds call results into `report()` (resource() does it for you).
// A network error, or a request that got no answer, marks the connection lost: <LostConnection /> shows
// under the top bar, counts down and probes the router. The first call that gets any answer clears it,
// and every resource waiting in an error state reloads.
import { backend, type ApiError, type Result } from '$api';
import { isConnectionError } from './describe';

/** Seconds before each probe while the router is unreachable; the last one repeats. */
export const RETRY_DELAYS = [3, 5, 10, 15, 30];

export interface ConnectionOptions {
  /** A cheap call to the router; its result is reported. Without one, only other calls can restore. */
  probe?: () => Promise<Result<unknown>>;
  delays?: number[];
}

export class Connection {
  /** No answer from the router since `since`. */
  lost = $state(false);
  since = $state<Date | null>(null);
  /** Seconds until the next probe; 0 while a probe is in flight. */
  nextIn = $state(0);
  probing = $state(false);
  lastError = $state.raw<ApiError | null>(null);

  #probe?: () => Promise<Result<unknown>>;
  #delays: number[];
  #attempt = 0;
  #timer: ReturnType<typeof setInterval> | undefined;
  // eslint-disable-next-line svelte/prefer-svelte-reactivity -- listeners, never rendered
  #restored = new Set<() => void>();

  constructor(opts: ConnectionOptions = {}) {
    this.#probe = opts.probe;
    this.#delays = opts.delays?.length ? opts.delays : RETRY_DELAYS;
  }

  /** Feed a call result (or a bare error). Any answer from the router counts as connected. */
  report(r: Result<unknown> | ApiError): void {
    const error = 'ok' in r ? (r.ok ? null : r.error) : r;
    if (error && isConnectionError(error)) this.#lose(error);
    else this.#restore();
  }

  /** Called once each time the connection comes back. Returns an unsubscribe function. */
  onRestored(fn: () => void): () => void {
    this.#restored.add(fn);
    return () => this.#restored.delete(fn);
  }

  /** Probe now instead of waiting for the countdown (the banner's Retry button). */
  async retryNow(): Promise<void> {
    if (!this.lost || this.probing) return;
    this.#stopTimer();
    this.nextIn = 0;
    this.#attempt++;
    if (this.#probe) {
      this.probing = true;
      try {
        this.report(await this.#probe());
      } finally {
        this.probing = false;
      }
    }
    if (this.lost) this.#schedule();
  }

  /** Forget everything (sign-out, tests). */
  reset(): void {
    this.#stopTimer();
    this.lost = false;
    this.since = null;
    this.nextIn = 0;
    this.lastError = null;
    this.#attempt = 0;
  }

  #lose(error: ApiError) {
    this.lastError = error;
    if (this.lost) return;
    this.lost = true;
    // eslint-disable-next-line svelte/prefer-svelte-reactivity -- replaced, never mutated
    this.since = new Date();
    this.#attempt = 0;
    this.#schedule();
  }

  #restore() {
    if (!this.lost) return;
    this.reset();
    for (const fn of [...this.#restored]) fn();
  }

  #schedule() {
    this.#stopTimer();
    this.nextIn = this.#delays[Math.min(this.#attempt, this.#delays.length - 1)]!;
    this.#timer = setInterval(() => {
      if (--this.nextIn <= 0) void this.retryNow();
    }, 1000);
  }

  #stopTimer() {
    if (this.#timer !== undefined) clearInterval(this.#timer);
    this.#timer = undefined;
  }
}

export function createConnection(opts?: ConnectionOptions): Connection {
  return new Connection(opts);
}

/** The app-wide connection state, probed with `system board` (cheap, and answers even when signed out). */
export const connection = createConnection({ probe: () => backend.system.board() });
