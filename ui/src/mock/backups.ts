// backups (#255): the demo's `orbo.backup`, following router/ucode/orbo-backup.uc and
// router/lib/orbo/backup.uc. The demo home keeps its history on the USB drive ("Photos", /mnt/sda1)
// while it is mounted, else on flash. Three seeded copies differ from the demo home by a few options
// (the Guest Wi-Fi name and password, a port forward, the time zone), so Compare and Restore show
// something; they are rebuilt from the fixtures, only copies taken during the demo store a snapshot.
import type { ApiError } from '../api/errors';
import type {
  BackupChange,
  BackupCompare,
  BackupEntry,
  BackupSettings,
  BackupSettingsInput,
  BackupStatus,
  BackupWhere,
  ChangeOp,
  UciConfig,
  UciValue,
} from '../api/types';
import { initialConfigs } from './fixtures/uci';
import type { Configs } from './uci';

/** Configs a copy keeps in the demo (those a restore writes, as orbo.wizard restore). */
export const RESTORE_CONFIGS = ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless'];
export const RESTORE_LABEL = 'Restore from backup';
export const COMPARE_MAX = 400;
export const HIDDEN = '(hidden)';
const SECRET =
  /(^|_)(sendopts|secretopts|key|password|passwd|secret|psk|passphrase|hash|token|private_key|preshared_key)$/;
/** Copies kept in the demo. */
const MAX_TAKEN = 6;
const USB_MAX = 32 * 1024 * 1024;
const FLASH_FREE = 19_968 * 1024;

type Mod = 'tz' | 'guest' | 'forward';

interface Stored extends Omit<BackupEntry, 'configs'> {
  /** Seeded: the changes from the fixtures. Taken in the demo: the configs themselves. */
  mods?: Mod[];
  snapshot?: Configs;
}

export interface MockBackups {
  settings?: BackupSettings;
  secrets?: { password?: boolean; passphrase?: boolean };
  taken?: Stored[];
  removed?: string[];
  last?: BackupStatus['last'];
  remote_last?: BackupStatus['remote_last'];
}

export const DEFAULT_SETTINGS: BackupSettings = {
  schedule: 'weekly',
  day: 'sun',
  time: '03:30',
  before_apply: true,
  usb: true,
  local_max: 256,
  remote: { type: 'none', url: '', user: '', keep: 10, encrypt: false },
};

export type Issue = Pick<ApiError, 'kind' | 'message' | 'fields'>;

const pad = (n: number) => String(n).padStart(2, '0');
export function idOf(ms: number): string {
  const d = new Date(ms);
  return `${d.getFullYear()}${pad(d.getMonth() + 1)}${pad(d.getDate())}-${pad(d.getHours())}${pad(d.getMinutes())}${pad(d.getSeconds())}`;
}

/** The demo's seeded copies, from the demo start (ms). */
function seeded(start: number): Stored[] {
  const day = 86_400_000;
  const at = (daysAgo: number, h: number, m: number) => {
    const d = new Date(start - daysAgo * day);
    d.setHours(h, m, 0, 0);
    return d.getTime();
  };
  const e = (ms: number, reason: Stored['reason'], mods: Mod[], size: number, label?: string): Stored => ({
    id: idOf(ms),
    time: Math.floor(ms / 1000),
    reason,
    size,
    full: reason !== 'apply',
    where: 'usb',
    mods,
    ...(label ? { label } : {}),
  });
  return [
    e(at(1, 21, 12), 'apply', ['forward'], 6_912, 'Port forwarding'),
    e(at(3, 18, 40), 'apply', ['forward', 'guest'], 6_880, 'Wi-Fi'),
    e(at(5, 3, 30), 'scheduled', ['forward', 'guest', 'tz'], 23_104),
  ];
}

function setOpt(
  cfg: UciConfig | undefined,
  match: (s: UciConfig[string]) => boolean,
  values: Record<string, string>,
) {
  for (const s of Object.values(cfg ?? {})) if (match(s)) Object.assign(s, values);
}

function fromFixtures(mods: Mod[]): Configs {
  const all = initialConfigs();
  const out: Configs = {};
  for (const n of RESTORE_CONFIGS) if (all[n]) out[n] = all[n];
  if (mods.includes('forward'))
    setOpt(out.firewall, (s) => s['.type'] === 'redirect' && s.name === 'NAS photos', { dest_port: '5000' });
  if (mods.includes('guest'))
    setOpt(out.wireless, (s) => /^guest_/.test(s['.name']), {
      ssid: 'Orbo-Visitors',
      key: 'old-guest-pass-11',
    });
  if (mods.includes('tz'))
    setOpt(out.system, (s) => s['.type'] === 'system', { zonename: 'UTC', timezone: 'UTC0' });
  return out;
}

export function snapshotOf(e: Stored): Configs {
  return e.snapshot ?? fromFixtures(e.mods ?? []);
}

/** A copy of the configs a backup keeps. */
export function snapshot(cfg: Configs): Configs {
  const out: Configs = {};
  for (const n of RESTORE_CONFIGS) if (cfg[n]) out[n] = cfg[n];
  return JSON.parse(JSON.stringify(out)) as Configs;
}

export function entries(st: MockBackups, start: number): Stored[] {
  const removed = new Set(st.removed ?? []);
  return [...(st.taken ?? []), ...seeded(start)]
    .filter((e) => !removed.has(e.id))
    .sort((a, b) => b.time - a.time);
}

export function find(st: MockBackups, start: number, id: string): Stored | undefined {
  return entries(st, start).find((e) => e.id === id);
}

function view(e: Stored): BackupEntry {
  const { mods: _m, snapshot: _s, ...v } = e;
  return { ...v, configs: e.full ? 23 : 18 };
}

export function settingsOf(st: MockBackups): BackupSettings {
  return st.settings ?? DEFAULT_SETTINGS;
}

/** Next scheduled copy after `now` (ms), Unix seconds, or null. */
export function nextRun(s: BackupSettings, now: number): number | null {
  if (s.schedule === 'off') return null;
  const [h, m] = s.time.split(':').map(Number) as [number, number];
  const days = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
  for (let i = 0; i <= 7; i++) {
    const d = new Date(now);
    d.setDate(d.getDate() + i);
    d.setHours(h, m, 0, 0);
    if (d.getTime() > now && (s.schedule === 'daily' || d.getDay() === days.indexOf(s.day)))
      return Math.floor(d.getTime() / 1000);
  }
  return null;
}

export interface Ctx {
  start: number;
  now: number;
  /** The demo USB drive is mounted. */
  usb: boolean;
  installed: Record<string, boolean>;
}

export function status(st: MockBackups, c: Ctx): BackupStatus {
  const s = settingsOf(st);
  const list = entries(st, c.start).map(view);
  const sum = (w: BackupWhere) => list.filter((e) => e.where === w).reduce((n, e) => n + e.size, 0);
  // Copies on the USB drive are not listed while it is ejected.
  const shown = c.usb ? list : list.filter((e) => e.where === 'flash');
  return {
    settings: {
      ...s,
      remote: { ...s.remote, password_set: !!st.secrets?.password, passphrase_set: !!st.secrets?.passphrase },
    },
    where: s.usb && c.usb ? 'usb' : 'flash',
    flash: { used: sum('flash'), max: s.local_max * 1024, free: FLASH_FREE },
    usb: c.usb ? { mount: '/mnt/sda1', used: sum('usb'), max: USB_MAX, free: 41_221_472_256 } : null,
    tools: {
      ccrypt: !!c.installed['backup-crypt'],
      cifs: !!c.installed['backup-smb'],
      sftp: !!c.installed['backup-sftp'],
    },
    sftp_key:
      s.remote.type === 'sftp' && c.installed['backup-sftp']
        ? 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRlbW8tb3Jiby1iYWNrdXAta2V5LW5vdC1yZWFs orbo-backup@orbo-home'
        : null,
    last: st.last ?? {
      time: shown.find((e) => e.reason === 'scheduled')?.time ?? 0,
      reason: 'scheduled',
      ok: true,
    },
    remote_last: st.remote_last ?? null,
    next: nextRun(s, c.now),
    backups: shown,
  };
}

const TIME = /^([01][0-9]|2[0-3]):[0-5][0-9]$/;

function plain(s: unknown, max: number): s is string {
  return (
    typeof s === 'string' &&
    s.length <= max &&
    !/[\s"'`\\]/.test(s) &&
    ![...s].some((ch) => ch.charCodeAt(0) < 32 || ch.charCodeAt(0) === 127)
  );
}

/** Like parse_remote in router/lib/orbo/backup.uc: is the address usable for this kind. */
export function remoteOk(type: string, url: string): boolean {
  if (!plain(url, 300)) return false;
  if (type === 'webdav')
    return /^https?:\/\/([A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])(:[0-9]{1,5})?(\/[^?#]*)?$/.test(url);
  if (type === 'smb') return /^(smb:)?\/\/([A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])\/[^/]+(\/.*)?$/.test(url);
  if (type === 'sftp')
    return /^sftp:\/\/([^@/:]+@)?([A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])(:[0-9]{1,5})?(\/.*)?$/.test(url);
  return false;
}

/** Like settings_issues. */
export function issues(a: BackupSettingsInput, secrets: MockBackups['secrets']): Record<string, string> {
  const out: Record<string, string> = {};
  if (!['off', 'daily', 'weekly'].includes(a.schedule)) out.schedule = 'bad-value';
  if (!['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'].includes(a.day)) out.day = 'bad-value';
  if (typeof a.time !== 'string' || !TIME.test(a.time)) out.time = 'bad-value';
  if (!Number.isInteger(a.local_max) || a.local_max < 64 || a.local_max > 1024)
    out.local_max = 'out-of-range';
  const r = a.remote;
  if (!r || !['none', 'webdav', 'smb', 'sftp'].includes(r.type)) {
    out['remote.type'] = 'bad-value';
    return out;
  }
  if (r.keep !== undefined && (!Number.isInteger(r.keep) || r.keep < 1 || r.keep > 100))
    out['remote.keep'] = 'out-of-range';
  if (r.type === 'none') return out;
  if (!r.url) out['remote.url'] = 'required';
  else if (!remoteOk(r.type, r.url)) out['remote.url'] = 'bad-value';
  if (r.user && !plain(r.user, 64)) out['remote.user'] = 'bad-value';
  else if (r.type === 'smb' && !r.user) out['remote.user'] = 'required';
  else if (r.type === 'sftp' && !r.user && !/^sftp:\/\/[^@/:]+@/.test(r.url ?? ''))
    out['remote.user'] = 'required';
  if (r.encrypt) {
    const p = r.passphrase;
    if (p && (p.length < 8 || p.length > 128))
      out['remote.passphrase'] = p.length < 8 ? 'too-short' : 'bad-value';
    else if (!p && !secrets?.passphrase) out['remote.passphrase'] = 'required';
  }
  return out;
}

export function configure(st: MockBackups, a: BackupSettingsInput): void {
  const r = a.remote;
  const none = r.type === 'none';
  st.settings = {
    schedule: a.schedule,
    day: a.day,
    time: a.time,
    before_apply: a.before_apply,
    usb: a.usb,
    local_max: a.local_max,
    remote: {
      type: r.type,
      url: none ? '' : r.url,
      user: none ? '' : r.user,
      keep: r.keep ?? 10,
      encrypt: !none && r.encrypt,
    },
  };
  const old = st.secrets ?? {};
  st.secrets = none
    ? {}
    : {
        password: r.clear_password ? false : !!r.password || !!old.password,
        passphrase: r.encrypt ? !!r.passphrase || !!old.passphrase : false,
      };
}

/** Adds a copy of `cfg` taken at `now` (ms); skipped when the newest copy has the same configs. */
export function take(
  st: MockBackups,
  c: Ctx,
  cfg: Configs,
  reason: 'manual' | 'apply',
  label?: string,
): BackupEntry | null {
  const snap = snapshot(cfg);
  const newest = entries(st, c.start)[0];
  if (
    newest &&
    JSON.stringify(snapshotOf(newest)) === JSON.stringify(snap) &&
    (newest.full || reason === 'apply')
  )
    return null;
  const s = settingsOf(st);
  const e: Stored = {
    id: idOf(c.now),
    time: Math.floor(c.now / 1000),
    reason,
    size: reason === 'apply' ? 6_944 : 23_232,
    full: reason !== 'apply',
    where: s.usb && c.usb ? 'usb' : 'flash',
    snapshot: snap,
    ...(label ? { label } : {}),
  };
  st.taken = [e, ...(st.taken ?? [])].slice(0, MAX_TAKEN);
  if (reason === 'manual') st.last = { time: e.time, reason: 'manual', ok: true };
  return view(e);
}

/* ── compare (diff_config of router/lib/orbo/backup.uc) ───────────────── */

function keyed(cfg: UciConfig | undefined): Map<string, UciConfig[string]> {
  const out = new Map<string, UciConfig[string]>();
  const count: Record<string, number> = {};
  for (const s of Object.values(cfg ?? {}).sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0))) {
    const t = s['.type'];
    if (s['.anonymous']) {
      const n = count[t] ?? 0;
      count[t] = n + 1;
      out.set(`@${t}[${n}]`, s);
    } else out.set(s['.name'], s);
  }
  return out;
}

const show = (o: string, v: UciValue | undefined) => (SECRET.test(o) ? HIDDEN : v);

export function diffConfig(a: UciConfig | undefined, b: UciConfig | undefined): BackupChange[] {
  const A = keyed(a);
  const B = keyed(b);
  const out: BackupChange[] = [];
  for (const [k, s] of A) if (!B.has(k)) out.push({ section: k, type: s['.type'], change: 'removed' });
  for (const [k, sb] of B) {
    const sa = A.get(k);
    if (!sa) {
      out.push({ section: k, type: sb['.type'], change: 'added' });
      continue;
    }
    const opts = [...new Set([...Object.keys(sa), ...Object.keys(sb)])].filter((o) => !o.startsWith('.'));
    for (const o of opts) {
      const va = sa[o] as UciValue | undefined;
      const vb = sb[o] as UciValue | undefined;
      const base = { section: k, type: sb['.type'], option: o };
      if (va === undefined) out.push({ ...base, change: 'added', after: show(o, vb)! });
      else if (vb === undefined) out.push({ ...base, change: 'removed', before: show(o, va)! });
      else if (JSON.stringify(va) !== JSON.stringify(vb))
        out.push({ ...base, change: 'changed', before: show(o, va)!, after: show(o, vb)! });
    }
  }
  return out;
}

export function compare(before: Configs, after: Configs): Pick<BackupCompare, 'configs' | 'truncated'> {
  const configs: BackupCompare['configs'] = [];
  let n = 0;
  let truncated = false;
  for (const name of [...new Set([...Object.keys(before), ...Object.keys(after)])].sort()) {
    const a = before[name];
    const b = after[name];
    let changes = diffConfig(a, b);
    if (!changes.length && a && b) continue;
    if (n + changes.length > COMPARE_MAX) {
      changes = changes.slice(0, COMPARE_MAX - n);
      truncated = true;
    }
    n += changes.length;
    configs.push({ config: name, change: !a ? 'added' : !b ? 'removed' : 'changed', changes });
    if (truncated) break;
  }
  return { configs, truncated };
}

/** Ops that make `cur` equal to `snap` for the configs a restore writes (only what differs). */
export function restoreOps(snap: Configs, cur: Configs): ChangeOp[] {
  const ops: ChangeOp[] = [];
  for (const config of RESTORE_CONFIGS) {
    const want = snap[config];
    const have = cur[config] ?? {};
    if (!want) continue;
    for (const name of Object.keys(have)) if (!want[name]) ops.push({ op: 'delete', config, section: name });
    for (const [name, s] of Object.entries(want)) {
      const values: Record<string, UciValue> = {};
      for (const [k, v] of Object.entries(s)) if (!k.startsWith('.')) values[k] = v as UciValue;
      const h = have[name];
      if (!h) {
        ops.push({ op: 'add', config, type: s['.type'], ...(s['.anonymous'] ? {} : { name }), values });
        continue;
      }
      const changed: Record<string, UciValue> = {};
      for (const [k, v] of Object.entries(values))
        if (JSON.stringify(h[k]) !== JSON.stringify(v)) changed[k] = v;
      const gone = Object.keys(h).filter((k) => !k.startsWith('.') && values[k] === undefined);
      if (Object.keys(changed).length) ops.push({ op: 'set', config, section: name, values: changed });
      if (gone.length) ops.push({ op: 'delete', config, section: name, options: gone });
    }
  }
  return ops;
}
