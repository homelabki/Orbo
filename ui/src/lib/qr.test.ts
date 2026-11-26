// The QR encoder ($lib/qr, vpn screen #52). Decoding was checked with jsQR for every version 1–40 at
// L and M while writing it; these tests pin the structure so a regression shows.
import { describe, expect, it } from 'vitest';
import { capacity, encodeQr, penalty, qrPath } from './qr';

/** Read the 15 format bits next to the top-left finder and undo the mask pattern. */
function formatBits(m: boolean[][]): number {
  let bits = 0;
  const at = (x: number, y: number) => (m[y]![x] ? 1 : 0);
  const order: [number, number][] = [
    [8, 0],
    [8, 1],
    [8, 2],
    [8, 3],
    [8, 4],
    [8, 5],
    [8, 7],
    [8, 8],
    [7, 8],
    [5, 8],
    [4, 8],
    [3, 8],
    [2, 8],
    [1, 8],
    [0, 8],
  ];
  order.forEach(([x, y], i) => (bits |= at(x, y) << i));
  return bits ^ 0x5412;
}

const WG = [
  '[Interface]',
  `PrivateKey = ${'a'.repeat(43)}=`,
  'Address = 10.8.0.4/32',
  'DNS = 10.8.0.1',
  '',
  '[Peer]',
  'PublicKey = hR3n9xVq2LkT8mYc0pWzFs6bJ4dA1uGeKoN7iXyQ5Ew=',
  'Endpoint = orbo-home.duckdns.org:51820',
  'AllowedIPs = 10.8.0.0/24, 192.168.1.0/24',
  'PersistentKeepalive = 25',
  '',
].join('\n');

describe('encodeQr', () => {
  it('knows the byte-mode capacities of the standard', () => {
    expect([
      capacity(1, 'L'),
      capacity(1, 'M'),
      capacity(10, 'M'),
      capacity(13, 'M'),
      capacity(40, 'L'),
    ]).toEqual([17, 14, 213, 331, 2953]);
  });

  it('picks the smallest version that fits', () => {
    expect(encodeQr('hello')!.version).toBe(1);
    expect(encodeQr('x'.repeat(15))!.version).toBe(2);
    expect(encodeQr('x'.repeat(2331), 'M')!.version).toBe(40);
    expect(encodeQr('x'.repeat(2332), 'M')).toBeNull();
  });

  it('fits a WireGuard config at level M in a scannable size', () => {
    const q = encodeQr(WG)!;
    expect(q.version).toBeLessThanOrEqual(13);
    expect(q.size).toBe(q.version * 4 + 17);
  });

  it('draws the finder patterns, timing and the dark module', () => {
    const q = encodeQr(WG)!;
    const n = q.size;
    const ring = (cx: number, cy: number) =>
      [-3, -2, -1, 0, 1, 2, 3].map((d) => (q.modules[cy - 3]![cx + d] ? 1 : 0)).join('');
    expect(ring(3, 3)).toBe('1111111');
    expect(ring(n - 4, 3)).toBe('1111111');
    expect(ring(3, n - 4)).toBe('1111111');
    expect(q.modules[3]![3]).toBe(true);
    expect(q.modules[7]![7]).toBe(false); // separator
    for (let i = 8; i < n - 8; i++) expect(q.modules[6]![i]).toBe(i % 2 === 0);
    expect(q.modules[n - 8]![8]).toBe(true);
  });

  it('writes valid format information for the level and the chosen mask', () => {
    for (const ecc of ['L', 'M'] as const) {
      const q = encodeQr(WG, ecc)!;
      const f = formatBits(q.modules);
      expect(f >> 13).toBe(ecc === 'L' ? 1 : 0);
      expect((f >> 10) & 7).toBe(q.mask);
    }
  });

  it('is deterministic and encodes UTF-8', () => {
    expect(qrPath(encodeQr(WG)!)).toBe(qrPath(encodeQr(WG)!));
    expect(encodeQr('é'.repeat(8), 'L')!.version).toBe(1); // 16 bytes
    expect(encodeQr('é'.repeat(9), 'L')!.version).toBe(2);
  });

  it('scores uniform symbols worse than mixed ones', () => {
    const flat = Array.from({ length: 21 }, () => new Array<boolean>(21).fill(false));
    const check = Array.from({ length: 21 }, (_, y) =>
      Array.from({ length: 21 }, (_, x) => (x + y) % 2 === 0),
    );
    expect(penalty(flat)).toBeGreaterThan(penalty(check));
  });
});
