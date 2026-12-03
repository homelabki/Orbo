// system (#66): the demo's `orbo.system`, following router/ucode/orbo-system.uc and
// router/lib/orbo/system.uc: chunked uploads within a fake RAM limit, the image check, the reboot
// schedule. Uploads keep only their size and first bytes (sessionStorage is small).
import type { ApiError } from '../api/errors';
import type { RebootDay, RebootSchedule, SystemStatus, SystemUpload } from '../api/types';

export const CHUNK_MAX = 48 * 1024;
export const BACKUP_MAX = 512 * 1024;
/** The demo router: 512 MB RAM, about 300 MB free for uploads. */
export const UPLOAD_MAX = 300 * 1024 * 1024;
/** How long the demo router is offline after sysupgrade or a factory reset, seconds. */
export const FLASH_SECONDS = 180;

export const DAYS: RebootDay[] = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];

export interface MockSystem {
  upload?: SystemUpload & { head?: string };
  /** Absent: the Maintenance board's weekly restart, Sunday 04:00. */
  reboot?: Omit<RebootSchedule, 'next'>;
}

export const DEFAULT_REBOOT: Omit<RebootSchedule, 'next'> = { enabled: true, day: 'sun', time: '04:00' };

export type Issue = Pick<ApiError, 'kind' | 'message' | 'fields'>;

/** Next restart after `now` (ms), in the browser's local time; Unix seconds. */
export function nextRun(s: Omit<RebootSchedule, 'next'>, now: number): number | undefined {
  if (!s.enabled) return undefined;
  const [h, m] = s.time.split(':').map(Number) as [number, number];
  const want = s.day === 'daily' ? -1 : DAYS.indexOf(s.day);
  for (let i = 0; i <= 7; i++) {
    const d = new Date(now);
    d.setDate(d.getDate() + i);
    d.setHours(h, m, 0, 0);
    if (d.getTime() > now && (want < 0 || d.getDay() === want)) return Math.floor(d.getTime() / 1000);
  }
  return undefined;
}

export function schedule(st: MockSystem, now: number): RebootSchedule {
  const s = st.reboot ?? DEFAULT_REBOOT;
  const next = nextRun(s, now);
  return next === undefined ? { ...s } : { ...s, next };
}

export function scheduleIssues(s: unknown): Record<string, string> {
  const v = (s ?? {}) as Record<string, unknown>;
  const out: Record<string, string> = {};
  if (typeof v.enabled !== 'boolean') out.enabled = 'required';
  if (typeof v.day !== 'string' || !['daily', ...DAYS].includes(v.day)) out.day = 'bad-value';
  if (typeof v.time !== 'string' || !/^([01][0-9]|2[0-3]):[0-5][0-9]$/.test(v.time)) out.time = 'bad-value';
  return out;
}

export function uploadView(u: MockSystem['upload']): SystemUpload | null {
  if (!u) return null;
  const { head: _h, ...v } = u;
  return v;
}

export function status(st: MockSystem, now: number): SystemStatus {
  return {
    upload_max: UPLOAD_MAX,
    chunk_max: CHUNK_MAX,
    backup_max: BACKUP_MAX,
    upload: uploadView(st.upload),
    reboot: schedule(st, now),
    luci: { installed: true, http_port: 80, https_port: 443 },
  };
}

export function start(st: MockSystem, kind: unknown, size: unknown): Issue | SystemUpload {
  if (kind !== 'backup' && kind !== 'firmware')
    return { kind: 'invalid', message: 'Cannot take this upload', fields: { kind: 'bad-value' } };
  if (!Number.isInteger(size) || (size as number) < 1)
    return { kind: 'invalid', message: 'Cannot take this upload', fields: { size: 'required' } };
  const max = kind === 'backup' ? BACKUP_MAX : UPLOAD_MAX;
  if ((size as number) > max)
    return { kind: 'invalid', message: 'Cannot take this upload', fields: { size: 'too-long' } };
  st.upload = { kind, state: 'receiving', size: size as number, received: 0 };
  return uploadView(st.upload)!;
}

function decode(data: string): string | null {
  try {
    return atob(data);
  } catch {
    return null;
  }
}

/** A stable fake SHA-256 for the demo (hex, 64 characters). */
function fakeSha(size: number, head: string): string {
  let h = 2166136261 ^ size;
  for (const c of head) h = Math.imul(h ^ c.charCodeAt(0), 16777619);
  return Array.from({ length: 8 }, (_, i) =>
    ((h ^ Math.imul(i + 1, 2654435761)) >>> 0).toString(16).padStart(8, '0'),
  ).join('');
}

export function chunk(st: MockSystem, offset: unknown, data: unknown): Issue | SystemUpload {
  const u = st.upload;
  if (!u || u.state !== 'receiving')
    return { kind: 'conflict', message: 'Bad upload chunk', fields: { upload: 'none' } };
  const bad = (f: Record<string, string>): Issue => ({
    kind: 'invalid',
    message: 'Bad upload chunk',
    fields: f,
  });
  if (!Number.isInteger(offset) || offset !== u.received) return bad({ offset: 'bad-value' });
  if (typeof data !== 'string' || !data) return bad({ data: 'required' });
  if (data.length > CHUNK_MAX) return bad({ data: 'too-long' });
  const raw = decode(data);
  if (raw === null) return bad({ data: 'bad-value' });
  if (u.received + raw.length > u.size) return bad({ data: 'too-long' });
  if (u.received === 0) u.head = raw.slice(0, 2);
  u.received += raw.length;
  if (u.received === u.size) {
    u.state = 'complete';
    if (u.kind === 'backup' && !(u.head?.charCodeAt(0) === 0x1f && u.head?.charCodeAt(1) === 0x8b)) {
      delete st.upload;
      return { kind: 'invalid', message: 'Not a backup archive', fields: { data: 'bad-value' } };
    }
    u.sha256 = fakeSha(u.size, u.head ?? '');
  }
  return uploadView(u)!;
}

/**
 * The demo's `sysupgrade -T`: an image must be at least 1 MB and must not start like a gzip
 * backup (a common mix-up); anything else passes.
 */
export function check(st: MockSystem): Issue | SystemUpload {
  const u = st.upload;
  if (u?.kind !== 'firmware' || u.state !== 'complete')
    return { kind: 'conflict', message: 'No firmware image uploaded', fields: { upload: 'none' } };
  const messages: string[] = [];
  if (u.head?.charCodeAt(0) === 0x1f && u.head?.charCodeAt(1) === 0x8b)
    messages.push('Invalid image type. This looks like a backup, not a firmware image.');
  else if (u.size < 1024 * 1024) messages.push('Image too small: not a sysupgrade image for this device.');
  u.check = { ok: messages.length === 0, messages };
  return uploadView(u)!;
}

/** A small `sysupgrade -b`-style .tar.gz (etc/config/system and orbo), base64: the demo's backup download. */
export const DEMO_BACKUP =
  'H4sIAD7VB2sC/+3TsW7CMBSFYa/lKbx5qmJDnDwBe18hUBcyxBfZzlCenoRIRWLp0qKi/t9yJd/hWjo6oeyrvcSP/lDlz1zCoH6enTR1fZ2T+2md2yjnN9Z637TN9O7cuvVKW/UAYy5dmr6i/qcle71kv3qRU+kl6qPkErshaCNpJ69HGYL5Wp4lhmW5HZOcQvXWpT6blcLzCbf+z1H/yo3v+m/9+q7/tnU1/X9g/+fstRm6Pt56vqzGFN61cdQbAAAAAAAAAAAAAADgb7oA82jQNwAoAAA=';

export function isIssue(r: unknown): r is Issue {
  return !!r && typeof r === 'object' && 'kind' in r && 'message' in r;
}
