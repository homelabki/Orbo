// The DHCP uplink's extra settings (#425): VLAN ID, MAC address and the experimental Orange (France) profile,
// shared by the Internet page and the setup wizard. The router checks them again and makes the UCI ops
// (router/lib/orbo/wan.uc, orange.uc).
import type { UplinkProto, WizardUplink } from '$api';

/** The connection types to pick from: the protocols, and Orange (DHCP with its profile). */
export type UplinkKind = UplinkProto | 'orange';

type Dhcp = Pick<WizardUplink, 'proto' | 'vlan' | 'macaddr' | 'orange'>;

export const ORANGE_VLAN = 832;

export const kindOf = (u: Pick<WizardUplink, 'proto' | 'orange'>): UplinkKind =>
  u.proto === 'dhcp' && u.orange ? 'orange' : u.proto;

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
export function dhcpSettings(u: Dhcp): Pick<WizardUplink, 'vlan' | 'macaddr' | 'orange'> {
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
