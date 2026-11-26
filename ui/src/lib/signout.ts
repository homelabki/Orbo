// settings (#64): "Sign out after" — the idle timeout this browser asks for at sign-in (rpcd
// session timeout, refreshed by every call). Stored per browser, like the theme.
const KEY = 'orbo.signOutAfter';

/** Choices, seconds. */
export const SIGN_OUT_CHOICES = [3600, 4 * 3600, 12 * 3600, 24 * 3600, 7 * 86_400] as const;
/** Without a choice: 30 minutes, or 12 hours with "Keep me signed in". */
export const DEFAULT_SHORT = 1800;
export const DEFAULT_LONG = 12 * 3600;

export function getSignOutAfter(): number | null {
  try {
    const v = Number(localStorage.getItem(KEY));
    return (SIGN_OUT_CHOICES as readonly number[]).includes(v) ? v : null;
  } catch {
    return null;
  }
}

export function setSignOutAfter(seconds: number): void {
  try {
    localStorage.setItem(KEY, String(seconds));
  } catch {
    /* storage unavailable: the default stays */
  }
}

/** The timeout to ask for at sign-in. */
export function loginTimeout(keep: boolean): number {
  const pref = getSignOutAfter();
  if (pref === null) return keep ? DEFAULT_LONG : DEFAULT_SHORT;
  return keep ? Math.max(pref, DEFAULT_LONG) : pref;
}
