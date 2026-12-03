// install space (#210): before any package install, ask the router what it would take on the flash
// (`orbo.packages estimate`) and decide whether to go ahead, ask first, or refuse. One helper for
// every install path (Packages page, InstallCard / FeatureGate, apps); <InstallConfirm> renders it.
import type { ApiError, Backend, InstallEstimate, InstallTarget } from '$api';
import { t } from '$i18n';
import { describeError } from './describe';

/** Ask for confirmation when the install would bring the flash to this percentage or more. */
export const SPACE_WARN_PCT = 90;

export type SpaceLevel =
  /** Room to spare (below SPACE_WARN_PCT after the install). */
  | 'ok'
  /** Fits, but the flash would be SPACE_WARN_PCT % full or more: confirm first. */
  | 'warn'
  /** Does not fit: the router would refuse it (`no-space`). */
  | 'block'
  /** No estimate (older router, apk refused, network): go ahead, the router still checks. */
  | 'unknown';

export interface SpaceCheck {
  level: SpaceLevel;
  estimate?: InstallEstimate;
  error?: ApiError;
}

/** The level for an estimate. */
export function spaceLevel(e: InstallEstimate | null | undefined): SpaceLevel {
  if (!e) return 'unknown';
  if (!e.fits) return 'block';
  if (e.percent_after == null) return 'unknown';
  if (!e.needed || e.needed <= 0) return 'ok';
  return e.percent_after >= SPACE_WARN_PCT ? 'warn' : 'ok';
}

/** Figures for the dialog: used now → after (bytes and %), free left after the install. */
export function spaceFigures(e: InstallEstimate): {
  usedNow: number;
  usedAfter: number;
  freeNow: number;
  freeAfter: number;
  total: number;
  pctNow: number;
  pctAfter: number;
  needed: number;
} | null {
  if (e.total == null || e.used == null || e.free == null || e.needed == null) return null;
  const needed = Math.max(0, e.needed);
  return {
    usedNow: e.used,
    usedAfter: e.used + needed,
    freeNow: e.free,
    freeAfter: Math.max(0, e.free - needed),
    total: e.total,
    pctNow: e.percent_now ?? Math.floor((e.used * 100) / e.total),
    pctAfter: e.percent_after ?? Math.floor(((e.used + needed) * 100) / e.total),
    needed,
  };
}

/**
 * Asks the router what installing `target` would take. Never throws and never blocks on its own
 * failure: a backend without `packages.estimate` or an error gives `unknown`.
 */
export async function checkInstallSpace(
  api: Partial<Pick<Backend, 'packages'>>,
  target: InstallTarget,
): Promise<SpaceCheck> {
  if (!api.packages?.estimate) return { level: 'unknown' };
  try {
    const r = await api.packages.estimate(target);
    if (!r.ok) return { level: 'unknown', error: r.error };
    return { level: spaceLevel(r.data), estimate: r.data };
  } catch {
    return { level: 'unknown' };
  }
}

/**
 * #221: why an install was refused, in plain words. The router answers `invalid` with the field code
 * `not-found` (apk cannot find the package or one it needs; its own message is in the error, shown
 * in Technical details) or `no-space`; the generic "check the highlighted values" fits neither.
 */
export function describeInstallError(error: ApiError): { reason: string; fix: string } {
  const code = Object.values(error.fields ?? {})[0];
  if (error.kind === 'conflict') return { reason: t('pkg.job.busy'), fix: '' };
  if (code === 'no-space') return { reason: t('install.error.noSpace'), fix: t('install.error.noSpaceFix') };
  if (code === 'not-found')
    return { reason: t('install.error.notFound'), fix: t('install.error.notFoundFix') };
  const d = describeError(error);
  return { reason: d.reason, fix: d.fix };
}
