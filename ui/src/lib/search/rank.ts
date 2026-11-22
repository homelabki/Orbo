// Search ranking: tiny, no library, no runes. Pure functions so the palette and the tests share them.
//
// Every query term must match the title, the subtitle or the keywords of an entry. A term scores best as a
// prefix of the whole title, then as the start of a word, then anywhere inside a word, then as a fuzzy
// subsequence ("rbt" → "Reboot"). A synonym of the term ("ssid" → "Wi-Fi name") counts a little less than the
// term itself. Matching ignores case, accents and hyphens, so "wifi" finds "Wi-Fi" and "guest" finds
// "Orbo-Guest".

/** [start, end) character ranges of the original text to highlight. */
export type Ranges = [number, number][];

export interface Rankable {
  title: string;
  subtitle?: string;
  /** Extra words that should find this entry: synonyms, abbreviations, old names. */
  keywords?: string[];
}

export interface Match {
  score: number;
  /** Ranges of `title` that matched, merged and sorted. */
  ranges: Ranges;
}

/** Equivalent terms, each group a list of words or phrases (`[['ssid', 'wi-fi name', 'network name']]`). */
export type Synonyms = string[][];

const COMBINING = /[̀-ͯ]/g;

/** Lowercase and strip accents one character at a time, so indexes line up with the original. */
function fold(ch: string): string {
  return (ch.normalize('NFD').replace(COMBINING, '').toLowerCase()[0] ?? ch).toString();
}

const isWordChar = (ch: string | undefined) => !!ch && /[\p{L}\p{N}.:]/u.test(ch);

/** Text prepared for matching: folded, hyphens and apostrophes dropped, with a map back to the original. */
export interface Prepared {
  text: string;
  /** Index in the original string of each character of `text`. */
  map: number[];
  /** Positions in `text` where a word starts (after a space, hyphen, slash…). */
  starts: Set<number>;
}

export function prepare(original: string): Prepared {
  let text = '';
  const map: number[] = [];
  const starts = new Set<number>();
  let prevWord = false;
  for (let i = 0; i < original.length; i++) {
    const ch = original[i]!;
    if (/[-'’]/.test(ch)) {
      prevWord = false;
      continue;
    }
    if (!prevWord && isWordChar(ch)) starts.add(text.length);
    prevWord = isWordChar(ch);
    text += fold(ch);
    map.push(i);
  }
  return { text, map, starts };
}

/** A query term or synonym in the same form as `prepare().text` (folded, no hyphens). */
export function normalizeTerm(term: string): string {
  return [...term]
    .filter((ch) => !/[-'’]/.test(ch))
    .map(fold)
    .join('');
}

/** Split a query into terms. */
export function terms(query: string): string[] {
  return query
    .split(/\s+/)
    .map(normalizeTerm)
    .filter((s) => s.length > 0);
}

// Scores of one term in the title. Subtitle and keyword matches are worth less (WEAK).
const EXACT = 100;
const PREFIX = 90;
const WORD = 70;
const INSIDE = 40;
const FUZZY = 15;
const WEAK = 0.5;
const SYNONYM = 0.8;

/** Best match of one (normalized) term in prepared text. Ranges are in `p.text` indexes. */
export function matchTerm(p: Prepared, term: string, fuzzy = true): { score: number; ranges: Ranges } | null {
  if (!term) return null;
  const { text, starts } = p;
  if (text === term) return { score: EXACT, ranges: [[0, term.length]] };
  if (text.startsWith(term)) return { score: PREFIX, ranges: [[0, term.length]] };
  for (const s of starts) {
    if (text.startsWith(term, s)) return { score: WORD, ranges: [[s, s + term.length]] };
  }
  const at = text.indexOf(term);
  if (at >= 0) return { score: INSIDE, ranges: [[at, at + term.length]] };
  // Fuzzy: every character in order, starting at a word start, with few gaps. Never for addresses and
  // numbers ("192.168.1.42" must not find every device).
  if (!fuzzy || term.length < 2 || /[\d.:]/.test(term)) return null;
  const maxGaps = Math.ceil(term.length / 2);
  for (const s of starts) {
    if (text[s] !== term[0]) continue;
    const ranges: Ranges = [];
    let i = s;
    let gaps = 0;
    let ok = true;
    for (const ch of term) {
      const j = text.indexOf(ch, i);
      if (j < 0) {
        ok = false;
        break;
      }
      if (j > i) gaps++;
      const last = ranges[ranges.length - 1];
      if (last && last[1] === j) last[1] = j + 1;
      else ranges.push([j, j + 1]);
      i = j + 1;
    }
    if (ok && gaps <= maxGaps) return { score: Math.max(1, FUZZY - gaps * 2), ranges };
  }
  return null;
}

/** The term plus its synonyms (normalized), each with the weight it scores at. */
export function expand(term: string, synonyms: Synonyms): [string, number][] {
  const out: [string, number][] = [[term, 1]];
  for (const group of synonyms) {
    const norm = group.map(normalizeTerm);
    const hit = norm.some((w) => w === term || (term.length >= 3 && !w.includes(' ') && w.startsWith(term)));
    if (!hit) continue;
    for (const w of norm) if (w !== term && !out.some(([x]) => x === w)) out.push([w, SYNONYM]);
  }
  return out;
}

/** Best match of the term or any synonym (phrases like "wi-fi name" match as a whole). */
function matchAny(
  p: Prepared,
  variants: [string, number][],
  fuzzy = true,
): { score: number; ranges: Ranges } | null {
  let best: { score: number; ranges: Ranges } | null = null;
  for (const [v, weight] of variants) {
    const m = matchTerm(p, v, fuzzy);
    if (m && (!best || m.score * weight > best.score)) best = { score: m.score * weight, ranges: m.ranges };
  }
  return best;
}

/** Cache of prepared texts (entries are matched on every keystroke). */
const cache = new Map<string, Prepared>();
function prep(s: string): Prepared {
  let p = cache.get(s);
  if (!p) {
    if (cache.size > 2000) cache.clear();
    p = prepare(s);
    cache.set(s, p);
  }
  return p;
}

/** Score an entry against a query. `null` when a term matches nothing. */
export function rank(entry: Rankable, query: string, synonyms: Synonyms = []): Match | null {
  const qs = terms(query);
  if (qs.length === 0) return null;
  const title = prep(entry.title);
  const others = [entry.subtitle ?? '', ...(entry.keywords ?? [])].filter(Boolean).map(prep);
  let score = 0;
  const ranges: Ranges = [];
  for (const term of qs) {
    const variants = expand(term, synonyms);
    const inTitle = matchAny(title, variants);
    let best = inTitle?.score ?? 0;
    for (const o of others) {
      // No fuzzy matching in subtitles and keywords: too many accidental hits in long text.
      const m = matchAny(o, variants, false);
      if (m && m.score * WEAK > best) best = m.score * WEAK;
    }
    if (best === 0) return null;
    score += best;
    if (inTitle) ranges.push(...inTitle.ranges);
  }
  return { score, ranges: toOriginal(title, ranges) };
}

/** Convert ranges in prepared indexes to merged ranges of the original string. */
function toOriginal(p: Prepared, ranges: Ranges): Ranges {
  const marked = new Set<number>();
  for (const [a, b] of ranges) for (let i = a; i < b; i++) marked.add(p.map[i]!);
  const out: Ranges = [];
  for (const i of [...marked].sort((x, y) => x - y)) {
    const last = out[out.length - 1];
    if (last && last[1] === i) last[1] = i + 1;
    else out.push([i, i + 1]);
  }
  // A hyphen between two highlighted characters ("Wi-Fi" for "wifi") is highlighted too.
  for (let k = out.length - 1; k > 0; k--) {
    if (out[k]![0] - out[k - 1]![1] === 1 && !p.map.includes(out[k - 1]![1])) {
      out[k - 1]![1] = out[k]![1];
      out.splice(k, 1);
    }
  }
  return out;
}

/** Split text into plain and highlighted parts for rendering. */
export function segments(text: string, ranges: Ranges): { text: string; mark: boolean }[] {
  const out: { text: string; mark: boolean }[] = [];
  let at = 0;
  for (const [a, b] of ranges) {
    if (a > at) out.push({ text: text.slice(at, a), mark: false });
    out.push({ text: text.slice(a, b), mark: true });
    at = b;
  }
  if (at < text.length) out.push({ text: text.slice(at), mark: false });
  return out;
}

/** Parse the translated synonym list: groups separated by `|`, terms by `,`. */
export function parseSynonyms(s: string): Synonyms {
  return s
    .split('|')
    .map((g) =>
      g
        .split(',')
        .map((w) => w.trim())
        .filter(Boolean),
    )
    .filter((g) => g.length > 1);
}
