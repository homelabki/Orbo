// Increasing delay after failed sign-ins: 2, 4, 8, 16, 32, then 60 seconds. Kept in sessionStorage so a
// reload does not reset it. This only slows down someone at the keyboard; rpcd itself does not rate-limit.
const KEY = 'orbo.login.throttle';
const MAX = 60;

export interface Throttle {
  fails: number;
  /** ms timestamp before which the button stays disabled. */
  until: number;
}

export function delayFor(fails: number): number {
  return fails <= 0 ? 0 : Math.min(MAX, 2 ** fails);
}

export function readThrottle(): Throttle {
  try {
    const v = JSON.parse(sessionStorage.getItem(KEY) ?? 'null') as Throttle | null;
    if (v && Number.isFinite(v.fails) && Number.isFinite(v.until)) return v;
  } catch {
    /* fall through */
  }
  return { fails: 0, until: 0 };
}

/** Record a wrong password; returns the new state (delay in seconds is `delayFor(fails)`). */
export function recordFailure(now = Date.now()): Throttle {
  const fails = readThrottle().fails + 1;
  const t = { fails, until: now + delayFor(fails) * 1000 };
  try {
    sessionStorage.setItem(KEY, JSON.stringify(t));
  } catch {
    /* this page only */
  }
  return t;
}

export function clearThrottle(): void {
  try {
    sessionStorage.removeItem(KEY);
  } catch {
    /* nothing stored */
  }
}

/** Whole seconds left, rounded up. */
export function secondsLeft(t: Throttle, now = Date.now()): number {
  return Math.max(0, Math.ceil((t.until - now) / 1000));
}
