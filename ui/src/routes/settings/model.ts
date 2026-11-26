// Settings (#64): pure helpers — the ops staged into safe apply for the router identity, Force HTTPS
// and the dashboard's quick toggles.
import type { ChangeOp, UciConfig, UciSection } from '$api';

export type Configs = Partial<Record<'system' | 'orbo' | 'dhcp', UciConfig>>;

const str = (v: unknown) => (typeof v === 'string' ? v : '');

export function systemSection(c: Configs): UciSection | undefined {
  return Object.values(c.system ?? {}).find((s) => s['.type'] === 'system');
}

export const HOSTNAME = /^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/;

export function hostnameError(h: string): 'required' | 'bad-value' | undefined {
  if (!h.trim()) return 'required';
  return HOSTNAME.test(h.trim()) ? undefined : 'bad-value';
}

/** Hostname and time zone: a `set` on the system section with what changed. */
export function routerOps(
  c: Configs,
  hostname: string,
  zonename: string,
  tz: string | undefined,
): ChangeOp[] {
  const s = systemSection(c);
  if (!s) return [];
  const values: Record<string, string> = {};
  if (hostname.trim() !== str(s.hostname)) values.hostname = hostname.trim();
  if (zonename !== str(s.zonename)) {
    values.zonename = zonename;
    if (tz) values.timezone = tz;
  }
  return Object.keys(values).length ? [{ op: 'set', config: 'system', section: s['.name'], values }] : [];
}

/** Force HTTPS is on when Orbo's own instance redirects (orbo.main.force_https mirrors it). */
export const forceHttps = (c: Configs) => str(c.orbo?.main?.force_https) === '1';

/**
 * Force HTTPS: `orbo.main.force_https` only. The router's `/etc/init.d/orbo-https` copies it to
 * Orbo's own uhttpd instance (`uhttpd.orbo.redirect_https`); the UI never writes uhttpd.
 */
export function httpsOps(on: boolean): ChangeOp[] {
  return [{ op: 'set', config: 'orbo', section: 'main', values: { force_https: on ? '1' : '0' } }];
}

/** Dashboard quick toggles (Settings board), in the board's order. */
export const QUICK = [
  { id: 'guest-wifi', icon: 'guest' },
  { id: 'pause-kids', icon: 'pause' },
  { id: 'ad-blocking', icon: 'firewall' },
  { id: 'vpn-server', icon: 'vpn' },
  { id: 'smart-queue', icon: 'qos' },
  { id: 'vpn-client', icon: 'vpn' },
  { id: 'iot-internet', icon: 'smart-home' },
  { id: 'wifi', icon: 'wifi' },
] as const;
export type QuickId = (typeof QUICK)[number]['id'];
export const QUICK_MAX = 4;
export const QUICK_DEFAULT: QuickId[] = ['guest-wifi', 'pause-kids', 'ad-blocking', 'vpn-server'];

export function quickOf(c: Configs): QuickId[] {
  const v = c.orbo?.main?.quick;
  const list = Array.isArray(v) ? v : typeof v === 'string' ? [v] : null;
  if (!list) return [...QUICK_DEFAULT];
  return list.filter((x): x is QuickId => QUICK.some((q) => q.id === x)).slice(0, QUICK_MAX);
}

export function quickOps(c: Configs, chosen: QuickId[]): ChangeOp[] {
  const now = quickOf(c);
  if (now.length === chosen.length && now.every((x, i) => x === chosen[i])) return [];
  return [{ op: 'set', config: 'orbo', section: 'main', values: { quick: [...chosen] } }];
}

/** Toggle one quick toggle, keeping the board's order and at most four. */
export function toggleQuick(chosen: QuickId[], id: QuickId): QuickId[] {
  if (chosen.includes(id)) return chosen.filter((x) => x !== id);
  if (chosen.length >= QUICK_MAX) return chosen;
  return QUICK.map((q) => q.id).filter((x) => x === id || chosen.includes(x));
}
