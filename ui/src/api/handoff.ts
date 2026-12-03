// reconnect token (#237): when a change moves Orbo to another address (bridge mode, a new LAN address), the
// browser opens the new address as a new origin, with no session there. The reconnect link carries a one-time
// token from `orbo.apply reconnectToken` in the URL fragment (never sent to the server). The app takes it out
// of the address bar at startup and keeps it for this tab; it can only Keep or Revert that change set
// (`orbo.apply reconnect`) until the countdown ends. Anything else needs a normal sign-in.
//
//   http://192.168.1.37:8888/#orbo-reconnect=<32 hex>&to=/internet
const RE = /^#orbo-reconnect=([0-9a-f]{32})(?:&to=(\/[A-Za-z0-9/_-]*))?$/;
const KEY = 'orbo.reconnect';

/** The token and the screen in a reconnect fragment, or null. */
export function parseReconnect(hash: string): { token: string; to: string } | null {
  const m = RE.exec(hash);
  return m ? { token: m[1]!, to: m[2] ?? '/' } : null;
}

/** `url` (e.g. "http://192.168.1.37:8888") opening screen `to`, with the reconnect `token` when there is one. */
export function reconnectUrl(url: string, token: string | null, to = '/'): string {
  let base = url;
  try {
    base = new URL(url).origin;
  } catch {
    /* not a full URL: used as it is */
  }
  if (!token || !/^[0-9a-f]{32}$/.test(token)) return `${base}/#${to}`;
  return `${base}/#orbo-reconnect=${token}&to=${to}`;
}

function keep(token: string | null) {
  try {
    if (token) sessionStorage.setItem(KEY, token);
    else sessionStorage.removeItem(KEY);
  } catch {
    /* storage unavailable: the token lives until the next reload */
  }
}

let held: string | null = null;

/** At startup: move a reconnect token from the page address to this tab, leaving `#<to>` in its place. */
export function takeReconnect(
  loc: Pick<Location, 'hash' | 'pathname' | 'search'> | undefined = globalThis.location,
): string | null {
  const h = loc ? parseReconnect(loc.hash) : null;
  if (h) {
    try {
      history.replaceState(history.state, '', `${loc!.pathname}${loc!.search}#${h.to}`);
    } catch {
      /* no history API: the fragment stays, the router ignores it */
    }
    keep(h.token);
  }
  try {
    held = h?.token ?? sessionStorage.getItem(KEY);
  } catch {
    held = h?.token ?? null;
  }
  return held;
}

/** The reconnect token this tab holds, if any. */
export const reconnectToken = (): string | null => held;

/** Forget the token (used, refused, or expired). */
export function dropReconnect(): void {
  held = null;
  keep(null);
}
