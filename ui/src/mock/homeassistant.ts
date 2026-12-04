// home assistant (#258): the demo's `orbo.homeassistant`, mirroring router/ucode/orbo-homeassistant.uc and
// the checks of router/lib/orbo/homeassistant.uc. The demo home has not set it up yet (and the MQTT client
// is not installed), so Settings › Integrations shows the install card first. Test connection: a broker
// name ending in `.invalid` is unknown, port 1 refuses, the password `wrong` is refused; anything else
// answers. Once on, the "router" publishes every interval.
import type { ApiError } from '../api/errors';
import type {
  HomeAssistantInput,
  HomeAssistantSettings,
  HomeAssistantStatus,
  HomeAssistantTest,
} from '../api/types';

export interface MockHomeAssistant {
  settings?: HomeAssistantSettings;
  /** Never returned, like the router's root-only file. */
  password?: string;
  ca?: string;
  /** When it was turned on (ms). */
  since?: number;
}

export const DEFAULTS: HomeAssistantSettings = {
  enabled: false,
  host: '',
  port: 1883,
  username: '',
  tls: false,
  tls_insecure: false,
  prefix: 'homeassistant',
  interval: 60,
  trackers: 'named',
  commands: false,
  node_id: '',
};

const NODE = 'orbo_c0ffee007319';
const HOST = /^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$/;
const IPV6 = /^[0-9A-Fa-f:.]{2,45}$/;
const PREFIX = /^[A-Za-z0-9_-]+(\/[A-Za-z0-9_-]+)*$/;
// eslint-disable-next-line no-control-regex
const CONTROL = /[\u0000-\u001f\u007f]/;

type Issue = Pick<ApiError, 'kind' | 'message' | 'fields'>;

/** The router's `check`: [settings, fields]. */
export function check(
  cur: HomeAssistantSettings,
  a: HomeAssistantInput,
): [HomeAssistantSettings, Record<string, string>] {
  const out = { ...cur };
  const f: Record<string, string> = {};
  for (const k of ['enabled', 'tls', 'tls_insecure', 'commands'] as const) {
    if (a[k] === undefined) continue;
    if (typeof a[k] !== 'boolean') f[k] = 'bad-value';
    else out[k] = a[k];
  }
  if (a.host !== undefined) {
    const h = String(a.host).trim();
    if (h && (h.length > 253 || !(HOST.test(h) || (h.includes(':') && IPV6.test(h))))) f.host = 'bad-value';
    else out.host = h;
  }
  if (a.port !== undefined) {
    if (!Number.isInteger(a.port) || a.port < 1 || a.port > 65535) f.port = 'out-of-range';
    else out.port = a.port;
  }
  if (a.username !== undefined) {
    if (/\s/.test(a.username) || CONTROL.test(a.username)) f.username = 'bad-value';
    else if (a.username.length > 128) f.username = 'too-long';
    else out.username = a.username;
  }
  if (a.password !== undefined) {
    if (CONTROL.test(a.password)) f.password = 'bad-value';
    else if (a.password.length > 256) f.password = 'too-long';
  }
  if (a.prefix !== undefined) {
    if (!PREFIX.test(a.prefix) || a.prefix.length > 64) f.prefix = 'bad-value';
    else out.prefix = a.prefix;
  }
  if (a.interval !== undefined) {
    if (a.interval !== 30 && a.interval !== 60) f.interval = 'bad-value';
    else out.interval = a.interval;
  }
  if (a.trackers !== undefined) {
    if (!['named', 'all', 'none'].includes(a.trackers)) f.trackers = 'bad-value';
    else out.trackers = a.trackers;
  }
  if (a.ca !== undefined && a.ca !== '' && !a.ca.includes('-----BEGIN CERTIFICATE-----')) f.ca = 'bad-value';
  if (out.enabled && !out.host && !f.host) f.host = 'required';
  return [out, f];
}

export function status(
  st: MockHomeAssistant,
  client: HomeAssistantStatus['client'],
  t: number,
): HomeAssistantStatus {
  const s = st.settings ?? DEFAULTS;
  const out: HomeAssistantStatus = {
    settings: s,
    password_set: !!st.password,
    ca_set: !!st.ca,
    client,
    listening: s.enabled && s.commands && !!s.host && client !== null,
  };
  if (s.node_id) {
    const b = `orbo/${s.node_id}`;
    out.topics = {
      discovery: `${s.prefix}/device/${s.node_id}/config`,
      status: `${b}/status`,
      state: `${b}/state`,
      commands: `${b}/cmd/#`,
      test: `${b}/test`,
      birth: `${s.prefix}/status`,
    };
  }
  if (s.enabled && st.since !== undefined && client) {
    const sec = Math.floor(t / 1000);
    const since = Math.floor(st.since / 1000);
    if (sec - since >= 3) {
      const published = sec - ((sec - since) % s.interval);
      const r = reach(s, st.password);
      out.last = r.ok
        ? { at: published, ok: true, published }
        : {
            at: published,
            ok: false,
            ...(r.error ? { error: r.error } : {}),
            ...(r.message ? { message: r.message } : {}),
          };
    }
  }
  return out;
}

/** Whether the demo broker answers these settings. */
function reach(s: HomeAssistantSettings, password?: string): HomeAssistantTest {
  if (s.host.endsWith('.invalid')) return { ok: false, error: 'dns', message: 'Error: Unknown host.' };
  if (s.port === 1) return { ok: false, error: 'refused', message: 'Error: Connection refused' };
  if (password === 'wrong')
    return { ok: false, error: 'auth', message: 'Connection error: Connection Refused: not authorised.' };
  return { ok: true };
}

export function configure(
  st: MockHomeAssistant,
  a: HomeAssistantInput,
  client: HomeAssistantStatus['client'],
  t: number,
): Issue | null {
  const [s, f] = check(st.settings ?? DEFAULTS, a);
  if (Object.keys(f).length)
    return { kind: 'invalid', message: 'invalid settings, nothing was saved', fields: f };
  if (s.enabled && s.tls && client === 'nossl')
    return { kind: 'invalid', message: 'TLS needs mosquitto-client-ssl', fields: { tls: 'needs-ssl' } };
  s.node_id ||= NODE;
  const was = st.settings?.enabled ?? false;
  st.settings = s;
  if (a.password !== undefined) st.password = a.password || undefined;
  if (a.ca !== undefined) st.ca = a.ca || undefined;
  if (s.enabled && (!was || a.host !== undefined)) st.since = t;
  if (!s.enabled) delete st.since;
  return null;
}

export function test(
  st: MockHomeAssistant,
  a: HomeAssistantInput,
  client: HomeAssistantStatus['client'],
): Issue | HomeAssistantTest {
  const [s, f] = check(st.settings ?? DEFAULTS, { ...a, enabled: false });
  if (Object.keys(f).length) return { kind: 'invalid', message: 'invalid settings', fields: f };
  if (!s.host) return { kind: 'invalid', message: 'no broker', fields: { host: 'required' } };
  if (!client) return { ok: false, error: 'not-installed' };
  if (s.tls && client !== 'ssl') return { ok: false, error: 'needs-ssl' };
  return reach(s, a.password ?? st.password);
}
