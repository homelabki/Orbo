// What an address says by itself, shared by What's open (#396) and the public address (#426). Pure.

export type LineState = 'public' | 'cgnat' | 'private' | 'none';

export const ipv4 = (ip: string): number[] | null => {
  const p = ip.split('.').map(Number);
  return p.length === 4 && p.every((n) => Number.isInteger(n) && n >= 0 && n <= 255) ? p : null;
};

/** Provider profiles whose lines can have a private address: SFR / RED gives 10.x.y.z to many. */
export const isDirect = (provider: unknown) => provider === 'sfr' || provider === 'bouygues';

/**
 * What an uplink's own IPv4 address says: 100.64.0.0/10 is carrier-grade NAT (RFC 6598), 192.0.0.0/24 the
 * router's end of DS-Lite or 464XLAT (the provider's NAT too); a private address means another router in
 * front, the provider's box or the provider itself. `direct`: the router stands in the box's place (a provider
 * profile, #425), so there is no other router: the private address is the provider's NAT.
 */
export function addressKind(ip: string | undefined, direct = false): LineState {
  const p = ip ? ipv4(ip) : null;
  if (!p) return 'none';
  const [a, b, c] = p as [number, number, number, number];
  if ((a === 100 && b >= 64 && b < 128) || (a === 192 && b === 0 && c === 0)) return 'cgnat';
  if (a === 10 || (a === 172 && b >= 16 && b < 32) || (a === 192 && b === 168))
    return direct ? 'cgnat' : 'private';
  return a === 0 || a === 127 || (a === 169 && b === 254) ? 'none' : 'public';
}
