// Guided connection check (#357): how a verdict is shown and where to fix it.
import type { CheckVerdict } from '$api';

export const checkTone = (v: CheckVerdict): 'success' | 'warning' | 'danger' =>
  v === 'ok' ? 'success' : v === 'backup' || v === 'portal' || v === 'web' ? 'warning' : 'danger';

/** The screen where it can be fixed; undefined: not in Orbo (a cable, the provider). */
export const checkFix = (v: CheckVerdict): string | undefined =>
  (
    ({ none: '/setup', wifi: '/wifi', 'dns-router': '/dns', dns: '/dns' }) as Partial<
      Record<CheckVerdict, string>
    >
  )[v];
