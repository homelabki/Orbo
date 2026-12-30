// Which optional features are installed (`orbo.packages features`), and package installs in progress.
// Feature packages are optional: the setup wizard adds dual WAN, smart queue, WireGuard and encrypted DNS on a
// router (#403, WantedPackages.svelte), the others come from their screens. One list call is shared by every <FeatureGate /> on the page.
import { backend, type ApiError, type Backend, type Feature, type FeatureId, type PackageJob } from '$api';
import { connection as globalConnection, type Connection } from './connection.svelte';
import { checkInstallSpace, type SpaceCheck } from './install-space'; // install space (#210)

/** The calls the store makes; `packages.estimate` is optional (install space, #210). */
type FeatureApi = Pick<Backend, 'features'> & Partial<Pick<Backend, 'packages'>>;

/** How often a running install is polled, ms. */
export const JOB_POLL_MS = 1000;
/** Consecutive failed polls before an install is reported as failed. */
const MAX_POLL_ERRORS = 5;

export type InstallState =
  | { phase: 'running'; job: PackageJob }
  | { phase: 'done'; job: PackageJob }
  | { phase: 'failed'; job?: PackageJob; error?: ApiError };

export interface FeatureStoreOptions {
  connection?: Connection | null;
  pollMs?: number;
}

export class FeatureStore {
  /** null until the first list call answered. */
  list = $state.raw<Feature[] | null>(null);
  /** The list call failed; gates then render their content (never block a screen on this). */
  error = $state.raw<ApiError | null>(null);
  installs = $state<Partial<Record<FeatureId, InstallState>>>({});

  #api: FeatureApi;
  #opts: FeatureStoreOptions;
  #pending: Promise<void> | null = null;

  constructor(api: FeatureApi, opts: FeatureStoreOptions = {}) {
    this.#api = api;
    this.#opts = opts;
  }

  get #connection(): Connection | null {
    return this.#opts.connection === undefined ? globalConnection : this.#opts.connection;
  }

  get loaded(): boolean {
    return this.list !== null || this.error !== null;
  }

  get(id: FeatureId): Feature | undefined {
    return this.list?.find((f) => f.id === id);
  }

  /** Load the list once; concurrent callers share the call. */
  ensure(): Promise<void> {
    return this.loaded ? Promise.resolve() : this.refresh();
  }

  refresh(): Promise<void> {
    this.#pending ??= (async () => {
      const r = await this.#api.features.list();
      this.#connection?.report(r);
      if (r.ok) {
        this.list = r.data;
        this.error = null;
      } else {
        this.error = r.error;
      }
      this.#pending = null;
    })();
    return this.#pending;
  }

  /** Start `apk add` for the feature and follow it until it is done or failed. */
  async install(id: FeatureId): Promise<InstallState> {
    const cur = this.installs[id];
    if (cur?.phase === 'running') return cur;
    const r = await this.#api.features.install(id);
    this.#connection?.report(r);
    if (!r.ok) return (this.installs[id] = { phase: 'failed', error: r.error });
    return this.#follow(id, r.data);
  }

  /** install space (#210): what installing the feature would take on the flash. */
  checkSpace(id: FeatureId): Promise<SpaceCheck> {
    return checkInstallSpace(this.#api, { feature: id });
  }

  /** Clear a failed install so the card offers Install again. */
  dismiss(id: FeatureId): void {
    delete this.installs[id];
  }

  async #follow(id: FeatureId, job: PackageJob): Promise<InstallState> {
    let errors = 0;
    for (;;) {
      if (job.state === 'done') {
        this.installs[id] = { phase: 'done', job };
        await this.refresh();
        return this.installs[id]!;
      }
      if (job.state === 'failed') return (this.installs[id] = { phase: 'failed', job });
      this.installs[id] = { phase: 'running', job };
      await new Promise((r) => setTimeout(r, this.#opts.pollMs ?? JOB_POLL_MS));
      const r = await this.#api.features.job(job.id);
      this.#connection?.report(r);
      if (r.ok) {
        job = r.data;
        errors = 0;
      } else if (++errors >= MAX_POLL_ERRORS || r.error.kind === 'not-found') {
        return (this.installs[id] = { phase: 'failed', job, error: r.error });
      }
    }
  }
}

export function createFeatureStore(api: FeatureApi, opts?: FeatureStoreOptions): FeatureStore {
  return new FeatureStore(api, opts);
}

/** The app-wide store. */
export const features = createFeatureStore(backend);
