// Plain-language labels of the Wi-Fi screen.
import type { PortRole, WifiBand } from '$api';
import { t } from '$i18n';

const BAND: Record<string, string> = { '2g': '2.4 GHz', '5g': '5 GHz', '6g': '6 GHz' };
export const bandLabel = (b: WifiBand | string): string => BAND[b] ?? b;

/** Role colour of the network an access point joins (custom VLANs use Home's). */
export const roleOf = (network: string): PortRole =>
  network === 'guest' || network === 'iot' ? network : 'lan';

/** "Home", "Guests", "Smart home", else the interface name. */
export const netName = (network: string): string =>
  ['lan', 'guest', 'iot'].includes(network) ? t(`setup.ports.net.${network}`) : network;

export const securityLabel = (enc: string): string => t(`wifi.security.${enc}`);

/** "3 min ago" for a unix time (wi-fi sync #354). */
export function ago(ts: number, now: number): string {
  const m = Math.max(0, Math.floor((now / 1000 - ts) / 60));
  if (m < 1) return t('vpn.ago.now');
  if (m < 60) return t('vpn.ago.min', { n: m });
  const h = Math.floor(m / 60);
  if (h < 24) return t(h === 1 ? 'vpn.ago.hour' : 'vpn.ago.hours', { n: h });
  const d = Math.floor(h / 24);
  return t(d === 1 ? 'vpn.ago.day' : 'vpn.ago.days', { n: d });
}

/** `key` with `{count}`, or `key.one` when the count is 1 and that key exists. */
export function tn(key: string, count: number, params: Record<string, string | number> = {}): string {
  const one = `${key}.one`;
  return count === 1 && t(one) !== one ? t(one, { count, ...params }) : t(key, { count, ...params });
}

/** "3 h 12 min left" for seconds (guest access #359), rounded up to the minute. */
export function timeLeft(seconds: number): string {
  const m = Math.ceil(seconds / 60);
  const h = Math.floor(m / 60);
  if (h >= 24) return t('wifi.pass.left.day', { d: Math.floor(h / 24), h: h % 24 });
  return h ? t('wifi.pass.left.hour', { h, m: m % 60 }) : t('wifi.pass.left.min', { m });
}
