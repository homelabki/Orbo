// i18n: one flat JSON dictionary per language in this folder (en.json in v1, fr.json in v2).
// English is bundled; other languages load on demand. Missing keys fall back to English, then to the key.
import en from './en.json';

export type Dictionary = Record<string, string>;
export type MessageKey = keyof typeof en;

const loaders = import.meta.glob<{ default: Dictionary }>(['./*.json', '!./en.json']);

let active: Dictionary = en;
let activeLang = 'en';

export const languages = ['en', ...Object.keys(loaders).map((p) => p.slice(2, -5))];

export function lang(): string {
  return activeLang;
}

export async function setLanguage(code: string): Promise<void> {
  if (code === 'en') {
    active = en;
  } else {
    const load = loaders[`./${code}.json`];
    if (!load) throw new Error(`Unknown language: ${code}`);
    active = (await load()).default;
  }
  activeLang = code;
  document.documentElement.lang = code;
}

/** Translate `key`, replacing `{name}` placeholders with `params.name`. */
export function t(key: MessageKey | (string & {}), params?: Record<string, string | number>): string {
  const msg = active[key] ?? (en as Dictionary)[key] ?? key;
  return params ? msg.replace(/\{(\w+)\}/g, (m, p: string) => (p in params ? String(params[p]) : m)) : msg;
}
