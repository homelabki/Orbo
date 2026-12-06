// QR codes in the browser, no library and no request (VPN configs #52, Wi-Fi join codes #32): byte
// mode, error correction L or M, versions 1–40, the mask with the lowest penalty, as ISO/IEC 18004
// describes it (tables from the standard). A WireGuard config is ~300 bytes: version 13 at level M.
// Rendered as SVG by $lib/components/QrCode.svelte and src/routes/wifi/Qr.svelte.

export type Ecc = 'L' | 'M';

/** Error-correction codewords per block, and number of blocks, for versions 1–40 (index 0 unused). */
const ECC_PER_BLOCK: Record<Ecc, number[]> = {
  L: [
    0, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28, 28, 28, 30, 30, 26, 28,
    30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30,
  ],
  M: [
    0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26, 26, 28, 28, 28, 28, 28,
    28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28,
  ],
};
const BLOCKS: Record<Ecc, number[]> = {
  L: [
    0, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8, 8, 9, 9, 10, 12, 12, 12, 13, 14, 15, 16,
    17, 18, 19, 19, 20, 21, 22, 24, 25,
  ],
  M: [
    0, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16, 17, 17, 18, 20, 21, 23, 25, 26, 28,
    29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49,
  ],
};
/** Format information bits of each level. */
const ECC_BITS: Record<Ecc, number> = { L: 1, M: 0 };

/** A QR code: `size` × `size` modules, `dark(x, y)`. */
export interface QrCode {
  version: number;
  size: number;
  ecc: Ecc;
  mask: number;
  modules: boolean[][];
}

function rawModules(ver: number): number {
  let n = (16 * ver + 128) * ver + 64;
  if (ver >= 2) {
    const align = Math.floor(ver / 7) + 2;
    n -= (25 * align - 10) * align - 55;
    if (ver >= 7) n -= 36;
  }
  return n;
}

/** Data codewords of a version and level. */
export function dataCodewords(ver: number, ecc: Ecc): number {
  return Math.floor(rawModules(ver) / 8) - ECC_PER_BLOCK[ecc][ver]! * BLOCKS[ecc][ver]!;
}

/** Bytes a version holds in byte mode. */
export function capacity(ver: number, ecc: Ecc): number {
  return Math.floor((dataCodewords(ver, ecc) * 8 - 4 - (ver < 10 ? 8 : 16)) / 8);
}

/* ── Reed–Solomon over GF(256), polynomial 0x11D ─────────────────────── */

function mul(x: number, y: number): number {
  let z = 0;
  for (let i = 7; i >= 0; i--) {
    z = (z << 1) ^ ((z >>> 7) * 0x11d);
    z ^= ((y >>> i) & 1) * x;
  }
  return z;
}

function divisor(degree: number): number[] {
  const out = new Array<number>(degree).fill(0);
  out[degree - 1] = 1;
  let root = 1;
  for (let i = 0; i < degree; i++) {
    for (let j = 0; j < degree; j++) {
      out[j] = mul(out[j]!, root);
      if (j + 1 < degree) out[j] = out[j]! ^ out[j + 1]!;
    }
    root = mul(root, 0x02);
  }
  return out;
}

function remainder(data: number[], div: number[]): number[] {
  const out = new Array<number>(div.length).fill(0);
  for (const b of data) {
    const factor = b ^ out.shift()!;
    out.push(0);
    div.forEach((c, i) => (out[i] = out[i]! ^ mul(c, factor)));
  }
  return out;
}

/* ── codewords ───────────────────────────────────────────────────────── */

function codewords(bytes: Uint8Array, ver: number, ecc: Ecc): number[] {
  const bits: number[] = [];
  const put = (v: number, n: number) => {
    for (let i = n - 1; i >= 0; i--) bits.push((v >>> i) & 1);
  };
  put(0b0100, 4);
  put(bytes.length, ver < 10 ? 8 : 16);
  for (const b of bytes) put(b, 8);
  const cap = dataCodewords(ver, ecc) * 8;
  put(0, Math.min(4, cap - bits.length));
  put(0, (8 - (bits.length % 8)) % 8);
  for (let pad = 0xec; bits.length < cap; pad ^= 0xec ^ 0x11) put(pad, 8);
  const data: number[] = [];
  for (let i = 0; i < bits.length; i += 8) data.push(bits.slice(i, i + 8).reduce((a, b) => (a << 1) | b, 0));

  const nblocks = BLOCKS[ecc][ver]!;
  const eccLen = ECC_PER_BLOCK[ecc][ver]!;
  const raw = Math.floor(rawModules(ver) / 8);
  const short = nblocks - (raw % nblocks);
  const shortLen = Math.floor(raw / nblocks);
  const div = divisor(eccLen);
  const blocks: number[][] = [];
  for (let i = 0, k = 0; i < nblocks; i++) {
    const d = data.slice(k, k + shortLen - eccLen + (i < short ? 0 : 1));
    k += d.length;
    const e = remainder(d, div);
    if (i < short) d.push(0);
    blocks.push([...d, ...e]);
  }
  const out: number[] = [];
  for (let i = 0; i < blocks[0]!.length; i++)
    blocks.forEach((b, j) => {
      if (i !== shortLen - eccLen || j >= short) out.push(b[i]!);
    });
  return out;
}

/* ── the matrix ──────────────────────────────────────────────────────── */

function alignment(ver: number, size: number): number[] {
  if (ver === 1) return [];
  const n = Math.floor(ver / 7) + 2;
  const step = ver === 32 ? 26 : Math.ceil((ver * 4 + 4) / (n * 2 - 2)) * 2;
  const out = [6];
  for (let pos = size - 7; out.length < n; pos -= step) out.splice(1, 0, pos);
  return out;
}

const MASKS: ((x: number, y: number) => boolean)[] = [
  (x, y) => (x + y) % 2 === 0,
  (_, y) => y % 2 === 0,
  (x) => x % 3 === 0,
  (x, y) => (x + y) % 3 === 0,
  (x, y) => (Math.floor(x / 3) + Math.floor(y / 2)) % 2 === 0,
  (x, y) => ((x * y) % 2) + ((x * y) % 3) === 0,
  (x, y) => (((x * y) % 2) + ((x * y) % 3)) % 2 === 0,
  (x, y) => (((x + y) % 2) + ((x * y) % 3)) % 2 === 0,
];

class Matrix {
  size: number;
  m: boolean[][];
  fn: boolean[][];
  constructor(size: number) {
    this.size = size;
    this.m = Array.from({ length: size }, () => new Array<boolean>(size).fill(false));
    this.fn = Array.from({ length: size }, () => new Array<boolean>(size).fill(false));
  }
  set(x: number, y: number, dark: boolean) {
    this.m[y]![x] = dark;
    this.fn[y]![x] = true;
  }
}

function finder(q: Matrix, cx: number, cy: number) {
  for (let dy = -4; dy <= 4; dy++)
    for (let dx = -4; dx <= 4; dx++) {
      const x = cx + dx;
      const y = cy + dy;
      const d = Math.max(Math.abs(dx), Math.abs(dy));
      if (x >= 0 && x < q.size && y >= 0 && y < q.size) q.set(x, y, d !== 2 && d !== 4);
    }
}

function format(q: Matrix, ecc: Ecc, mask: number) {
  const data = (ECC_BITS[ecc] << 3) | mask;
  let rem = data;
  for (let i = 0; i < 10; i++) rem = (rem << 1) ^ ((rem >>> 9) * 0x537);
  const bits = ((data << 10) | rem) ^ 0x5412;
  const bit = (i: number) => ((bits >>> i) & 1) === 1;
  const n = q.size;
  for (let i = 0; i <= 5; i++) q.set(8, i, bit(i));
  q.set(8, 7, bit(6));
  q.set(8, 8, bit(7));
  q.set(7, 8, bit(8));
  for (let i = 9; i < 15; i++) q.set(14 - i, 8, bit(i));
  for (let i = 0; i < 8; i++) q.set(n - 1 - i, 8, bit(i));
  for (let i = 8; i < 15; i++) q.set(8, n - 15 + i, bit(i));
  q.set(8, n - 8, true);
}

function functionPatterns(q: Matrix, ver: number) {
  const n = q.size;
  for (let i = 0; i < n; i++) {
    q.set(6, i, i % 2 === 0);
    q.set(i, 6, i % 2 === 0);
  }
  finder(q, 3, 3);
  finder(q, n - 4, 3);
  finder(q, 3, n - 4);
  const pos = alignment(ver, n);
  const last = pos.length - 1;
  pos.forEach((x, i) =>
    pos.forEach((y, j) => {
      if ((i === 0 && j === 0) || (i === 0 && j === last) || (i === last && j === 0)) return;
      for (let dy = -2; dy <= 2; dy++)
        for (let dx = -2; dx <= 2; dx++) q.set(x + dx, y + dy, Math.max(Math.abs(dx), Math.abs(dy)) !== 1);
    }),
  );
  format(q, 'L', 0); // reserve the format area; drawn for real per mask
  if (ver >= 7) {
    let rem = ver;
    for (let i = 0; i < 12; i++) rem = (rem << 1) ^ ((rem >>> 11) * 0x1f25);
    const bits = (ver << 12) | rem;
    for (let i = 0; i < 18; i++) {
      const dark = ((bits >>> i) & 1) === 1;
      const a = n - 11 + (i % 3);
      const b = Math.floor(i / 3);
      q.set(a, b, dark);
      q.set(b, a, dark);
    }
  }
}

function place(q: Matrix, data: number[]) {
  const n = q.size;
  let i = 0;
  for (let right = n - 1; right >= 1; right -= 2) {
    if (right === 6) right = 5;
    for (let vert = 0; vert < n; vert++)
      for (let j = 0; j < 2; j++) {
        const x = right - j;
        const up = ((right + 1) & 2) === 0;
        const y = up ? n - 1 - vert : vert;
        if (!q.fn[y]![x] && i < data.length * 8) {
          q.m[y]![x] = ((data[i >>> 3]! >>> (7 - (i & 7))) & 1) === 1;
          i++;
        }
      }
  }
}

function applyMask(q: Matrix, mask: number) {
  const f = MASKS[mask]!;
  for (let y = 0; y < q.size; y++)
    for (let x = 0; x < q.size; x++) if (!q.fn[y]![x] && f(x, y)) q.m[y]![x] = !q.m[y]![x];
}

/** ISO/IEC 18004 § 7.8.3 penalty (N1 runs, N2 blocks, N3 finder-like, N4 balance). */
export function penalty(m: boolean[][]): number {
  const n = m.length;
  let score = 0;
  const line = (get: (i: number) => boolean) => {
    let s = 0;
    let run = 1;
    for (let i = 1; i <= n; i++) {
      if (i < n && get(i) === get(i - 1)) run++;
      else {
        if (run >= 5) s += run - 2;
        run = 1;
      }
    }
    // 1:1:3:1:1 with 4 light modules on one side (outside the symbol counts as light).
    const at = (i: number) => i >= 0 && i < n && get(i);
    for (let i = -4; i < n; i++) {
      const core = at(i) && !at(i + 1) && at(i + 2) && at(i + 3) && at(i + 4) && !at(i + 5) && at(i + 6);
      if (!core) continue;
      const before = !at(i - 1) && !at(i - 2) && !at(i - 3) && !at(i - 4);
      const after = !at(i + 7) && !at(i + 8) && !at(i + 9) && !at(i + 10);
      if (before || after) s += 40;
    }
    return s;
  };
  for (let y = 0; y < n; y++) score += line((x) => m[y]![x]!);
  for (let x = 0; x < n; x++) score += line((y) => m[y]![x]!);
  let dark = 0;
  for (let y = 0; y < n; y++)
    for (let x = 0; x < n; x++) {
      if (m[y]![x]) dark++;
      if (x < n - 1 && y < n - 1) {
        const c = m[y]![x];
        if (c === m[y]![x + 1] && c === m[y + 1]![x] && c === m[y + 1]![x + 1]) score += 3;
      }
    }
  const total = n * n;
  score += (Math.ceil(Math.abs(dark * 20 - total * 10) / total) - 1) * 10;
  return score;
}

/**
 * Encode `text` (UTF-8) in the smallest version that fits; null when it is too long (> ~2.3 kB). `mask`
 * forces a mask pattern 0–7 (tests); otherwise the lowest penalty wins.
 */
export function encodeQr(text: string, ecc: Ecc = 'M', mask?: number): QrCode | null {
  const bytes = new TextEncoder().encode(text);
  let ver = 1;
  while (ver <= 40 && capacity(ver, ecc) < bytes.length) ver++;
  if (ver > 40) return null;
  const size = ver * 4 + 17;
  const base = new Matrix(size);
  functionPatterns(base, ver);
  place(base, codewords(bytes, ver, ecc));
  let best: { mask: number; m: boolean[][]; score: number } | null = null;
  for (let k = mask ?? 0; k < (mask ?? 7) + 1; k++) {
    const q = new Matrix(size);
    q.m = base.m.map((r) => [...r]);
    q.fn = base.fn;
    applyMask(q, k);
    format(q, ecc, k);
    const score = penalty(q.m);
    if (!best || score < best.score) best = { mask: k, m: q.m, score };
  }
  return { version: ver, size, ecc, mask: best!.mask, modules: best!.m };
}

/** SVG path data for the dark modules, offset by a 4-module quiet zone (viewBox `0 0 size+8 size+8`). */
export function qrPath(q: QrCode): string {
  let d = '';
  for (let y = 0; y < q.size; y++)
    for (let x = 0; x < q.size; x++) if (q.modules[y]![x]) d += `M${x + 4} ${y + 4}h1v1h-1z`;
  return d;
}
