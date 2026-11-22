// Recent searches: the last few queries that led somewhere, kept in this browser only.
const KEY = 'orbo.search.recent';
const MAX = 5;

export function readRecent(): string[] {
  try {
    const v: unknown = JSON.parse(localStorage.getItem(KEY) ?? '[]');
    return Array.isArray(v) ? v.filter((s): s is string => typeof s === 'string').slice(0, MAX) : [];
  } catch {
    return [];
  }
}

/** Put `query` first (case-insensitive de-duplication) and return the new list. */
export function addRecent(query: string): string[] {
  const q = query.trim();
  if (!q) return readRecent();
  const list = [q, ...readRecent().filter((s) => s.toLowerCase() !== q.toLowerCase())].slice(0, MAX);
  try {
    localStorage.setItem(KEY, JSON.stringify(list));
  } catch {
    /* storage unavailable: not remembered */
  }
  return list;
}

export function clearRecent(): void {
  try {
    localStorage.removeItem(KEY);
  } catch {
    /* nothing to clear */
  }
}
