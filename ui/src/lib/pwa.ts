// Home-screen app (#256). The manifest and icons (public/) work on both ports; the service worker
// (src/sw/, built to /sw.js) needs a secure context, so it is registered on HTTPS only (8889, with the
// router's certificate trusted: docs/user-guide.md › Orbo on your phone). Not in the demo or in dev.
// A refused registration (untrusted certificate) is harmless: Orbo works as before, without the
// offline screen.

export interface PwaEnv {
  protocol: string;
  serviceWorker?: { register(url: string, opts: { scope: string }): Promise<unknown> };
}

/** Registers /sw.js when the page can have one. Returns whether it tried. */
export function registerWorker(
  env: PwaEnv = {
    protocol: location.protocol,
    serviceWorker: 'serviceWorker' in navigator ? navigator.serviceWorker : undefined,
  },
  enabled = !__ORBO_DEMO__ && !import.meta.env.DEV,
): boolean {
  if (!enabled || env.protocol !== 'https:' || !env.serviceWorker) return false;
  env.serviceWorker.register('/sw.js', { scope: '/' }).catch(() => {});
  return true;
}
