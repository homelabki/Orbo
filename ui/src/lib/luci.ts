// LuCI stays installed next to Orbo and is served by the main uhttpd instance on port 80 (HTTP) or 443
// (HTTPS); Orbo itself runs on 8888/8889. The link keeps the address and scheme the user used for Orbo.
// The demo has no LuCI behind it, so it links to LuCI's documentation instead.
export function luciUrl(
  loc: Pick<Location, 'protocol' | 'hostname'> = location,
  demo = __ORBO_DEMO__,
): string {
  if (demo) return 'https://openwrt.org/docs/guide-user/luci/start';
  const host =
    loc.hostname.includes(':') && !loc.hostname.startsWith('[') ? `[${loc.hostname}]` : loc.hostname;
  return `${loc.protocol}//${host}/cgi-bin/luci/`;
}
