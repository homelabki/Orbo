// SMB users (#170): the NT hash ksmbd stores for a password (MD4 of the UTF-16LE password, RFC 1320),
// in base64 as `ksmbd.adduser` writes it. Computed here so the password itself never leaves the
// browser: only the hash is staged (`ksmbd` `orbo_user` `password_hash`). MD4 is what SMB uses; it
// is not a choice of Orbo's.

export function md4(bytes: Uint8Array): Uint8Array {
  const n = ((bytes.length + 8) >> 6) + 1;
  const w = new Uint32Array(n * 16);
  for (let i = 0; i < bytes.length; i++) w[i >> 2]! |= bytes[i]! << ((i & 3) * 8);
  w[bytes.length >> 2]! |= 0x80 << ((bytes.length & 3) * 8);
  w[n * 16 - 2] = bytes.length * 8;
  const h = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476];
  const rot = (x: number, s: number) => (x << s) | (x >>> (32 - s));
  const F = (x: number, y: number, z: number) => (x & y) | (~x & z);
  const G = (x: number, y: number, z: number) => (x & y) | (x & z) | (y & z);
  const H = (x: number, y: number, z: number) => x ^ y ^ z;
  for (let b = 0; b < n * 16; b += 16) {
    let [a, bb, c, d] = h as [number, number, number, number];
    const x = (i: number) => w[b + i]!;
    const round = (f: typeof F, k: number, order: number[], shifts: number[]) => {
      for (let i = 0; i < 16; i++) {
        const t = rot((a + f(bb, c, d) + x(order[i]!) + k) | 0, shifts[i & 3]!);
        [a, bb, c, d] = [d, t, bb, c];
      }
    };
    round(F, 0, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15], [3, 7, 11, 19]);
    round(G, 0x5a827999, [0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15], [3, 5, 9, 13]);
    round(H, 0x6ed9eba1, [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15], [3, 9, 11, 15]);
    h[0] = (h[0]! + a) | 0;
    h[1] = (h[1]! + bb) | 0;
    h[2] = (h[2]! + c) | 0;
    h[3] = (h[3]! + d) | 0;
  }
  return new Uint8Array(new Uint32Array(h).buffer);
}

/** The NT hash of `password`, base64 (24 characters). */
export function ntHash(password: string): string {
  const u = new Uint8Array(password.length * 2);
  for (let i = 0; i < password.length; i++) {
    const c = password.charCodeAt(i);
    u[i * 2] = c & 255;
    u[i * 2 + 1] = c >> 8;
  }
  return btoa(String.fromCharCode(...md4(u)));
}
