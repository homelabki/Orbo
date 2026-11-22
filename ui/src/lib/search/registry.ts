// The search index: what the global search (Ctrl K / ⌘K) can find. See ui/README.md › Search.
//
// Two ways to add entries, both cheap until the palette opens:
//   - Static entries: a function that returns entries (translated when called, no data loading).
//   - A provider: an async function the palette calls each time it opens, for things that live on the router
//     (clients, Wi-Fi networks, firewall rules). A failing or slow provider never blocks the others.
// Screens add theirs in `src/routes/<id>/search.ts` (exports `entries` and/or `provider`); other modules call
// `register()`. No runes here so it can be unit-tested and imported anywhere.
import type { IconName } from '$lib/icons';
import { rank, type Ranges, type Synonyms } from './rank';

/** Result groups, in display order. */
export const GROUPS = ['actions', 'settings', 'clients', 'networks', 'rules'] as const;
export type SearchGroup = (typeof GROUPS)[number];

export interface SearchAction {
  run: () => unknown;
  /**
   * Ask before running. Required for anything that changes the router (reboot, turning Wi-Fi off):
   * those never run straight from the palette.
   */
  confirm?: { title: string; body?: string; label: string };
  /** Shown after `run` resolves without throwing. */
  done?: string;
}

export interface SearchEntry {
  /** Unique across the index, e.g. `settings.wifi-password`, `client.aa:bb:…`. */
  id: string;
  group: SearchGroup;
  title: string;
  /** Where it lives ("Network › Wi-Fi") or what it is ("192.168.1.20 · AA:BB:…"). */
  subtitle?: string;
  /** Synonyms and other words that should find it ("ssid", "passphrase"). Not shown. */
  keywords?: string[];
  icon?: IconName;
  /** Short tag on the right ("Setting", "Asks first"). */
  hint?: string;
  /** App path to open (`/wifi`). */
  route?: string;
  /** Id of the field to scroll to, focus and highlight on that screen (see focus.ts). */
  field?: string;
  /** Run instead of (or before) navigating. */
  action?: SearchAction;
  /** A destructive action: the confirm dialog uses the danger style. */
  danger?: boolean;
}

export type EntrySource = () => SearchEntry[];
export type SearchProvider = () => Promise<SearchEntry[]>;

/** What a `src/routes/<id>/search.ts` module exports. */
export interface SearchModule {
  entries?: EntrySource;
  provider?: SearchProvider;
}

const sources = new Set<EntrySource>();
const providers = new Set<SearchProvider>();

/** Add entries and/or a provider. Returns a function that removes them again. */
export function register(mod: SearchModule): () => void {
  if (mod.entries) sources.add(mod.entries);
  if (mod.provider) providers.add(mod.provider);
  return () => {
    if (mod.entries) sources.delete(mod.entries);
    if (mod.provider) providers.delete(mod.provider);
  };
}

/** Every static entry, de-duplicated by id (the first registration wins). */
export function staticEntries(): SearchEntry[] {
  const seen = new Set<string>();
  const out: SearchEntry[] = [];
  for (const src of sources) {
    for (const e of src()) {
      if (seen.has(e.id)) continue;
      seen.add(e.id);
      out.push(e);
    }
  }
  return out;
}

/** Call every provider. Each resolves on its own: `onEntries` runs once per provider that succeeds. */
export function loadDynamic(onEntries: (entries: SearchEntry[]) => void): Promise<void> {
  return Promise.all(
    [...providers].map((p) =>
      p().then(onEntries, () => {
        /* a provider that fails just adds nothing */
      }),
    ),
  ).then(() => undefined);
}

export interface Hit {
  entry: SearchEntry;
  score: number;
  ranges: Ranges;
}

export interface ResultGroup {
  group: SearchGroup;
  hits: Hit[];
}

/** Results grouped in GROUPS order, best first within a group, at most `perGroup` per group. */
export function search(
  entries: SearchEntry[],
  query: string,
  { synonyms = [] as Synonyms, perGroup = 6 } = {},
): ResultGroup[] {
  const hits: Hit[] = [];
  entries.forEach((entry) => {
    const m = rank(entry, query, synonyms);
    if (m) hits.push({ entry, ...m });
  });
  return GROUPS.map((group) => ({
    group,
    hits: hits
      .filter((h) => h.entry.group === group)
      // Stable sort: equal scores keep registration order, shorter titles first.
      .sort((a, b) => b.score - a.score || a.entry.title.length - b.entry.title.length)
      .slice(0, perGroup),
  })).filter((g) => g.hits.length > 0);
}

/** For tests. */
export function resetRegistry(): void {
  sources.clear();
  providers.clear();
}
