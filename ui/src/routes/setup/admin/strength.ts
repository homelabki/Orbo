// Password strength for the admin step (#23): 0 "Too short" … 4 "Strong", the scale of TextField's meter.
// A small offline estimate (no dictionary download): bits per character by class, with runs of letters
// counted as words, repeats and keyboard sequences counted as almost nothing, and common passwords as weak.

export type Strength = 0 | 1 | 2 | 3 | 4;

/** Shortest password the router accepts (`WizardAdmin.password`). */
export const MIN_LENGTH = 10;
/** Next stays disabled below this level ("Fair"). */
export const MIN_STRENGTH: Strength = 2;

const COMMON = [
  'password',
  'passw0rd',
  'qwerty',
  'azerty',
  'asdf',
  'letmein',
  'iloveyou',
  'welcome',
  'admin',
  'root',
  'openwrt',
  'orbo',
  'monkey',
  'dragon',
  'football',
  'princess',
  'sunshine',
  'abc123',
  '123456',
  '654321',
  'summer',
  'winter',
  'spring',
  'autumn',
];

function bitsOf(c: string): number {
  if (/[a-z]/.test(c)) return Math.log2(26);
  if (/[A-Z]/.test(c)) return Math.log2(26);
  if (/[0-9]/.test(c)) return Math.log2(10);
  if (c === ' ') return 2;
  if (c.charCodeAt(0) > 127) return 7;
  return Math.log2(33);
}

/** Rough entropy of `pw` in bits. */
export function entropy(pw: string): number {
  const chars = [...pw];
  let bits = 0;
  let run = 0; // length of the current run of lower-case letters
  for (let i = 0; i < chars.length; i++) {
    const c = chars[i]!;
    const prev = i > 0 ? chars[i - 1]! : undefined;
    run = /[a-z]/.test(c) ? run + 1 : 0;
    const delta = prev === undefined ? 99 : c.charCodeAt(0) - prev.charCodeAt(0);
    if (Math.abs(delta) <= 1)
      bits += 1; // "aa", "ab", "21": barely adds anything
    else if (run > 3)
      bits += bitsOf(c) / 2; // inside a word: letters are far from random
    else bits += bitsOf(c);
  }
  // The same character class over and over (only digits, or 3 distinct characters): cap it.
  const distinct = new Set(chars).size;
  return Math.min(bits, distinct * 6);
}

/** Strength level of `pw` for the meter. */
export function strength(pw: string): Strength {
  if ([...pw].length < MIN_LENGTH) return 0;
  const lower = pw.toLowerCase();
  let bits = entropy(pw);
  for (const w of COMMON) if (lower.includes(w)) bits -= w.length * 3;
  if (bits < 30) return 1;
  if (bits < 50) return 2;
  if (bits < 85) return 3;
  return 4;
}
