// Captive portal sign-in (#185): remembers the Wi-Fi that was just joined, so its check runs once by
// itself when the change is kept. Any other check is started by the user.
const KEY = 'orbo.portal.joined';

export function rememberJoin(ssid: string) {
  try {
    sessionStorage.setItem(KEY, ssid);
  } catch {
    // No storage: the user starts the check.
  }
}

/** True once for the network that was just joined. */
export function takeJoin(ssid: string): boolean {
  try {
    if (!ssid || sessionStorage.getItem(KEY) !== ssid) return false;
    sessionStorage.removeItem(KEY);
    return true;
  } catch {
    return false;
  }
}

/** The address comes from the hotspot: only a real http(s) URL may become a link. */
export function safeUrl(url: string | undefined): string | null {
  try {
    const u = new URL(url ?? '');
    return u.protocol === 'http:' || u.protocol === 'https:' ? u.href : null;
  } catch {
    return null;
  }
}

/** Orbo was opened by name: the name may stop resolving while this device uses the hotspot's DNS. */
export const openedByName = (host: string) => !/^[\d.]+$/.test(host) && !host.startsWith('[');
