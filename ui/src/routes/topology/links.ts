// Network map connectors (#215): the SVG paths between node cards, computed from the cards' measured
// boxes. Hand-made layout, no library. Pure, no Svelte.

export interface Box {
  x: number;
  y: number;
  w: number;
  h: number;
}

/**
 * How a link leaves its parent and reaches its child.
 * - `curve`: bottom centre → top centre, a smooth S curve (Internet, uplinks, router to a group).
 * - `elbow`: down a rail near the parent's left edge, then right into the child's left side (group to
 *   its cards, cards to their devices, and router to a group in the one-column layout).
 */
export type Route = 'curve' | 'elbow';

export interface Wire {
  /** Path of the line. */
  d: string;
  /** Closed triangle at the child end, pointing along the line. */
  arrow: string;
}

/** Distance from the parent's left edge to the rail of an elbow. */
export const RAIL = 14;
const R = 8;
const ARROW = 6;

const f = (n: number) => +n.toFixed(1);

function head(x: number, y: number, dir: 'down' | 'right'): string {
  const a = ARROW,
    b = ARROW * 0.6;
  return dir === 'down'
    ? `M${f(x - b)} ${f(y - a)}L${f(x + b)} ${f(y - a)}L${f(x)} ${f(y)}Z`
    : `M${f(x - a)} ${f(y - b)}L${f(x - a)} ${f(y + b)}L${f(x)} ${f(y)}Z`;
}

/** The line from `a` (parent) to `b` (child). The line stops at the arrow's base. */
export function wire(a: Box, b: Box, route: Route): Wire {
  if (route === 'elbow') {
    const sx = a.x + Math.min(RAIL, a.w / 2),
      sy = a.y + a.h,
      ex = b.x,
      ey = b.y + b.h / 2;
    const r = Math.max(0, Math.min(R, ey - sy, ex - sx - ARROW));
    return {
      d: `M${f(sx)} ${f(sy)}V${f(ey - r)}Q${f(sx)} ${f(ey)} ${f(sx + r)} ${f(ey)}H${f(ex - ARROW)}`,
      arrow: head(ex, ey, 'right'),
    };
  }
  const sx = a.x + a.w / 2,
    sy = a.y + a.h,
    ex = b.x + b.w / 2,
    ey = b.y;
  const dx = ex - sx;
  if (Math.abs(dx) < 1) return { d: `M${f(sx)} ${f(sy)}V${f(ey - ARROW)}`, arrow: head(sx, ey, 'down') };
  const end = ey - ARROW;
  const m = (sy + end) / 2;
  return {
    d: `M${f(sx)} ${f(sy)}C${f(sx)} ${f(m)} ${f(ex)} ${f(m)} ${f(ex)} ${f(end)}`,
    arrow: head(ex, ey, 'down'),
  };
}
