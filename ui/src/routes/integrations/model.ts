// Settings › Integrations (#258): the Home Assistant form, its checks (the same as the router's,
// router/lib/orbo/homeassistant.uc `check`) and what is sent to `orbo.homeassistant configure`.
import type { FeatureId, HomeAssistantInput, HomeAssistantStatus } from '$api';

export interface HaForm {
  enabled: boolean;
  host: string;
  port: string;
  username: string;
  /** Typed password; empty keeps the stored one. */
  password: string;
  tls: boolean;
  /** Check the broker certificate's host name (the opposite of `tls_insecure`). */
  checkName: boolean;
  /** PEM of a custom CA; only sent when `caTouched`. */
  ca: string;
  caTouched: boolean;
  prefix: string;
  interval: 30 | 60;
  trackers: 'named' | 'all' | 'none';
  commands: boolean;
}

export function formFrom(st: HomeAssistantStatus): HaForm {
  const s = st.settings;
  return {
    enabled: s.enabled,
    host: s.host,
    port: String(s.port),
    username: s.username,
    password: '',
    tls: s.tls,
    checkName: !s.tls_insecure,
    ca: '',
    caTouched: false,
    prefix: s.prefix,
    interval: s.interval,
    trackers: s.trackers,
    commands: s.commands,
  };
}

const HOST = /^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$/;
const IPV6 = /^[0-9A-Fa-f:.]{2,45}$/;
const PREFIX = /^[A-Za-z0-9_-]+(\/[A-Za-z0-9_-]+)*$/;
// eslint-disable-next-line no-control-regex
const CONTROL = /[\u0000-\u001f\u007f]/;

export const validHost = (h: string) => HOST.test(h) || (h.includes(':') && IPV6.test(h));

/** Field → i18n suffix of `integrations.ha.error.*`. */
export function formErrors(f: HaForm): Record<string, string> {
  const out: Record<string, string> = {};
  const host = f.host.trim();
  if (!host) {
    if (f.enabled) out.host = 'required';
  } else if (host.length > 253 || !validHost(host)) out.host = 'bad-value';
  const port = Number(f.port);
  if (!/^\d+$/.test(f.port.trim()) || port < 1 || port > 65535) out.port = 'out-of-range';
  if (/\s/.test(f.username) || CONTROL.test(f.username)) out.username = 'bad-value';
  else if (f.username.length > 128) out.username = 'too-long';
  if (CONTROL.test(f.password)) out.password = 'bad-value';
  else if (f.password.length > 256) out.password = 'too-long';
  if (!PREFIX.test(f.prefix) || f.prefix.length > 64) out.prefix = 'bad-value';
  if (f.caTouched && f.ca.trim() && !f.ca.includes('-----BEGIN CERTIFICATE-----')) out.ca = 'bad-value';
  return out;
}

/** What `configure` / `test` get: every setting, the password only when typed, the CA only when edited. */
export function toInput(f: HaForm): HomeAssistantInput {
  return {
    enabled: f.enabled,
    host: f.host.trim(),
    port: Number(f.port),
    username: f.username,
    tls: f.tls,
    tls_insecure: f.tls && !f.checkName,
    prefix: f.prefix,
    interval: f.interval,
    trackers: f.trackers,
    commands: f.commands,
    ...(f.password ? { password: f.password } : {}),
    ...(f.caTouched ? { ca: f.ca.trim() ? `${f.ca.trim()}\n` : '' } : {}),
  };
}

/** The MQTT client the form needs installed first, or null: TLS needs the TLS build. */
export function clientNeeded(tls: boolean, client: HomeAssistantStatus['client']): FeatureId | null {
  if (tls) return client === 'ssl' ? null : 'mqtt_tls';
  return client ? null : 'mqtt';
}

/** The default port follows TLS while the port is still the other default. */
export function portFor(tls: boolean, port: string): string {
  if (tls && port === '1883') return '8883';
  if (!tls && port === '8883') return '1883';
  return port;
}

export type HaState =
  | { kind: 'off' }
  | { kind: 'waiting' }
  | { kind: 'ok'; at: number }
  | { kind: 'error'; error: string; message?: string; at: number };

/** The status line: off, waiting for the first publish, last publish ok, or the last error. */
export function haState(st: HomeAssistantStatus): HaState {
  if (!st.settings.enabled) return { kind: 'off' };
  const l = st.last;
  if (!l) return { kind: 'waiting' };
  if (l.ok) return { kind: 'ok', at: l.published ?? l.at };
  return {
    kind: 'error',
    error: l.error ?? 'unknown',
    ...(l.message ? { message: l.message } : {}),
    at: l.at,
  };
}
