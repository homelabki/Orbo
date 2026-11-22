// Fixtures for the States section of the gallery: a private, signed-in mock router (memory only, so the
// gallery never touches the demo's session), a feature store on it whose next install can be made to
// fail, and a connection store whose router can be "unplugged". Gallery only; never in the router build.
import type { Backend, FeatureId, PackageJob, Result } from '$api';
import { createMockBackend } from '../../mock/backend';
import { createConnection } from '$lib/states/connection.svelte';
import { createFeatureStore } from '$lib/states/features.svelte';

const mock = createMockBackend({ latency: 150 });
const signedIn = mock.session.login('root', 'gallery');

const sim = $state({ failNextInstall: false, routerDown: false });

const FAILED_LOG = [
  'fetch https://downloads.openwrt.org/releases/25.12.0/packages/aarch64_cortex-a53/packages/packages.adb',
  'ERROR: https://downloads.openwrt.org/releases/25.12.0/packages/aarch64_cortex-a53/packages/packages.adb: temporary error (try again later)',
  'ERROR: unable to select packages:',
  '  nlbwmon (no such package):',
  '    required by: world[nlbwmon]',
];
let failSeq = 0;
// eslint-disable-next-line svelte/prefer-svelte-reactivity -- bookkeeping, never rendered
const failing = new Map<string, number>();

const api: Pick<Backend, 'features'> = {
  features: {
    async list() {
      await signedIn;
      return mock.features.list();
    },
    async install(id) {
      await signedIn;
      if (!sim.failNextInstall) return mock.features.install(id);
      sim.failNextInstall = false;
      const jid = `fail-${++failSeq}`;
      failing.set(jid, 0);
      return { ok: true, data: { id: jid, state: 'running', progress: 0.1, log: FAILED_LOG.slice(0, 1) } };
    },
    async job(id) {
      await signedIn;
      const polls = failing.get(id);
      if (polls === undefined) return mock.features.job(id);
      failing.set(id, polls + 1);
      const job: PackageJob =
        polls < 1
          ? { id, state: 'running', progress: 0.3, log: FAILED_LOG.slice(0, 2) }
          : { id, state: 'failed', log: FAILED_LOG, error: 'apk add exited with status 1' };
      return { ok: true, data: job };
    },
  },
};

export const galleryFeatures = createFeatureStore(api, { connection: null });

const unreachable: Result<never> = {
  ok: false,
  error: { kind: 'network', message: 'TypeError: Failed to fetch', call: 'system.board' },
};

export const galleryConnection = createConnection({
  probe: async () => (sim.routerDown ? unreachable : { ok: true, data: {} }),
});

export const simulate = {
  get failNextInstall() {
    return sim.failNextInstall;
  },
  set failNextInstall(v: boolean) {
    sim.failNextInstall = v;
  },
  /** Unplug the gallery's router: the next calls fail with a network error. */
  unplug() {
    sim.routerDown = true;
    galleryConnection.report(unreachable);
  },
  /** Plug it back in: the next probe (countdown or Retry now) clears the banner. */
  plugIn() {
    sim.routerDown = false;
  },
  get routerDown() {
    return sim.routerDown;
  },
  /** Restore the fixtures (nlbwmon missing again). */
  reset() {
    mock.demo.reset();
    void mock.session.login('root', 'gallery').then(() => galleryFeatures.refresh());
    for (const id of Object.keys(galleryFeatures.installs)) galleryFeatures.dismiss(id as FeatureId);
  },
};
