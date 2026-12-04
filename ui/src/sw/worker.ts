// Orbo's service worker (#256), built to /sw.js by vite.config.ts (router build only) and registered
// by src/lib/pwa.ts on HTTPS. The rules live in cache.ts. A release changes __ORBO_VERSION__, so its
// sw.js differs and the browser installs it: it caches the new shell, takes over at once, and drops
// the previous release's cache.
import { cacheName, offlinePage, pickLanguage, shellUrls, staleCaches, strategy } from './cache';

// The few worker types used here, so the worker typechecks with the DOM library like the rest of src/.
interface ExtendableEvent extends Event {
  waitUntil(p: Promise<unknown>): void;
}
interface FetchEvent extends ExtendableEvent {
  request: Request;
  respondWith(r: Response | Promise<Response>): void;
}
interface Scope {
  registration: { scope: string };
  clients: { claim(): Promise<void> };
  skipWaiting(): Promise<void>;
  addEventListener(type: 'install' | 'activate', fn: (e: ExtendableEvent) => void): void;
  addEventListener(type: 'fetch', fn: (e: FetchEvent) => void): void;
}

const sw = self as unknown as Scope;
const CACHE = cacheName(__ORBO_VERSION__);
// The page waits this long for the router before the offline screen shows.
const PAGE_TIMEOUT = 10_000;

sw.addEventListener('install', (e) => {
  e.waitUntil(
    (async () => {
      const scope = sw.registration.scope;
      const cache = await caches.open(CACHE);
      // index.html names this release's hashed files; best effort, files are cached as they load too.
      try {
        const page = await fetch(scope, { cache: 'no-cache' });
        if (page.ok) await cache.addAll(shellUrls(await page.text(), scope));
      } catch {
        /* the router went away meanwhile: nothing cached yet */
      }
      await sw.skipWaiting();
    })(),
  );
});

sw.addEventListener('activate', (e) => {
  e.waitUntil(
    (async () => {
      await Promise.all(staleCaches(await caches.keys(), CACHE).map((k) => caches.delete(k)));
      await sw.clients.claim();
    })(),
  );
});

function offline(): Response {
  const lang = pickLanguage(navigator.languages ?? [navigator.language], Object.keys(__ORBO_OFFLINE__));
  return new Response(offlinePage(lang, __ORBO_OFFLINE__[lang] ?? __ORBO_OFFLINE__.en), {
    status: 503,
    headers: { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' },
  });
}

async function page(req: Request): Promise<Response> {
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), PAGE_TIMEOUT);
  try {
    // Revalidated every time (ETag), so the page is never an older release's.
    return await fetch(req.url, { cache: 'no-cache', credentials: 'same-origin', signal: ctl.signal });
  } catch {
    return offline();
  } finally {
    clearTimeout(timer);
  }
}

async function cached(req: Request): Promise<Response> {
  const cache = await caches.open(CACHE);
  const hit = await cache.match(req);
  if (hit) return hit;
  const res = await fetch(req);
  // Same origin only (strategy()), so never an opaque response.
  if (res.ok) await cache.put(req, res.clone());
  return res;
}

sw.addEventListener('fetch', (e) => {
  const req = e.request;
  const s = strategy(req, sw.registration.scope);
  if (s === 'page') e.respondWith(page(req));
  else if (s === 'cache') e.respondWith(cached(req));
});
