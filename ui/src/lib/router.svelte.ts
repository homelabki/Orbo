// A tiny hash router. Orbo's uhttpd instance serves index.html only at `/` and GitHub Pages has no SPA
// fallback either, so every screen lives behind `#/`: `#/clients`, `#/clients/aa:bb:cc:dd:ee:ff?tab=usage`.
// Screens never touch `location` directly: link with `href('/wifi')`, move with `navigate('/wifi')`.

export interface Route {
  /** Normalised path, always starting with `/`, without the query: `/clients/aa:bb`. */
  path: string;
  /** Decoded path segments: `['clients', 'aa:bb']`. Empty for `/`. */
  segments: string[];
  query: URLSearchParams;
}

export function parse(hash: string): Route {
  const raw = hash.replace(/^#/, '');
  const q = raw.indexOf('?');
  const pathPart = q >= 0 ? raw.slice(0, q) : raw;
  const segments = pathPart
    .split('/')
    .filter(Boolean)
    .map((s) => {
      try {
        return decodeURIComponent(s);
      } catch {
        return s;
      }
    });
  return {
    path: '/' + segments.map(encodeURIComponent).join('/'),
    segments,
    // Read-only snapshot: a new route object replaces it on every hash change, nobody mutates it.
    // eslint-disable-next-line svelte/prefer-svelte-reactivity
    query: new URLSearchParams(q >= 0 ? raw.slice(q + 1) : ''),
  };
}

/** The current route. Reactive: read it in components and `$derived`. */
export const route: Route = $state(parse(typeof location === 'undefined' ? '' : location.hash));

function sync() {
  Object.assign(route, parse(location.hash));
}

/** Start following `hashchange`. Returns a stop function. Called once by the app. */
export function startRouter(): () => void {
  sync();
  window.addEventListener('hashchange', sync);
  return () => window.removeEventListener('hashchange', sync);
}

/** Link target for an app path: `href('/wifi')` → `#/wifi`. */
export function href(path: string): string {
  return '#' + (path.startsWith('/') ? path : '/' + path);
}

/** Go to an app path. `replace` keeps the current entry out of the history (redirects). */
export function navigate(path: string, { replace = false } = {}): void {
  const target = href(path);
  if (location.hash === target) return;
  if (replace) {
    history.replaceState(history.state, '', target);
    sync();
  } else {
    location.hash = target;
  }
}
