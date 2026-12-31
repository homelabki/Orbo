// notifications (#253): the form of the Notifications screen and the `orbo.notify set` changes it
// makes. Secrets are never in NotifySettings: their fields start empty and are sent only when typed
// (or removed with `clear`), so saving other changes keeps them.
import type {
  ApiError,
  NotifyChanges,
  NotifyChannelId,
  NotifyDay,
  NotifyEvent,
  NotifyLang,
  NotifyOutcome,
  NotifySecurity,
  NotifySettings,
  NotifyWeekly,
} from '$api';
import { t } from '$i18n';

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
/** Weekly summary (#398): the days, Monday first. */
export const WEEK: NotifyDay[] = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
export const RATE_CHOICES = [1, 3, 6, 10, 20, 30, 60];
export const STORAGE_CHOICES = [80, 85, 90, 95];

/** Secrets the form can replace or remove: `<channel>.<option>`. */
export type SecretKey = 'ntfy.topic' | 'ntfy.token' | 'telegram.token' | 'email.password';

export interface NotifyForm {
  enabled: boolean;
  events: Record<NotifyEvent, boolean>;
  quiet: { enabled: boolean; start: string; end: string };
  rate_limit: string;
  storage_pct: string;
  weekly: NotifyWeekly;
  ntfy: { enabled: boolean; server: string; topic: string; token: string };
  telegram: { enabled: boolean; chat_id: string; token: string };
  email: {
    enabled: boolean;
    host: string;
    port: string;
    security: NotifySecurity;
    user: string;
    password: string;
    from: string;
    to: string;
  };
  /** Saved secrets to remove on save. */
  clear: Partial<Record<SecretKey, boolean>>;
}

export function formOf(s: NotifySettings): NotifyForm {
  const { ntfy, telegram, email } = s.channels;
  return {
    enabled: s.enabled,
    events: { ...s.events },
    quiet: { ...s.quiet },
    rate_limit: String(s.rate_limit),
    storage_pct: String(s.storage_pct),
    weekly: { ...s.weekly },
    ntfy: { enabled: ntfy.enabled, server: ntfy.server, topic: '', token: '' },
    telegram: { enabled: telegram.enabled, chat_id: telegram.chat_id, token: '' },
    email: {
      enabled: email.enabled,
      host: email.host,
      port: String(email.port),
      security: email.security,
      user: email.user,
      password: '',
      from: email.from,
      to: email.to,
    },
    clear: {},
  };
}

/** The saved secret is set and not being removed. */
export function secretSet(s: NotifySettings, f: NotifyForm, key: SecretKey): boolean {
  const [ch, opt] = key.split('.') as [NotifyChannelId, string];
  const c = s.channels[ch] as unknown as Record<string, unknown>;
  return !!c[`${opt}_set`] && !f.clear[key];
}

/**
 * What changed between the saved settings and the form, as `set` arguments (empty = nothing to
 * save). `lang` (the UI's language, for the messages) is added only with other changes.
 */
export function changesOf(s: NotifySettings, f: NotifyForm, lang?: string): NotifyChanges {
  const out: NotifyChanges = {};
  if (f.enabled !== s.enabled) out.enabled = f.enabled;
  const ev = EVENTS.filter((e) => f.events[e] !== s.events[e]);
  if (ev.length) out.events = Object.fromEntries(ev.map((e) => [e, f.events[e]]));
  const q: NotifyChanges['quiet'] = {};
  if (f.quiet.enabled !== s.quiet.enabled) q.enabled = f.quiet.enabled;
  if (f.quiet.start !== s.quiet.start) q.start = f.quiet.start;
  if (f.quiet.end !== s.quiet.end) q.end = f.quiet.end;
  if (Object.keys(q).length) out.quiet = q;
  if (Number(f.rate_limit) !== s.rate_limit) out.rate_limit = Number(f.rate_limit);
  if (Number(f.storage_pct) !== s.storage_pct) out.storage_pct = Number(f.storage_pct);
  const w: NonNullable<NotifyChanges['weekly']> = {};
  if (f.weekly.enabled !== s.weekly.enabled) w.enabled = f.weekly.enabled;
  if (f.weekly.day !== s.weekly.day) w.day = f.weekly.day;
  if (f.weekly.time !== s.weekly.time) w.time = f.weekly.time;
  if (Object.keys(w).length) out.weekly = w;

  const ch: NonNullable<NotifyChanges['channels']> = {};
  const n = s.channels.ntfy;
  const nc: NonNullable<typeof ch.ntfy> = {};
  if (f.ntfy.enabled !== n.enabled) nc.enabled = f.ntfy.enabled;
  if (f.ntfy.server.trim() !== n.server) nc.server = f.ntfy.server.trim();
  secret(nc, 'topic', f.ntfy.topic, f.clear['ntfy.topic']);
  secret(nc, 'token', f.ntfy.token, f.clear['ntfy.token']);
  if (Object.keys(nc).length) ch.ntfy = nc;

  const tg = s.channels.telegram;
  const tc: NonNullable<typeof ch.telegram> = {};
  if (f.telegram.enabled !== tg.enabled) tc.enabled = f.telegram.enabled;
  if (f.telegram.chat_id.trim() !== tg.chat_id) tc.chat_id = f.telegram.chat_id.trim();
  secret(tc, 'token', f.telegram.token, f.clear['telegram.token']);
  if (Object.keys(tc).length) ch.telegram = tc;

  const e = s.channels.email;
  const ec: NonNullable<typeof ch.email> = {};
  if (f.email.enabled !== e.enabled) ec.enabled = f.email.enabled;
  for (const k of ['host', 'user', 'from', 'to'] as const)
    if (f.email[k].trim() !== e[k]) ec[k] = f.email[k].trim();
  if (f.email.port.trim() !== String(e.port)) ec.port = Number(f.email.port.trim());
  if (f.email.security !== e.security) ec.security = f.email.security;
  secret(ec, 'password', f.email.password, f.clear['email.password']);
  if (Object.keys(ec).length) ch.email = ec;

  if (Object.keys(ch).length) out.channels = ch;
  if (Object.keys(out).length && lang && (lang === 'en' || lang === 'fr') && lang !== s.lang)
    out.lang = lang as NotifyLang;
  return out;
}

function secret(out: Record<string, unknown>, key: string, typed: string, clear?: boolean) {
  // Passwords keep their spaces; tokens and topics do not have any.
  const v = key === 'password' ? typed : typed.trim();
  if (v) out[key] = v;
  else if (clear) out[key] = '';
}

export function hasChanges(c: NotifyChanges): boolean {
  return Object.keys(c).length > 0;
}

/** `time` (`HH:MM`) is inside the quiet hours: what is due then goes out when they end. */
export function inQuiet(q: NotifySettings['quiet'], time: string): boolean {
  if (!q.enabled || q.start === q.end) return false;
  return q.start < q.end ? time >= q.start && time < q.end : time >= q.start || time < q.end;
}

/** A field error of `set` (`fields['channels.ntfy.topic']`) as text, or undefined. */
export function fieldError(e: ApiError | null, path: string): string | undefined {
  const code = e?.fields?.[path];
  if (!code) return undefined;
  return t(`notify.error.${code}`);
}

/** What a test or the last send through a channel says. */
export function outcomeText(o: NotifyOutcome | string | undefined, ch: NotifyChannelId): string {
  if (!o || o === 'ok') return t('notify.outcome.ok');
  if (o === 'auth' || o === 'not-found' || o === 'rejected') return t(`notify.outcome.${o}.${ch}`);
  return t(`notify.outcome.${o === 'missing' ? 'missing' : o}`);
}

/** The reason of a failed `test`, from its error. */
export function testOutcome(e: ApiError): NotifyOutcome | 'setup' | 'package' | null {
  const f = e.fields ?? {};
  if (f.channel === 'required') return 'setup';
  if (f.package === 'not-found') return 'package';
  return (f.channel as NotifyOutcome | undefined) ?? null;
}
