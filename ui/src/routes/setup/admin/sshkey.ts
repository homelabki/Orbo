// OpenSSH public keys for the admin step (#23): parse one `authorized_keys` line, check it is a key
// dropbear accepts (Ed25519, ECDSA, RSA of at least 2048 bits, and their FIDO "sk-" variants), and show
// its OpenSSH fingerprint (SHA256:…). Pure JS: crypto.subtle is missing on plain-HTTP pages like :8888.

export type KeyKind = 'ED25519' | 'ECDSA' | 'RSA' | 'ED25519-SK' | 'ECDSA-SK';

export interface ParsedKey {
  kind: KeyKind;
  /** Key size in bits (256 for Ed25519). */
  bits: number;
  comment: string;
  /** "SHA256:…" as `ssh-keygen -lf` prints it. */
  fingerprint: string;
}

/** Why a line is not a usable key (i18n suffix of `setup.admin.key.error.*`). */
export type KeyError = 'format' | 'type' | 'damaged' | 'rsa-short';

export type KeyCheck = { ok: true; key: ParsedKey } | { ok: false; error: KeyError };

export const MIN_RSA_BITS = 2048;

const CURVES: Record<string, number> = { nistp256: 256, nistp384: 384, nistp521: 521 };
const SUPPORTED = new Set([
  'ssh-ed25519',
  'ssh-rsa',
  'ecdsa-sha2-nistp256',
  'ecdsa-sha2-nistp384',
  'ecdsa-sha2-nistp521',
  'sk-ssh-ed25519@openssh.com',
  'sk-ecdsa-sha2-nistp256@openssh.com',
]);

function b64decode(s: string): Uint8Array | null {
  if (!/^[A-Za-z0-9+/]+={0,2}$/.test(s) || s.length % 4 === 1) return null;
  try {
    const bin = atob(s);
    return Uint8Array.from(bin, (c) => c.charCodeAt(0));
  } catch {
    return null;
  }
}

/** Reader over the SSH wire format (RFC 4251): uint32 length, then that many bytes. */
function fields(buf: Uint8Array): Uint8Array[] | null {
  const out: Uint8Array[] = [];
  let i = 0;
  while (i < buf.length) {
    if (i + 4 > buf.length) return null;
    const n = ((buf[i]! << 24) | (buf[i + 1]! << 16) | (buf[i + 2]! << 8) | buf[i + 3]!) >>> 0;
    i += 4;
    if (i + n > buf.length) return null;
    out.push(buf.subarray(i, i + n));
    i += n;
  }
  return out;
}

const text = (b: Uint8Array | undefined) => (b ? String.fromCharCode(...b) : '');

function mpintBits(b: Uint8Array): number {
  let i = 0;
  while (i < b.length && b[i] === 0) i++;
  if (i === b.length) return 0;
  return (b.length - i - 1) * 8 + (32 - Math.clz32(b[i]!));
}

/** Check one line, e.g. "ssh-ed25519 AAAAC3… sam@laptop". */
export function parseKey(line: string): KeyCheck {
  const parts = line.trim().split(/\s+/);
  if (parts.length < 2) return { ok: false, error: 'format' };
  const [type, data, ...rest] = parts as [string, string, ...string[]];
  if (!SUPPORTED.has(type))
    return { ok: false, error: /^(ssh|ecdsa|sk)-[a-z0-9-]+(@[a-z.]+)?$/.test(type) ? 'type' : 'format' };
  const blob = b64decode(data);
  if (!blob) return { ok: false, error: 'damaged' };
  const f = fields(blob);
  if (!f || text(f[0]) !== type) return { ok: false, error: 'damaged' };
  const comment = rest.join(' ');
  const done = (kind: KeyKind, bits: number): KeyCheck => ({
    ok: true,
    key: { kind, bits, comment, fingerprint: fingerprint(blob) },
  });
  switch (type) {
    case 'ssh-ed25519':
      return f.length === 2 && f[1]!.length === 32 ? done('ED25519', 256) : { ok: false, error: 'damaged' };
    case 'sk-ssh-ed25519@openssh.com':
      return f.length === 3 && f[1]!.length === 32
        ? done('ED25519-SK', 256)
        : { ok: false, error: 'damaged' };
    case 'ssh-rsa': {
      if (f.length !== 3) return { ok: false, error: 'damaged' };
      const bits = mpintBits(f[2]!);
      return bits < MIN_RSA_BITS ? { ok: false, error: 'rsa-short' } : done('RSA', bits);
    }
    case 'sk-ecdsa-sha2-nistp256@openssh.com':
      return f.length === 4 && text(f[1]) === 'nistp256'
        ? done('ECDSA-SK', 256)
        : { ok: false, error: 'damaged' };
    default: {
      const m = /^ecdsa-sha2-(nistp\d+)$/.exec(type)!;
      return f.length === 3 && text(f[1]) === m[1]
        ? done('ECDSA', CURVES[m[1]!]!)
        : { ok: false, error: 'damaged' };
    }
  }
}

/** The non-empty lines of a pasted block, trimmed: one key each. */
export function keyLines(block: string): string[] {
  return block
    .split(/\r?\n/)
    .map((l) => l.trim())
    .filter(Boolean);
}

/* ── SHA-256 (FIPS 180-4), for the fingerprint ─────────────────────────── */

const K = Uint32Array.from([
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98,
  0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
  0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8,
  0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
  0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819,
  0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
  0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7,
  0xc67178f2,
]);

export function sha256(msg: Uint8Array): Uint8Array {
  const len = msg.length;
  const total = Math.ceil((len + 9) / 64) * 64;
  const buf = new Uint8Array(total);
  buf.set(msg);
  buf[len] = 0x80;
  const view = new DataView(buf.buffer);
  view.setUint32(total - 8, Math.floor(len / 0x20000000));
  view.setUint32(total - 4, (len << 3) >>> 0);
  const h = Uint32Array.from([
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
  ]);
  const w = new Uint32Array(64);
  const rotr = (x: number, n: number) => (x >>> n) | (x << (32 - n));
  for (let off = 0; off < total; off += 64) {
    for (let i = 0; i < 16; i++) w[i] = view.getUint32(off + i * 4);
    for (let i = 16; i < 64; i++) {
      const a = w[i - 15]!;
      const b = w[i - 2]!;
      const s0 = rotr(a, 7) ^ rotr(a, 18) ^ (a >>> 3);
      const s1 = rotr(b, 17) ^ rotr(b, 19) ^ (b >>> 10);
      w[i] = (w[i - 16]! + s0 + w[i - 7]! + s1) >>> 0;
    }
    let a = h[0]!;
    let b = h[1]!;
    let c = h[2]!;
    let d = h[3]!;
    let e = h[4]!;
    let f = h[5]!;
    let g = h[6]!;
    let hh = h[7]!;
    for (let i = 0; i < 64; i++) {
      const S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
      const ch = (e & f) ^ (~e & g);
      const t1 = (hh + S1 + ch + K[i]! + w[i]!) >>> 0;
      const S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
      const maj = (a & b) ^ (a & c) ^ (b & c);
      const t2 = (S0 + maj) >>> 0;
      hh = g;
      g = f;
      f = e;
      e = (d + t1) >>> 0;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) >>> 0;
    }
    h[0] = h[0]! + a;
    h[1] = h[1]! + b;
    h[2] = h[2]! + c;
    h[3] = h[3]! + d;
    h[4] = h[4]! + e;
    h[5] = h[5]! + f;
    h[6] = h[6]! + g;
    h[7] = h[7]! + hh;
  }
  const out = new Uint8Array(32);
  const ov = new DataView(out.buffer);
  for (let i = 0; i < 8; i++) ov.setUint32(i * 4, h[i]!);
  return out;
}

/** OpenSSH fingerprint of a key blob: "SHA256:" + unpadded base64 of its SHA-256. */
export function fingerprint(blob: Uint8Array): string {
  return 'SHA256:' + btoa(String.fromCharCode(...sha256(blob))).replace(/=+$/, '');
}
