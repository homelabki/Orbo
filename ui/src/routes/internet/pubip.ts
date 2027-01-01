// Public address of an uplink (#426): how the answers of `orbo.pubip` read. Pure, unit-tested.
import type { PublicAddressLine, PublicAddressResult, WanStatus } from '$api';
import { lang, t } from '$i18n';
import { daysAgo } from '../qos/model';
import { addressKind, isDirect, type LineState } from './address';

/**
 * How the line reaches the Internet, known without asking anyone. No IPv4 address of its own while the
 * service saw one: the provider's NAT (DS-Lite, MAP). The private address of a line the provider refuses (#425)
 * says nothing of the kind: there is no other router, and no Internet either.
 */
export function kindOf(u: WanStatus, r?: PublicAddressResult): LineState {
  if (u.refused) return 'none';
  if (u.tunnel?.shared && u.ipv4) return 'cgnat'; // some ports of an address (Free, #425)
  const kind = addressKind(u.ipv4?.address, isDirect(u.provider));
  return kind === 'none' && r?.ipv4 ? 'cgnat' : kind;
}

/** "RIPEstat (RIPE NCC)", or the host name of another service set in /etc/config/orbo. */
export const serviceName = (host: string) => (host === 'stat.ripe.net' ? 'RIPEstat (RIPE NCC)' : host);

/** "Example Telecom · AS64500": the registry's holder is "SHORT-NAME - Full name". */
export function provider(r: PublicAddressResult): string | null {
  const a = r.ipv4?.asn ? r.ipv4 : r.ipv6;
  if (!a?.asn) return null;
  const full = a.holder?.replace(/^\S+ - /, '');
  return full ? `${full} · AS${a.asn}` : `AS${a.asn}`;
}

/** "Lyon, France". Country names come from the browser. */
export function place(p: PublicAddressResult['place'], language = lang()): string | null {
  if (!p) return null;
  let country = p.country;
  try {
    country = new Intl.DisplayNames([language], { type: 'region' }).of(p.country) ?? country;
  } catch {
    /* no such list in this browser, or not a region: the code */
  }
  return p.city ? `${p.city}, ${country}` : country;
}

const ERRORS = ['offline', 'dns', 'no-tls', 'certificate', 'refused', 'unreachable', 'other-line'];

/** Why the last lookup failed, or null. */
export function problem(l: PublicAddressLine): string | null {
  if (!l.error) return null;
  return t(`internet.pubip.error.${ERRORS.includes(l.error) ? l.error : 'other'}`);
}

export function when(ts: number): string {
  const d = new Date(ts * 1000);
  const time = d.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
  const days = daysAgo(ts, Date.now());
  if (days === 0) return t('qos.when.today', { time });
  if (days === 1) return t('qos.when.yesterday', { time });
  return t('qos.when.date', { date: d.toLocaleDateString([], { day: 'numeric', month: 'short' }), time });
}
