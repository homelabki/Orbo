// Settings (#64): pure helpers — the ops staged into safe apply for the router identity and Force
// HTTPS. The dashboard's quick toggles live in $lib/dashboard/quick.svelte (#204).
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
