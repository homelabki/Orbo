import type { LuciStatus } from '$api';

// LuCI, when installed next to Orbo, is served by the main uhttpd instance, by default on port 80
// (HTTP) or 443 (HTTPS); Orbo itself runs on 8888/8889. The link keeps the address and scheme the user
// used for Orbo, and the port of `uhttpd.main` when known (luci #201: `maintenance.status().luci`).
// The demo has no LuCI behind it, so it links to LuCI's documentation instead.
export function luciUrl(
  loc: Pick<Location, 'protocol' | 'hostname'> = location,
  demo = __ORBO_DEMO__,
  ports?: Pick<LuciStatus, 'http_port' | 'https_port'>,
): string {
  if (demo) return 'https://openwrt.org/docs/guide-user/luci/start';
  const host =
    loc.hostname.includes(':') && !loc.hostname.startsWith('[') ? `[${loc.hostname}]` : loc.hostname;
  let scheme = loc.protocol;
  let port: number | null = null;
  if (ports) {
    // Keep HTTPS when LuCI listens on it; otherwise fall back to its HTTP port.
    if (scheme === 'https:' && ports.https_port == null && ports.http_port != null) scheme = 'http:';
    port = scheme === 'https:' ? ports.https_port : ports.http_port;
  }
  const suffix = port == null || port === (scheme === 'https:' ? 443 : 80) ? '' : `:${port}`;
  return `${scheme}//${host}${suffix}/cgi-bin/luci/`;
}

// firewall (#49)
/** A LuCI page, e.g. `admin/network/firewall/rules`; in the demo, the matching OpenWrt guide. */
export function luciPage(
  path: string,
  demoDoc: string,
  loc: Pick<Location, 'protocol' | 'hostname'> = location,
  demo = __ORBO_DEMO__,
  ports?: Pick<LuciStatus, 'http_port' | 'https_port'>,
): string {
  return demo ? demoDoc : luciUrl(loc, false, ports) + path;
}
// /firewall (#49)
