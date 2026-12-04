/**
 * The built form of en.json (#274). Pure, shared by vite.config.ts (build) and index.ts (runtime).
 *
 * English ships as `{ k, v }`: `v` the strings in en.json's order, `k` the keys in one string where each
 * key gives only what differs from the previous one: a digit (how many dot-separated segments it
 * shares with it, the last segment never counted) then the rest, keys separated by commas. Neighbouring
 * keys share most of their path (`settings.about.version`, `settings.about.build`), so this is about a
 * third smaller gzipped than the keys in full. Call sites `t('key', …)` become `t(index, …)` in the
 * build (vite.config.ts › i18nIds), so most lookups need no key at all; the keys stay for keys built at
 * run time (`t(`theme.${v}`)`).
 */
export interface Packed {
  k: string;
  v: string[];
}

export function packKeys(keys: readonly string[]): string {
  let prev: string[] = [];
  return keys
    .map((key) => {
      const segs = key.split('.');
      let n = 0;
      while (n < 9 && n < prev.length && n < segs.length - 1 && prev[n] === segs[n]) n++;
      prev = segs;
      return String(n) + segs.slice(n).join('.');
    })
    .join(',');
}

export function unpackKeys(packed: string): string[] {
  let prev: string[] = [];
  return packed.split(',').map((item) => {
    const n = Number(item[0]);
    const rest = item.slice(1);
    const segs = prev.slice(0, n).concat(rest.split('.'));
    prev = segs;
    return segs.join('.');
  });
}

export function isPacked(d: unknown): d is Packed {
  return (
    typeof d === 'object' &&
    d !== null &&
    Array.isArray((d as Packed).v) &&
    typeof (d as Packed).k === 'string'
  );
}
