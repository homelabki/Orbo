// Time and randomness for the mock. Everything the mock simulates (traffic, countdowns, health
// checks, lease expiry, package jobs) is a pure function of `clock.now()` and the seed, so tests can
// fast-forward a manual clock and get the same numbers every run.

export interface Clock {
  /** Milliseconds since the Unix epoch, like `Date.now()`. */
  now(): number;
}

export const systemClock: Clock = { now: () => Date.now() };

export interface ManualClock extends Clock {
  /** Move time forward by `ms`. */
  advance(ms: number): void;
  set(ms: number): void;
}

/** A clock that only moves when told to. Default start: Sun 22 Nov 2026, 14:02 Paris time. */
export function manualClock(start = Date.UTC(2026, 10, 22, 13, 2, 0)): ManualClock {
  let t = start;
  return {
    now: () => t,
    advance: (ms) => void (t += ms),
    set: (ms) => void (t = ms),
  };
}

/** mulberry32: tiny seeded PRNG, good enough for demo jitter. */
export function rng(seed: number): () => number {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/** Stable 32-bit hash of a string (FNV-1a), used to derive per-device phases from the seed. */
export function hash(s: string, seed = 0): number {
  let h = (0x811c9dc5 ^ seed) >>> 0;
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i);
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return h;
}

/** Deterministic value in [0, 1) for a key, a seed and a time bucket. */
export function noise(key: string, seed: number, bucket = 0): number {
  return rng(hash(key, seed) ^ Math.imul(bucket | 0, 0x9e3779b1))();
}
