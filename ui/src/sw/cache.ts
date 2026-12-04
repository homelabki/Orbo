// Service worker logic (#256), kept pure so vitest covers it (cache.test.ts); worker.ts wires it to the
// worker's events. The worker only runs on HTTPS (8889): see src/lib/pwa.ts.
//
// What it caches: the app shell (index.html's scripts and stylesheet, the icons) and every hashed file
// under assets/ once fetched, in one cache per release (`orbo-shell-<version>`). What it never caches:
// /ubus (API calls, the session), the page itself (index.html is always fetched from the router, so an
// update never leaves an old UI), anything not a GET or from another origin (the terminal on 8890).

export const CACHE_PREFIX = 'orbo-shell-';

/** The cache of one release. A new version installs a new worker, which drops the others. */
export function cacheName(version: string): string {
  return CACHE_PREFIX + version;
}

/** Orbo's caches other than the current one (another app's caches on the origin are left alone). */
export function staleCaches(keys: readonly string[], current: string): string[] {
  return keys.filter((k) => k.startsWith(CACHE_PREFIX) && k !== current);
}

export type Strategy =
  /** Not handled: the browser fetches it as if there were no worker. */
  | 'pass'
  /** A page load: always from the router; the offline screen when it does not answer. */
  | 'page'
  /** A file of the shell: from the cache, else fetched and kept. */
  | 'cache';

export interface RequestInfo {
  method: string;
  url: string;
  mode?: string;
}

// Shell files that are not under assets/ (the same paths as ui/public/).
const STATIC = new Set([
  'favicon.svg',
  'manifest.json',
  'icons/icon.svg',
  'icons/icon-maskable-512.png',
  'icons/apple-touch-icon.png',
]);

/** Path of `url` inside the worker's scope (`https://r:8889/`), or null outside it. */
function inScope(url: string, scope: string): string | null {
  let u: URL;
  try {
    u = new URL(url);
  } catch {
    return null;
  }
  const s = new URL(scope);
  if (u.origin !== s.origin || !u.pathname.startsWith(s.pathname)) return null;
  return u.pathname.slice(s.pathname.length);
}

export function strategy(req: RequestInfo, scope: string): Strategy {
  if (req.method !== 'GET') return 'pass';
  const path = inScope(req.url, scope);
  if (path === null) return 'pass';
  // The API and the session never go near the cache (ubus calls are POSTs anyway).
  if (path === 'ubus' || path.startsWith('ubus/')) return 'pass';
  if (req.mode === 'navigate') return 'page';
  // Hashed by the build: a file name never changes content, so the cache is always right.
  if (/^assets\/[^/]+$/.test(path)) return 'cache';
  if (STATIC.has(path)) return 'cache';
  return 'pass';
}

/** The shell files index.html loads (its scripts, stylesheet and icons), as absolute URLs. */
export function shellUrls(html: string, base: string): string[] {
  const urls = new Set<string>();
  for (const m of html.matchAll(/\b(?:src|href)="([^"]+)"/g)) {
    let u: URL;
    try {
      u = new URL(m[1] ?? '', base);
    } catch {
      continue;
    }
    if (strategy({ method: 'GET', url: u.href }, base) === 'cache') urls.add(u.href);
  }
  return [...urls];
}

export interface OfflineText {
  title: string;
  text: string;
  retry: string;
  auto: string;
}

/** The first language of `languages` Orbo has offline strings for, else English. */
export function pickLanguage(languages: readonly string[], have: readonly string[]): string {
  for (const l of languages) {
    const base = l.toLowerCase().split('-')[0] ?? '';
    if (have.includes(base)) return base;
  }
  return 'en';
}

const esc = (s: string) => s.replace(/[&<>"]/g, (c) => `&#${c.charCodeAt(0)};`);

/**
 * "Router unreachable": a page of its own (no script, inline style), so it needs nothing from the
 * cache. It tries again by itself every 15 s, and the button reloads at once.
 */
export function offlinePage(lang: string, s: OfflineText): string {
  return `<!doctype html>
<html lang="${esc(lang)}"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="refresh" content="15"><meta name="color-scheme" content="light dark">
<meta name="theme-color" content="#FFFFFF" media="(prefers-color-scheme: light)"><meta name="theme-color" content="#161D28" media="(prefers-color-scheme: dark)">
<title>${esc(s.title)}</title><style>
:root{--bg:#F6F8FB;--ink:#1B2330;--muted:#5A6575;--accent:#2B55E8;--on:#FFFFFF;--cut:#F6F8FB;font-family:system-ui,-apple-system,"Segoe UI",Roboto,sans-serif}
@media (prefers-color-scheme:dark){:root{--bg:#0E131B;--ink:#E7ECF3;--muted:#9AA5B4;--accent:#6E92FF;--on:#0E131B;--cut:#0E131B}}
body{margin:0;min-height:100dvh;display:grid;place-items:center;background:var(--bg);color:var(--ink);text-align:center}
main{max-width:360px;padding:24px}h1{font-size:20px;margin:20px 0 8px}p{margin:0 0 20px;line-height:1.5;color:var(--muted)}
a{display:inline-block;padding:10px 18px;border-radius:10px;background:var(--accent);color:var(--on);font-weight:600;text-decoration:none}
small{display:block;margin-top:16px;color:var(--muted)}
</style></head><body><main data-testid="offline">
<svg width="56" height="56" viewBox="0 0 64 64" aria-hidden="true"><circle cx="32" cy="32" r="22" fill="none" stroke="var(--accent)" stroke-width="7"/><circle cx="48.5" cy="15.5" r="7.5" fill="var(--accent)" stroke="var(--cut)" stroke-width="4"/></svg>
<h1>${esc(s.title)}</h1><p>${esc(s.text)}</p><a href="">${esc(s.retry)}</a><small>${esc(s.auto)}</small>
</main></body></html>
`;
}
