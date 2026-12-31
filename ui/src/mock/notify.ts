// notifications (#253): the demo's notification settings, mirroring router/ucode/orbo-notify.uc and
// router/lib/orbo/notify.uc (same checks, same field codes). The demo home sends to an ntfy topic
// with quiet hours at night; Telegram is not set up and e-mail needs msmtp (feature `email`, not
// installed). Nothing is sent anywhere: a test "works" when the channel is complete, except a
// Telegram token ending in `0000` (refused, `auth`) so the error path can be seen.
import { err, ok, type ApiError, type Result } from '../api/errors';
import type {
  NotifyChanges,
  NotifyChannelId,
  NotifyEvent,
  NotifyOutcome,
  NotifySecurity,
  NotifySettings,
  NotifyWeekly,
  NotifyWeeklyMessage,
} from '../api/types';

export const EVENTS: NotifyEvent[] = [
  'device-new',
  'internet',
  'failover',
  'storage',
  'temperature',
  'update',
  'rollback',
  'allowance', // data allowance (#363)
  'cable', // cable health (#393)
  'speed', // scheduled speed tests (#397)
];
export const CHANNELS: NotifyChannelId[] = ['ntfy', 'telegram', 'email'];

/** What the router keeps (secrets included: the mock never returns them either). */
export interface MockNotify {
  enabled: boolean;
  lang: 'en' | 'fr';
  events: Record<NotifyEvent, boolean>;
  quiet: { enabled: boolean; start: string; end: string };
  rate_limit: number;
  storage_pct: number;
  weekly: NotifyWeekly;
  ntfy: { enabled: boolean; server: string; topic: string; token: string };
  telegram: { enabled: boolean; token: string; chat_id: string };
  email: {
    enabled: boolean;
    host: string;
    port: number;
    security: NotifySecurity;
    user: string;
    password: string;
    from: string;
    to: string;
  };
  last?: NotifySettings['last'];
}

export function demoNotify(nowSec: number): MockNotify {
  return {
    enabled: true,
    lang: 'en',
    events: {
      'device-new': true,
      internet: true,
      failover: true,
      storage: true,
      temperature: true,
      update: true,
      rollback: true,
      allowance: true,
      cable: true,
      speed: true,
    },
    quiet: { enabled: true, start: '22:00', end: '07:00' },
    rate_limit: 10,
    storage_pct: 90,
    weekly: { enabled: false, day: 'mon', time: '09:00' },
    ntfy: { enabled: true, server: 'https://ntfy.sh', topic: 'maple-harbor-alerts', token: '' },
    telegram: { enabled: false, token: '', chat_id: '' },
    email: {
      enabled: false,
      host: '',
      port: 587,
      security: 'starttls',
      user: '',
      password: '',
      from: '',
      to: '',
    },
    last: { at: nowSec - 3 * 3600, ok: true, channels: { ntfy: 'ok' } },
  };
}

const RE = {
  topic: /^[A-Za-z0-9_-]{1,64}$/,
  ntfyToken: /^[A-Za-z0-9_.-]{1,128}$/,
  server: /^https?:\/\/[A-Za-z0-9.-]+(:[0-9]{1,5})?(\/[A-Za-z0-9._~-]+)*\/?$/,
  tgToken: /^[0-9]{3,15}:[A-Za-z0-9_-]{20,64}$/,
  chatId: /^(-?[0-9]{1,20}|@[A-Za-z][A-Za-z0-9_]{3,31})$/,
  host: /^[A-Za-z0-9]([A-Za-z0-9-]{0,62}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,62}[A-Za-z0-9])?)*$/,
  email: /^[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,253}\.[A-Za-z]{2,63}$/,
  hhmm: /^([01][0-9]|2[0-3]):[0-5][0-9]$/,
};

// eslint-disable-next-line no-control-regex
const CONTROL = /[\u0000-\u001f\u007f]/;

function complete(n: MockNotify, id: NotifyChannelId): boolean {
  if (id === 'ntfy') return !!(n.ntfy.server && n.ntfy.topic);
  if (id === 'telegram') return !!(n.telegram.token && n.telegram.chat_id);
  return !!(n.email.host && n.email.from && n.email.to);
}

export function view(n: MockNotify, emailInstalled: boolean, queued = 0): NotifySettings {
  return {
    enabled: n.enabled,
    lang: n.lang,
    events: { ...n.events },
    quiet: { ...n.quiet },
    rate_limit: n.rate_limit,
    storage_pct: n.storage_pct,
    weekly: { ...n.weekly },
    channels: {
      ntfy: {
        enabled: n.ntfy.enabled,
        server: n.ntfy.server,
        topic_set: !!n.ntfy.topic,
        token_set: !!n.ntfy.token,
        ready: complete(n, 'ntfy'),
      },
      telegram: {
        enabled: n.telegram.enabled,
        chat_id: n.telegram.chat_id,
        token_set: !!n.telegram.token,
        ready: complete(n, 'telegram'),
      },
      email: {
        enabled: n.email.enabled,
        host: n.email.host,
        port: n.email.port,
        security: n.email.security,
        user: n.email.user,
        from: n.email.from,
        to: n.email.to,
        password_set: !!n.email.password,
        ready: complete(n, 'email'),
        installed: emailInstalled,
      },
    },
    queued,
    ...(n.last ? { last: n.last } : {}),
  };
}

function addresses(v: string): string[] | null {
  const out = v.split(/[ ,;]+/).filter(Boolean);
  return out.every((a) => RE.email.test(a)) ? out : null;
}

/** One channel value: [value, error code]. */
function field(id: NotifyChannelId, key: string, v: unknown): [unknown, string | null] {
  if (key === 'enabled') return typeof v === 'boolean' ? [v, null] : [null, 'bad-value'];
  if (key === 'port' && typeof v === 'number') v = String(v);
  if (typeof v !== 'string' || CONTROL.test(v)) return [null, 'bad-value'];
  const s = v.trim();
  if (s === '')
    return key === 'server' || key === 'port' || key === 'security' ? [null, 'required'] : ['', null];
  const test = (re: RegExp, val: unknown = s): [unknown, string | null] =>
    re.test(s) ? [val, null] : [null, 'bad-value'];
  switch (`${id}.${key}`) {
    case 'ntfy.server':
      return test(RE.server, s.replace(/\/+$/, ''));
    case 'ntfy.topic':
      return test(RE.topic);
    case 'ntfy.token':
      return test(RE.ntfyToken);
    case 'telegram.token':
      return test(RE.tgToken);
    case 'telegram.chat_id':
      return test(RE.chatId);
    case 'email.host':
      return test(RE.host);
    case 'email.port': {
      const n = /^[0-9]{1,6}$/.test(s) ? Number(s) : NaN;
      return n >= 1 && n <= 65535 ? [n, null] : [null, 'out-of-range'];
    }
    case 'email.security':
      return ['starttls', 'tls', 'none'].includes(s) ? [s, null] : [null, 'bad-value'];
    case 'email.user':
    case 'email.password':
      return s.length <= 128 ? [s, null] : [null, 'too-long'];
    case 'email.from':
      return test(RE.email);
    case 'email.to': {
      const a = addresses(s);
      if (!a || !a.length) return [null, 'bad-value'];
      return a.length > 5 ? [null, 'too-many'] : [a.join(', '), null];
    }
  }
  return [null, 'not-allowed'];
}

const KEYS: Record<NotifyChannelId, string[]> = {
  ntfy: ['enabled', 'server', 'topic', 'token'],
  telegram: ['enabled', 'token', 'chat_id'],
  email: ['enabled', 'host', 'port', 'security', 'user', 'password', 'from', 'to'],
};
const NEED: Record<NotifyChannelId, string[]> = {
  ntfy: ['topic'],
  telegram: ['token', 'chat_id'],
  email: ['host', 'from', 'to'],
};

/** Applies `set` to a copy of `n`: the new settings, or `fields`. */
export function apply(
  n: MockNotify,
  a: NotifyChanges,
  emailInstalled: boolean,
): { next: MockNotify } | { fields: Record<string, string> } {
  const f: Record<string, string> = {};
  const next = structuredClone(n);
  if (a.enabled !== undefined) {
    if (typeof a.enabled !== 'boolean') f.enabled = 'bad-value';
    else next.enabled = a.enabled;
  }
  if (a.lang !== undefined) {
    if (a.lang !== 'en' && a.lang !== 'fr') f.lang = 'bad-value';
    else next.lang = a.lang;
  }
  for (const [k, v] of Object.entries(a.events ?? {})) {
    if (!EVENTS.includes(k as NotifyEvent)) f[`events.${k}`] = 'not-allowed';
    else if (typeof v !== 'boolean') f[`events.${k}`] = 'bad-value';
    else next.events[k as NotifyEvent] = v;
  }
  if (a.quiet) {
    if (a.quiet.enabled !== undefined) next.quiet.enabled = !!a.quiet.enabled;
    for (const k of ['start', 'end'] as const) {
      const v = a.quiet[k];
      if (v === undefined) continue;
      if (!RE.hhmm.test(v)) f[`quiet.${k}`] = 'bad-value';
      else next.quiet[k] = v;
    }
    if (next.quiet.enabled && next.quiet.start === next.quiet.end) f['quiet.end'] = 'bad-value';
  }
  const range = (k: 'rate_limit' | 'storage_pct', lo: number, hi: number) => {
    const v = a[k];
    if (v === undefined) return;
    if (!Number.isInteger(v) || v < lo || v > hi) f[k] = 'out-of-range';
    else next[k] = v;
  };
  for (const [k, v] of Object.entries(a.weekly ?? {})) {
    if (k === 'enabled' && typeof v === 'boolean') next.weekly.enabled = v;
    else if (k === 'day' && WEEKLY_DAYS.includes(v as NotifyWeekly['day']))
      next.weekly.day = v as NotifyWeekly['day'];
    else if (k === 'time' && RE.hhmm.test(String(v))) next.weekly.time = String(v);
    else f[`weekly.${k}`] = ['enabled', 'day', 'time'].includes(k) ? 'bad-value' : 'not-allowed';
  }
  range('rate_limit', 1, 60);
  range('storage_pct', 50, 99);
  for (const [id, c] of Object.entries(a.channels ?? {})) {
    if (!CHANNELS.includes(id as NotifyChannelId)) {
      f[`channels.${id}`] = 'not-allowed';
      continue;
    }
    const ch = id as NotifyChannelId;
    for (const [k, v] of Object.entries(c ?? {})) {
      if (!KEYS[ch].includes(k)) {
        f[`channels.${ch}.${k}`] = 'not-allowed';
        continue;
      }
      const [val, code] = field(ch, k, v);
      if (code) f[`channels.${ch}.${k}`] = code;
      else (next[ch] as Record<string, unknown>)[k] = val;
    }
    if (next[ch].enabled) {
      for (const k of NEED[ch])
        if (!(next[ch] as Record<string, unknown>)[k] && !f[`channels.${ch}.${k}`])
          f[`channels.${ch}.${k}`] = 'required';
      if (ch === 'email' && !emailInstalled && a.channels?.email?.enabled === true)
        f['channels.email.enabled'] = 'not-found';
    }
  }
  return Object.keys(f).length ? { fields: f } : { next };
}

const WEEKLY_DAYS: NotifyWeekly['day'][] = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];

/** The demo's weekly summary (#398), written like router/lib/orbo/weekly.uc does. */
export function weekly(n: MockNotify, now: number): NotifyWeeklyMessage {
  const fr = n.lang === 'fr';
  const day = (back: number) =>
    new Date(now - back * 86400000).toLocaleDateString(fr ? 'fr' : 'en-GB', {
      day: 'numeric',
      month: 'short',
    });
  const lines = fr
    ? [
        `Du ${day(7)} au ${day(0)}`,
        '',
        `Internet : 1 coupure, 12 min (${day(3)} 14:05)`,
        '',
        'Nouveaux appareils : 2',
        '- Pixel-9',
        '- Appareil Sonos (…3f:2a)',
        '',
        'Données utilisées',
        '- Fiber : 312,4 Go',
        '- 4G : 1,2 Go',
        'Appareils les plus gourmands',
        '- Living Room TV : 121,7 Go',
        '- Emma’s MacBook : 64,3 Go',
        ...(n.events.update ? ['', 'Mises à jour disponibles : 3 paquets'] : ['']),
        `Dernière sauvegarde : ${day(2)} 03:30`,
      ]
    : [
        `${day(7)} to ${day(0)}`,
        '',
        `Internet: 1 outage, 12 min (${day(3)} 14:05)`,
        '',
        'New devices: 2',
        '- Pixel-9',
        '- Sonos device (…3f:2a)',
        '',
        'Data used',
        '- Fiber: 312.4 GB',
        '- 4G: 1.2 GB',
        'Top devices',
        '- Living Room TV: 121.7 GB',
        '- Emma’s MacBook: 64.3 GB',
        ...(n.events.update ? ['', 'Updates available: 3 packages'] : ['']),
        `Last backup: ${day(2)} 03:30`,
      ];
  return { title: `OrboHome: ${fr ? 'Résumé de la semaine' : 'Weekly summary'}`, body: lines.join('\n') };
}

/** A test send: what the router would answer. */
export function test(
  n: MockNotify,
  id: unknown,
  emailInstalled: boolean,
  nowSec: number,
  call: string,
): Result<{ sent: boolean; channel: NotifyChannelId }> {
  if (!CHANNELS.includes(id as NotifyChannelId))
    return err('invalid', 'channel must be ntfy, telegram or email', {
      call,
      fields: { channel: 'bad-value' },
    });
  const ch = id as NotifyChannelId;
  if (!complete(n, ch))
    return err('invalid', 'the channel is not set up', { call, fields: { channel: 'required' } });
  if (ch === 'email' && !emailInstalled)
    return err('not-found', 'msmtp is not installed', { call, code: 4, fields: { package: 'not-found' } });
  const outcome: NotifyOutcome = ch === 'telegram' && n.telegram.token.endsWith('0000') ? 'auth' : 'ok';
  n.last = { at: nowSec, test: true, channels: { [ch]: outcome } };
  if (outcome !== 'ok') {
    const e: Partial<ApiError> = { call, code: 9, fields: { channel: outcome } };
    return err('unknown', `the ${ch} test was not delivered (${outcome})`, e);
  }
  return ok({ sent: true, channel: ch });
}
