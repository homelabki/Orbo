/**
 * Timing budgets for performance tests that also run on the shared CI runner.
 *
 * A fixed millisecond budget is flaky on a busy machine (#174): the same code that takes 20 ms on a
 * laptop takes 55 ms on the runner while other jobs run. `budget(ms)` scales a budget written for a
 * normal developer machine by how slow this machine is right now, measured with a small reference
 * workload (string building, lower-casing, sorting). The factor is clamped to [1, 4], so a real
 * regression (an accidental O(n²)) still fails, even on a slow runner.
 */

/** Best-of-5 time of the reference workload on the machine the budgets were written for (ms). */
export const REFERENCE_MS = 2;

function workload(): number {
  const words: string[] = [];
  for (let i = 0; i < 20000; i++) words.push(`Device ${i} ${(i * 7919).toString(16)}`.toLowerCase());
  words.sort();
  let hits = 0;
  for (const w of words) if (w.includes('a1')) hits++;
  return hits;
}

/** Best of `runs` timings of `fn` in ms, so one GC pause or context switch does not decide. */
export function bestOf(runs: number, fn: () => unknown): number {
  let best = Infinity;
  for (let i = 0; i < runs; i++) {
    const start = performance.now();
    fn();
    best = Math.min(best, performance.now() - start);
  }
  return best;
}

/** How much slower than the reference machine this one is right now (1 to 4). */
export function slowdown(): number {
  const measured = bestOf(5, workload);
  return Math.min(4, Math.max(1, measured / REFERENCE_MS));
}

/** `ms` scaled for this machine; call it next to the measurement so both see the same load. */
export function budget(ms: number): number {
  return ms * slowdown();
}
