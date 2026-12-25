// "Why isn't it working?" for one device (#357): what the router already knows of it, in the order that
// matters. Nothing is sent to the device.
import type { Client, ParentalStatus, WifiVerdict } from '$api';

export type Diagnosis =
  | {
      id:
        | 'offline'
        | 'blocked'
        | 'waiting'
        | 'paused'
        | 'no-address'
        | 'own-address'
        | 'weak'
        | 'limited'
        | 'ok';
    }
  | { id: 'paused-until' | 'soon'; at: number };

export function diagnose(
  c: Client,
  parental: ParentalStatus | undefined,
  wifi: WifiVerdict | undefined,
  now: number,
): Diagnosis {
  const states = [
    ...(parental?.groups.filter((g) => g.macs.includes(c.mac)) ?? []),
    ...(parental?.devices.filter((d) => d.mac === c.mac) ?? []),
  ].map((x) => x.state);
  if (c.blocked) return { id: 'blocked' };
  if (parental?.blocked.includes(c.mac)) {
    const until = states.map((s) => s.until ?? 0).reduce((a, b) => Math.max(a, b), 0);
    return until > now ? { id: 'paused-until', at: until } : { id: 'paused' };
  }
  if (!c.online) return { id: 'offline' };
  if (c.waiting) return { id: 'waiting' }; // device approval (#358)
  if (!c.ipv4) return { id: 'no-address' };
  // It gave itself an address: it never got one from the router.
  if (c.ipv4.startsWith('169.254.')) return { id: 'own-address' };
  if (c.connection.type === 'wifi' && (wifi === 'weak' || wifi === 'far')) return { id: 'weak' };
  const { down = 0, up = 0 } = c.limits ?? {};
  if ((down && down < 2000) || (up && up < 500)) return { id: 'limited' };
  const next = states.map((s) => s.next_pause ?? Infinity).reduce((a, b) => Math.min(a, b), Infinity);
  return next - now < 1800 ? { id: 'soon', at: next } : { id: 'ok' };
}
