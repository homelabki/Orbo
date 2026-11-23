// Time zone helpers for the system step (#33): browser detection, search and display names.
import type { TimeZone } from '$api';

/** The browser's IANA zone (e.g. "Europe/Paris"), or undefined when it does not say. */
export function browserZone(): string | undefined {
  try {
    return Intl.DateTimeFormat().resolvedOptions().timeZone || undefined;
  } catch {
    return undefined;
  }
}

/** "America/New_York" → "America/New York". */
export const zoneLabel = (name: string) => name.replace(/_/g, ' ');

const fold = (s: string) =>
  s
    .normalize('NFD')
    .replace(/[̀-ͯ]/g, '')
    .toLowerCase()
    .replace(/[_/\s-]+/g, ' ')
    .trim();

/** Zones matching `query` (every word, anywhere in the name), city matches first. */
export function searchZones(zones: TimeZone[], query: string): TimeZone[] {
  const words = fold(query).split(' ').filter(Boolean);
  if (!words.length) return zones;
  const hits = zones.filter((z) => {
    const n = fold(z.name);
    return words.every((w) => n.includes(w));
  });
  const city = (z: TimeZone) => fold(z.name.slice(z.name.lastIndexOf('/') + 1));
  return hits.sort((a, b) => Number(!city(a).startsWith(words[0]!)) - Number(!city(b).startsWith(words[0]!)));
}

/** "14:02, Sunday 22 November" at `now` in `zone` (falls back to UTC for a zone the browser lacks). */
export function clockIn(zone: string, now: number): string {
  const fmt = (timeZone: string) => {
    const time = new Intl.DateTimeFormat('en-GB', { timeZone, hour: '2-digit', minute: '2-digit' }).format(
      now,
    );
    const day = new Intl.DateTimeFormat('en-GB', { timeZone, weekday: 'long', day: 'numeric', month: 'long' })
      .format(now)
      .replace(',', '');
    return `${time}, ${day}`;
  };
  try {
    return fmt(zone);
  } catch {
    return fmt('UTC');
  }
}
