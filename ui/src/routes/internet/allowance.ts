// data allowance (#363): numbers and dates of the card, and the form of its dialog. Pure.
import type { AllowanceInput, AllowanceStatus, UplinkAllowance, UplinkId } from '$api';
import { t } from '$i18n';

export const WARN_PCT = 80;

/** Decimal units, as operators sell them: "850 MB", "12.4 GB", "120 GB". */
export function dataAmount(bytes: number): string {
  const trim = (n: number) => (n >= 100 ? Math.round(n) : Math.floor(n * 10) / 10);
  if (bytes < 1e9) return t('unit.mb', { n: Math.floor(bytes / 1e6) });
  if (bytes < 1e12) return t('unit.gb', { n: trim(bytes / 1e9) });
  return t('unit.tb', { n: trim(bytes / 1e12) });
}

/** Whole percent used, rounded down: 100 only once the allowance is used up. */
export const usedPct = (a: UplinkAllowance) => (a.limit ? Math.floor(((a.used ?? 0) / a.limit) * 100) : 0);

export const usedTone = (pct: number) =>
  pct >= 100 ? ('danger' as const) : pct >= WARN_PCT ? ('warning' as const) : undefined;

export const resetDate = (ts: number) =>
  new Date(ts * 1000).toLocaleDateString([], { day: 'numeric', month: 'long' });

/** The uplinks that are cut, or about to be. */
export const cutUplinks = (s: AllowanceStatus | undefined) =>
  (s?.uplinks ?? []).filter((u) => u.state === 'cut' || u.state === 'cutting');

/** "12,5" or "12.5" GB → MB; null when it is not a number the router takes. */
export function parseGb(text: string, min = 1): number | null {
  const s = text.trim().replace(',', '.');
  if (!/^\d{1,7}(\.\d+)?$/.test(s)) return null;
  const mb = Math.round(Number(s) * 1000);
  return mb >= min && mb <= 1e9 ? mb : null;
}

export const gbText = (bytes: number) => String(Math.round(bytes / 1e7) / 100);

export interface AllowanceForm {
  limit: string;
  day: string;
  cutoff: boolean;
  used: string;
}

export const formOf = (a: UplinkAllowance): AllowanceForm => ({
  limit: a.limit ? gbText(a.limit) : '',
  day: String(a.reset_day ?? 1),
  cutoff: !!a.cutoff,
  used: gbText(a.used ?? 0),
});

/**
 * The `set` arguments, or the fields that are wrong. The usage is sent only when it was edited: the
 * router keeps counting while the dialog is open.
 */
export function inputOf(
  id: UplinkId,
  f: AllowanceForm,
  was: AllowanceForm,
): { input: AllowanceInput } | { errors: Partial<Record<keyof AllowanceForm, boolean>> } {
  const limit = parseGb(f.limit);
  const edited = f.used.trim() !== was.used;
  const used = edited ? parseGb(f.used, 0) : 0;
  if (limit === null || used === null) return { errors: { limit: limit === null, used: used === null } };
  return {
    input: {
      uplink: id,
      enabled: true,
      limit_mb: limit,
      reset_day: Number(f.day),
      cutoff: f.cutoff,
      ...(edited ? { correct: true, used_mb: used } : {}),
    },
  };
}
