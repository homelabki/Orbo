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

/** `key` with `{count}`, or `key.one` when the count is 1 and that key exists. */
export function tn(key: string, count: number, params: Record<string, string | number> = {}): string {
  const one = `${key}.one`;
  return count === 1 && t(one) !== one ? t(one, { count, ...params }) : t(key, { count, ...params });
}
