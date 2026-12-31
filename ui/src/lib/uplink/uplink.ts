// The DHCP uplink's extra settings (#425): VLAN ID, MAC address and the experimental provider profiles, shared by
// the Internet page and the setup wizard. The router checks them again and makes the UCI ops
// (router/lib/orbo/wan.uc, providers.uc).
import type { ProviderId, UciSection, UplinkProto, WizardUplink } from '$api';

/** The connection types to pick from: the protocols, and the providers (DHCP with their profile). */
export type UplinkKind = UplinkProto | ProviderId;

/** What a DHCP uplink can carry besides the lease. */
export type DhcpSettings = Pick<WizardUplink, 'vlan' | 'macaddr' | ProviderId>;
type Dhcp = Pick<WizardUplink, 'proto'> & DhcpSettings;

/** The providers, in the order they are offered. `vlan`: of the line, absent when untagged. */
export const PROVIDERS: Record<ProviderId, { vlan?: number }> = {
  orange: { vlan: 832 },
  bouygues: { vlan: 100 },
  sfr: {},
};
export const PROVIDER_IDS = Object.keys(PROVIDERS) as ProviderId[];

/** The provider whose profile an uplink uses. */
export const providerOf = (u: DhcpSettings): ProviderId | undefined => PROVIDER_IDS.find((p) => u[p]);

export const isProvider = (k: UplinkKind): k is ProviderId => k in PROVIDERS;

export const kindOf = (u: Dhcp): UplinkKind => (u.proto === 'dhcp' && providerOf(u)) || u.proto;

export const protoOf = (k: UplinkKind): UplinkProto => (isProvider(k) ? 'dhcp' : k);

/** The settings of a provider, nothing typed yet. */
export const blank = (p: ProviderId): DhcpSettings =>
  p === 'orange'
    ? { orange: { username: '', macaddr: '' } }
    : p === 'bouygues'
      ? { bouygues: { macaddr: '' } }
      : { sfr: {} };

/** What the router sends for SFR when nothing is typed (router/lib/orbo/providers.uc). */
export const SFR_VENDOR = 'neufbox_NB6VAC-MAIN-R4.0.47h3_NB6VAC-FXC-r2';

/** The SFR settings in use, from `network.<uplink>` and the MAC address Orbo set. */
export function readSfr(s: UciSection | undefined, macaddr?: string): NonNullable<WizardUplink['sfr']> {
  const v = s?.vendorid;
  return {
    ...(macaddr ? { macaddr } : {}),
    ...(typeof v === 'string' && v !== SFR_VENDOR ? { vendorid: v } : {}),
  };
}

const MAC = /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/;

/** "02-11-22-AA-BB-CC", "021122AABBCC" (as printed on a Livebox) → "02:11:22:aa:bb:cc"; else as typed. */
export function normalMac(v: string): string {
  const hex = v.trim().replace(/[\s:.-]/g, '');
  return /^[0-9a-f]{12}$/i.test(hex) ? hex.toLowerCase().match(/../g)!.join(':') : v.trim();
}

/** A device's own address: not a group address, not all zeros. */
export const isMac = (v: string) =>
  MAC.test(v) && !(parseInt(v.slice(0, 2), 16) & 1) && v !== '00:00:00:00:00:00';

/** An Orange login as the router takes it: Orange's letters give "fti/…". */
export const normalLogin = (v: string) => v.trim();

/** Only what the chosen kind uses, tidied: what goes to the router. */
export function dhcpSettings(u: Dhcp): DhcpSettings {
  if (u.proto !== 'dhcp') return {};
  if (u.orange) {
    const { username, password, macaddr } = u.orange;
    return {
      orange: {
        username: normalLogin(username),
        macaddr: normalMac(macaddr),
        ...(password ? { password } : {}),
      },
    };
  }
  if (u.bouygues) return { bouygues: { macaddr: normalMac(u.bouygues.macaddr) } };
  if (u.sfr) {
    const macaddr = normalMac(u.sfr.macaddr ?? '');
    const vendorid = u.sfr.vendorid?.trim();
    return { sfr: { ...(macaddr ? { macaddr } : {}), ...(vendorid ? { vendorid } : {}) } };
  }
  return {
    ...(u.vlan === undefined ? {} : { vlan: u.vlan }),
    ...(u.macaddr ? { macaddr: normalMac(u.macaddr) } : {}),
  };
}

/**
 * Field codes (`vlan`, `macaddr`, `orange.username`, …), the same rules as the router. `saved`: the Orange login
 * whose password the router already has.
 */
export function dhcpErrors(u: Dhcp, saved?: string): Record<string, string> {
  const e: Record<string, string> = {};
  const v = dhcpSettings(u);
  if (v.orange) {
    const { username, password, macaddr } = v.orange;
    if (!username) e['orange.username'] = 'required';
    else if (username.length > 64) e['orange.username'] = 'too-long';
    else if (!/^fti\/[!-~]+$/.test(username)) e['orange.username'] = 'bad-value';
    if (!password) {
      if (!saved || saved !== username) e['orange.password'] = 'required';
    } else if (!/^[!-~]+$/.test(password)) e['orange.password'] = 'bad-value';
    else if (password.length > 64) e['orange.password'] = 'too-long';
    if (!macaddr) e['orange.macaddr'] = 'required';
    else if (!isMac(macaddr)) e['orange.macaddr'] = 'bad-value';
    return e;
  }
  if (v.bouygues) {
    if (!v.bouygues.macaddr) e['bouygues.macaddr'] = 'required';
    else if (!isMac(v.bouygues.macaddr)) e['bouygues.macaddr'] = 'bad-value';
    return e;
  }
  if (v.sfr) {
    const { macaddr, vendorid } = v.sfr;
    if (macaddr && !isMac(macaddr)) e['sfr.macaddr'] = 'bad-value';
    if (vendorid && !/^neufbox[A-Za-z0-9._-]*$/.test(vendorid)) e['sfr.vendorid'] = 'bad-value';
    else if (vendorid && vendorid.length > 128) e['sfr.vendorid'] = 'too-long';
    return e;
  }
  if (v.vlan !== undefined && !(Number.isInteger(v.vlan) && v.vlan >= 1 && v.vlan <= 4094))
    e.vlan = 'out-of-range';
  if (v.macaddr && !isMac(v.macaddr)) e.macaddr = 'bad-value';
  return e;
}

/** `uplink.refused.*` key for the code an Orange line answered with ("0201"). */
export function refusedKey(code: string | undefined): string {
  if (code === '0199') return 'uplink.refused.priority';
  const kind = { '01': 'line', '02': 'login', '03': 'closed', '04': 'billing' }[code?.slice(0, 2) ?? ''];
  return `uplink.refused.${kind ?? 'unknown'}`;
}
