// Live-looking traffic. A rate wobbles around its mean with two slow sine waves; byte counters are
// the closed-form integral of that rate, so they only ever grow and need no stored state.
import { hash } from './clock';

const W1 = (2 * Math.PI) / 300; // 5 min swell
const W2 = (2 * Math.PI) / 47; // short ripple
const A1 = 0.3;
const A2 = 0.15;
// Per-second flicker, so the dashboard's Live chart (#311) moves like a real line does.
const W3 = (2 * Math.PI) / 9;
const A3 = 0.12;

function phases(key: string, seed: number): [number, number] {
  const h = hash(key, seed);
  return [((h & 0xffff) / 0x10000) * 2 * Math.PI, ((h >>> 16) / 0x10000) * 2 * Math.PI];
}

/** Instant rate (same unit as `mean`) at `t` seconds. */
export function rateAt(mean: number, t: number, key: string, seed: number): number {
  const [p1, p2] = phases(key, seed);
  return (
    mean * (1 + A1 * Math.sin(W1 * t + p1) + A2 * Math.sin(W2 * t + p2) + A3 * Math.sin(W3 * t + p1 + p2))
  );
}

/** Integral of `rateAt` from 0 to `t` seconds: what a counter has accumulated. */
export function totalAt(mean: number, t: number, key: string, seed: number): number {
  const [p1, p2] = phases(key, seed);
  return (
    mean *
    (t +
      (A1 / W1) * (Math.cos(p1) - Math.cos(W1 * t + p1)) +
      (A2 / W2) * (Math.cos(p2) - Math.cos(W2 * t + p2)) +
      (A3 / W3) * (Math.cos(p1 + p2) - Math.cos(W3 * t + p1 + p2)))
  );
}

/** Mbit/s to bytes/s. */
export const mbps = (n: number) => (n * 1e6) / 8;
