// self-update (#225): Settings › About checks Orbo's feed and updates Orbo through the apk job flow
// of `orbo.packages` (docs/api.md). The update replaces this very UI (its static files and the
// router plugins), so following it tolerates failed calls while rpcd and uhttpd reload, then waits
// for the router to answer with the new version before the page reloads.
import type { Backend, OrboSelf, PackageJob, Result } from '$api';

export const RELEASES_URL = 'https://github.com/homelabki/Orbo/releases';

/** `1.0.2-r1` → `1.0.2` (apk's package release dropped). */
export function plainVersion(v: string): string {
  return v.replace(/-r\d+$/, '');
}

/** The GitHub release page with the notes of an apk version. */
export function releaseUrl(v: string): string {
  return `${RELEASES_URL}/tag/v${plainVersion(v)}`;
}

/** `f876b083…5710`, the short form the release notes and docs/install.md use. */
export function shortFingerprint(f: string): string {
  return f.length > 12 ? `${f.slice(0, 8)}…${f.slice(-4)}` : f;
}

export interface Timing {
  /** Between two polls, ms. */
  interval: number;
  /** Give up after, ms. */
  timeout: number;
  sleep: (ms: number) => Promise<void>;
  now: () => number;
}

export const TIMING: Timing = {
  interval: 1500,
  timeout: 5 * 60_000,
  sleep: (ms) => new Promise((r) => setTimeout(r, ms)),
  now: () => Date.now(),
};

type Api = Pick<Backend, 'packages'>;

/**
 * Polls a job until it ends. Failed calls are retried until the timeout (rpcd reloads during an
 * upgrade of Orbo). Returns the last view, or null when it never ended or could not be read.
 */
export async function followJob(
  api: Api,
  job: PackageJob,
  onJob: (j: PackageJob) => void,
  timing: Timing = TIMING,
): Promise<PackageJob | null> {
  const end = timing.now() + timing.timeout;
  let last = job;
  while (last.state === 'running') {
    if (timing.now() >= end) return null;
    await timing.sleep(timing.interval);
    const r = await api.packages.job(job.id);
    if (!r.ok) continue;
    last = r.data;
    onJob(last);
  }
  return last;
}

/**
 * Check for updates: `apk update` as a job, then `self`. `onJob` follows the update job.
 * Returns the fresh view, or the error that stopped it.
 */
export async function checkForUpdate(
  api: Api,
  onJob: (j: PackageJob) => void = () => {},
  timing: Timing = TIMING,
): Promise<Result<OrboSelf> | { ok: false; job: PackageJob }> {
  const start = await api.packages.update();
  if (!start.ok) return start;
  onJob(start.data);
  const end = await followJob(api, start.data, onJob, timing);
  // A failed `apk update` (one feed unreachable) still leaves the other lists fresh: show what
  // apk knows, and the failure next to it.
  const s = await api.packages.self();
  if (end?.state === 'failed' && s.ok && !s.data.available) return { ok: false, job: end };
  return s;
}

/**
 * After the upgrade job: polls `self` until the router answers with `target` (or any version other
 * than `from`). True when it did before the timeout.
 */
export async function waitForVersion(
  api: Api,
  from: string,
  target: string,
  timing: Timing = TIMING,
): Promise<boolean> {
  const end = timing.now() + timing.timeout;
  for (;;) {
    const r = await api.packages.self();
    if (r.ok && r.data.installed && (r.data.installed === target || r.data.installed !== from)) return true;
    if (timing.now() >= end) return false;
    await timing.sleep(timing.interval);
  }
}

/**
 * Loads the new UI: the old bundle's chunks are gone from the router, so fetch index.html past the
 * browser cache first, then reload.
 */
export async function hardReload(loc: Pick<Location, 'reload' | 'href'> = location): Promise<void> {
  try {
    await fetch(new URL('index.html', loc.href), { cache: 'reload' });
  } catch {
    // Reload anyway: the next load asks the router again.
  }
  loc.reload();
}
