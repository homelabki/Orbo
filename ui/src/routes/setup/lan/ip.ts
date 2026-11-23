// IPv4 arithmetic for the LAN step (#31): the same rules as `orbo.wizard validate` (router/lib/orbo/wizard.uc).
import type { WizardSubnet } from '$api';

const IPV4 = /^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/;

export const isIpv4 = (s: unknown): s is string => typeof s === 'string' && IPV4.test(s);
export const ipToInt = (s: string): number => s.split('.').reduce((n, b) => n * 256 + +b, 0);
export const intToIp = (n: number): string =>
  [24, 16, 8, 0].map((sh) => Math.floor(n / 2 ** sh) % 256).join('.');

/** Number of addresses in a /mask block. */
export const blockSize = (mask: number): number => 2 ** (32 - mask);
/** First address (network address) of the /mask block holding `ip`. */
export const netOf = (ip: string, mask: number): number => ipToInt(ip) - (ipToInt(ip) % blockSize(mask));

/** "255.255.255.0" for 24. */
export const netmask = (mask: number): string => intToIp(2 ** 32 - blockSize(mask));

/** Usable host range of a subnet: network + 1 … broadcast − 1. */
export function hostRange(s: WizardSubnet): { min: number; max: number } {
  const net = netOf(s.address, s.mask);
  return { min: net + 1, max: net + blockSize(s.mask) - 2 };
}

/** Whether `ip` is a usable host address of the subnet. */
export function inSubnet(ip: string, s: WizardSubnet): boolean {
  const { min, max } = hostRange(s);
  const n = ipToInt(ip);
  return n >= min && n <= max;
}

/** Two subnets share addresses (the smaller prefix decides). */
export function overlaps(a: WizardSubnet, b: WizardSubnet): boolean {
  const m = Math.min(a.mask, b.mask);
  return netOf(a.address, m) === netOf(b.address, m);
}

/**
 * The DHCP range moved into the subnet of `to`, keeping its offsets from the network address of `from`
 * (192.168.1.100–250 → 10.0.0.100–250) and clamped to the usable hosts, skipping the router address.
 */
export function moveRange(
  range: { start: string; end: string },
  from: WizardSubnet,
  to: WizardSubnet,
): { start: string; end: string } {
  const { min, max } = hostRange(to);
  const net = netOf(to.address, to.mask);
  const ok = isIpv4(range.start) && isIpv4(range.end) && isIpv4(from.address);
  const fromNet = ok ? netOf(from.address, from.mask) : 0;
  const size = blockSize(to.mask);
  let s = ok ? ipToInt(range.start) - fromNet : 100;
  let e = ok ? ipToInt(range.end) - fromNet : 250;
  if (s < 1 || s >= size - 1 || e < s) [s, e] = [Math.min(100, size - 2), Math.min(250, size - 2)];
  let start = Math.max(min, Math.min(max, net + s));
  let end = Math.max(start, Math.min(max, net + e));
  const router = ipToInt(to.address);
  if (router >= start && router <= end) {
    if (router - min > max - router) end = router - 1;
    else start = router + 1;
    start = Math.max(min, start);
    end = Math.max(start, end);
  }
  return { start: intToIp(start), end: intToIp(end) };
}
