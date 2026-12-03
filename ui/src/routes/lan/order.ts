// Port order (#212): the user's left-to-right order of the ports, as printed on the case. Stored router-side in
// `orbo.main.port_order` (a list of `PortInfo.device`) and applied by `orbo.ports list`, so every screen and
// browser shows the same order; ports the list does not name follow in board order. Pure, unit-tested.
import type { ChangeOp } from '$api';

/** `items` with the one at `from` moved to `to` (both clamped to the list). */
export function moveTo<T>(items: readonly T[], from: number, to: number): T[] {
  const out = [...items];
  if (from < 0 || from >= out.length) return out;
  const [x] = out.splice(from, 1);
  out.splice(Math.max(0, Math.min(out.length, to)), 0, x!);
  return out;
}

/** The change that saves `next` (devices left to right), or nothing when it is the order shown now. */
export function portOrderOps(current: readonly string[], next: readonly string[]): ChangeOp[] {
  if (current.length === next.length && current.every((d, i) => d === next[i])) return [];
  return [{ op: 'set', config: 'orbo', section: 'main', values: { port_order: [...next] } }];
}
