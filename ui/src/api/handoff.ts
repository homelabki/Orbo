// Session handoff (#232): when a change moves Orbo to another address (bridge mode), the browser opens the
// new address as a new origin, with no session there, and only the session that applied the change can press
// Keep (`uci confirm`). The reconnect link carries the session id in the URL fragment (never sent to the
// server); the app takes it at startup and removes it from the address bar and history entry.
//
//   http://192.168.1.37:8888/#orbo-session=<32 hex>&to=/internet
const RE = /^#orbo-session=([0-9a-f]{32})(?:&to=(\/[A-Za-z0-9/_-]*))?$/;

/** The session id and the screen in a handoff fragment, or null. */
export function parseHandoff(hash: string): { sid: string; to: string } | null {
  const m = RE.exec(hash);
  return m ? { sid: m[1]!, to: m[2] ?? '/' } : null;
}

/** `url` (e.g. "http://192.168.1.37:8888") with a handoff of session `sid` to screen `to`. */
export function handoffUrl(url: string, sid: string | null, to = '/'): string {
  let base = url;
  try {
    base = new URL(url).origin;
  } catch {
    /* not a full URL: used as it is */
  }
  if (!sid || !/^[0-9a-f]{32}$/.test(sid)) return `${base}/#${to}`;
  return `${base}/#orbo-session=${sid}&to=${to}`;
}

/** Take a handoff from the page address: the session id, after putting `#<to>` in its place. */
export function takeHandoff(
  loc: Pick<Location, 'hash' | 'pathname' | 'search'> | undefined = globalThis.location,
): string | null {
  const h = loc ? parseHandoff(loc.hash) : null;
  if (!h) return null;
  try {
    history.replaceState(history.state, '', `${loc!.pathname}${loc!.search}#${h.to}`);
  } catch {
    /* no history API: the fragment stays, the router ignores it */
  }
  return h.sid;
}
