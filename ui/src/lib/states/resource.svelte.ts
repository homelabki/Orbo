// Data loading for screens: `const wifi = resource(() => backend.wireless.status(), { poll: 5000 })`.
//
//   {#if wifi.status === 'loading'} <LoadingSkeleton shape="card" what="Wi-Fi" />
//   {:else if wifi.status === 'error'} <ErrorBanner error={wifi.error} what="the Wi-Fi status" onRetry={wifi.reload} />
//   {:else} …wifi.data… {/if}
//
// Created during component init, it loads on mount and stops polling on destroy. Every result is reported
// to the connection store, and a resource in error reloads by itself when the connection comes back.
// After a failed reload the last good `data` is kept, so a screen can keep showing it next to the error.
import { untrack } from 'svelte';
import type { ApiError, Result } from '$api';
import { connection as globalConnection, type Connection } from './connection.svelte';

export interface ResourceOptions {
  /** Reload every `poll` ms after the previous load finished. */
  poll?: number;
  /** Where results are reported. Default: the app-wide store; `null` to report nowhere. */
  connection?: Connection | null;
}

export type ResourceStatus = 'loading' | 'ok' | 'error';

export class Resource<T> {
  status = $state<ResourceStatus>('loading');
  data = $state.raw<T | undefined>(undefined);
  error = $state.raw<ApiError | null>(null);
  /** When the error happened, for "Technical details". */
  failedAt = $state.raw<Date | null>(null);
  /** A reload is in flight while data or an error is already shown. */
  refreshing = $state(false);

  #load: () => Promise<Result<T>>;
  #opts: ResourceOptions;
  #seq = 0;
  #timer: ReturnType<typeof setTimeout> | undefined;
  #running = false;
  /** A poll came due while the tab was hidden. */
  #paused = false;

  constructor(load: () => Promise<Result<T>>, opts: ResourceOptions = {}) {
    this.#load = load;
    this.#opts = opts;
  }

  get #connection(): Connection | null {
    return this.#opts.connection === undefined ? globalConnection : this.#opts.connection;
  }

  /** Load now. Resolves with the result; a reload that was overtaken by a newer one is ignored. */
  reload = async (): Promise<Result<T>> => {
    const seq = ++this.#seq;
    clearTimeout(this.#timer);
    if (this.status !== 'loading') this.refreshing = true;
    let r: Result<T>;
    try {
      r = await this.#load();
    } catch (e) {
      // The API never throws; a throwing loader is a bug, shown like any other failure.
      r = { ok: false, error: { kind: 'unknown', message: String(e) } };
    }
    if (seq !== this.#seq) return r;
    this.#connection?.report(r);
    if (r.ok) {
      this.data = r.data;
      this.error = null;
      this.failedAt = null;
      this.status = 'ok';
    } else {
      this.error = r.error;
      // eslint-disable-next-line svelte/prefer-svelte-reactivity -- replaced, never mutated
      this.failedAt = new Date();
      this.status = 'error';
    }
    this.refreshing = false;
    this.#schedule();
    return r;
  };

  /** Start loading (and polling). Returns the stop function. `resource()` calls it on mount. */
  start(): () => void {
    this.#running = true;
    const off = this.#connection?.onRestored(() => {
      if (this.status === 'error') void this.reload();
    });
    // Polling pauses while the tab is hidden (#72) and catches up as soon as it is shown again.
    const onVisible = () => {
      if (this.#paused && !document.hidden) {
        this.#paused = false;
        void this.reload();
      }
    };
    if (this.#opts.poll) document.addEventListener('visibilitychange', onVisible);
    void this.reload();
    return () => {
      this.#running = false;
      off?.();
      document.removeEventListener('visibilitychange', onVisible);
      clearTimeout(this.#timer);
      this.#seq++;
    };
  }

  /**
   * Change the polling interval (the dashboard's Live chart polls faster, #311). A wait already under way
   * is restarted with the new interval; the next load is never sooner than that.
   */
  setPoll(ms: number): void {
    if (ms === this.#opts.poll) return;
    const was = this.#opts.poll;
    this.#opts = { ...this.#opts, poll: ms };
    if (!this.#running || !was) return;
    if (this.#timer !== undefined && !this.refreshing && this.status !== 'loading') {
      clearTimeout(this.#timer);
      this.#schedule();
    }
  }

  #schedule() {
    const { poll } = this.#opts;
    if (this.#running && poll && poll > 0)
      this.#timer = setTimeout(() => {
        if (document.hidden) this.#paused = true;
        else void this.reload();
      }, poll);
  }
}

/** A Resource bound to the current component (or `$effect.root`): starts on mount, stops on destroy. */
export function resource<T>(load: () => Promise<Result<T>>, opts?: ResourceOptions): Resource<T> {
  const r = new Resource(load, opts);
  $effect(() => untrack(() => r.start()));
  return r;
}
