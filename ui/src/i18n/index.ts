// i18n: one flat JSON dictionary per language in this folder (en.json, fr.json, #80).
// English is bundled and the default; other languages are separate chunks loaded only when chosen.
// Missing keys fall back to English, then to the key. The choice is per browser (like the theme) and is
// applied before the app mounts (`initLanguage()` in main.ts); changing it reloads the page, since
// `t()` is not reactive.
import en from './en.json';
import { isPacked, unpackKeys } from './pack';

export type Dictionary = Record<string, string>;
export type MessageKey = keyof typeof en;
/** A language's strings in en.json's key order, null (or missing) where it has none. */
type Strings = readonly (string | null | undefined)[];

const loaders = import.meta.glob<{ default: Dictionary | (string | null)[] }>(['./*.json', '!./en.json']);

// English: the JSON object itself (tests, dev server) or, in the build, packed (./pack.ts).
const raw: unknown = en;
const KEYS: readonly string[] = isPacked(raw) ? unpackKeys(raw.k) : Object.keys(en);
const EN: Strings = isPacked(raw) ? raw.v : Object.values(en);
const INDEX = new Map(KEYS.map((k, i) => [k, i]));

let active: Strings = EN;
let activeLang = 'en';

export const languages = ['en', ...Object.keys(loaders).map((p) => p.slice(2, -5))];

/** Each language's own name, shown in the language picker. */
export const LANGUAGE_NAMES: Record<string, string> = { en: 'English', fr: 'Français' };

const KEY = 'orbo.lang';

export function getLanguagePreference(): string {
  try {
    const v = localStorage.getItem(KEY);
    return v && languages.includes(v) ? v : 'en';
  } catch {
    return 'en';
  }
}

/** Remember the choice for this browser (English removes it: the default). */
export function setLanguagePreference(code: string): void {
  try {
    if (code === 'en') localStorage.removeItem(KEY);
    else localStorage.setItem(KEY, code);
  } catch {
    /* storage unavailable: the choice lasts until the next reload */
  }
}

/** Load the saved language before mounting; a dictionary that fails to load leaves English. */
export async function initLanguage(): Promise<void> {
  const code = getLanguagePreference();
  if (code === 'en') return;
  try {
    await setLanguage(code);
  } catch {
    /* offline or a stale chunk: stay in English */
  }
}

export function lang(): string {
  return activeLang;
}

export async function setLanguage(code: string): Promise<void> {
  if (code === 'en') {
    active = EN;
  } else {
    const load = loaders[`./${code}.json`];
    if (!load) throw new Error(`Unknown language: ${code}`);
    active = fromValues((await load()).default);
  }
  activeLang = code;
  document.documentElement.lang = code;
}

/**
 * A loaded translation as its strings in en.json's key order: in the build it already is that array
 * (vite.config.ts › i18nValues, null where a key is missing); tests and the dev server load the JSON
 * object itself.
 */
export function fromValues(d: Dictionary | (string | null)[]): Strings {
  return Array.isArray(d) ? d : KEYS.map((k) => d[k]);
}

/**
 * Translate `key`, replacing `{name}` placeholders with `params.name`. In the build, `t('literal', …)`
 * calls pass the key's index instead (vite.config.ts › i18nIds).
 */
export function t(key: MessageKey | (string & {}), params?: Record<string, string | number>): string {
  const i: number | undefined = typeof key === 'number' ? key : INDEX.get(key);
  const msg = (i === undefined ? undefined : (active[i] ?? EN[i])) ?? String(key);
  return params ? msg.replace(/\{(\w+)\}/g, (m, p: string) => (p in params ? String(params[p]) : m)) : msg;
}
