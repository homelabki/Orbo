// fleet (#79): the demo's `orbo.fleet` (following router/lib/orbo/fleet.uc) and two other Orbo
// routers the browser would reach through their own /ubus: "Garage" (192.168.1.2) signs in with any
// non-empty password except `wrong`; "Cabin" (10.20.0.1) never answers. Nothing is fetched: the
// other routers are simulated here, each with sessions of its own.
import { FLEET_MAX, FLEET_NAME_MAX, MEMBER_SESSION_TIMEOUT, parseAddress } from '../api/fleet';
import type { FleetMember } from '../api/contract';
import type { ApiError, Result } from '../api/errors';
import type {
  ApplyStatus,
  ChangeOp,
  FleetOverview,
  FleetRouter,
  FleetSession,
  SystemUpload,
  UciConfig,
  UciSection,
} from '../api/types';
import { hash } from './clock';
import { WIFI_PASSWORD } from './fixtures/uci';
import * as sysm from './system';

export const GARAGE = '192.168.1.2';
export const CABIN = '10.20.0.1';
export const MEMBER_WRONG_PASSWORD = 'wrong';

export interface MockFleet {
  next: number;
  routers: FleetRouter[];
  /** Sessions on the simulated routers: id → address and expiry (clock ms). */
  sessions: Record<string, { address: string; expiresAt: number }>;
  seq: number;
  /** fleet bulk (#172): Garage's own config, safe apply and firmware upload. */
  garage?: MockMember;
}

export type Issue = Pick<ApiError, 'kind' | 'message' | 'fields'>;
export type Outcome<T> = { ok: true; data: T } | { ok: false; issue: Issue };

const yes = <T>(data: T): Outcome<T> => ({ ok: true, data });
const no = (kind: Issue['kind'], message: string, fields?: Record<string, string>): Outcome<never> => ({
  ok: false,
  issue: { kind, message, ...(fields ? { fields } : {}) },
});

/** The demo list: Garage and Cabin, added a few weeks before the demo starts. */
export function initialFleet(start: number): MockFleet {
  const added = Math.floor(start / 1000) - 21 * 86400;
  return {
    next: 3,
    routers: [
      { id: 'r1', name: 'Garage', address: GARAGE, added },
      { id: 'r2', name: 'Cabin', address: CABIN, added: added + 3600 },
    ],
    sessions: {},
    seq: 0,
  };
}

function nameIssue(name: unknown): string | null {
  if (name === undefined || name === null || name === '') return null;
  if (typeof name !== 'string') return 'bad-value';
  if (name.length > FLEET_NAME_MAX) return 'too-long';
  // eslint-disable-next-line no-control-regex -- control characters are what is refused
  return /[\x00-\x1f\x7f]/.test(name) ? 'bad-value' : null;
}

export function add(f: MockFleet, r: { address: string; name?: string }, now: number): Outcome<FleetRouter> {
  const a = parseAddress(typeof r.address === 'string' ? r.address : '');
  if ('error' in a) return no('invalid', 'invalid address', { address: a.error });
  const bad = nameIssue(r.name);
  if (bad) return no('invalid', 'invalid name', { name: bad });
  if (f.routers.some((x) => x.address === a.address))
    return no('invalid', `${a.address} is already in the list`, { address: 'exists' });
  if (f.routers.length >= FLEET_MAX)
    return no('invalid', `at most ${FLEET_MAX} routers`, { address: 'too-many' });
  const router = {
    id: `r${f.next}`,
    name: (r.name ?? '').trim(),
    address: a.address,
    added: Math.floor(now / 1000),
  };
  f.next++;
  f.routers.push(router);
  return yes(router);
}

function find(f: MockFleet, id: string): Outcome<number> {
  if (!id) return no('invalid', 'id is required', { id: 'required' });
  const i = f.routers.findIndex((r) => r.id === id);
  return i < 0 ? no('not-found', `router ${id} not found`, { id: 'not-found' }) : yes(i);
}

export function rename(f: MockFleet, id: string, name: string): Outcome<FleetRouter> {
  const i = find(f, id);
  if (!i.ok) return i;
  const bad = nameIssue(name);
  if (bad) return no('invalid', 'invalid name', { name: bad });
  const r = f.routers[i.data]!;
  r.name = (name ?? '').trim();
  return yes(r);
}

export function remove(f: MockFleet, id: string): Outcome<FleetRouter> {
  const i = find(f, id);
  if (!i.ok) return i;
  return yes(f.routers.splice(i.data, 1)[0]!);
}

/* ── the simulated routers ─────────────────────────────────────────── */

const unreachable = () => no('network', 'TypeError: Failed to fetch');

/** Only Garage answers; every other address behaves like a router that is off (or not allowing it). */
const answers = (address: string) => address === GARAGE;

export function login(
  f: MockFleet,
  address: string,
  username: string,
  password: string,
  now: number,
  seed: number,
): Outcome<FleetSession> {
  if (!answers(address) || isDown(f, now)) return unreachable();
  if (username !== 'root' || !password || password === MEMBER_WRONG_PASSWORD)
    return no('permission-denied', 'Access denied');
  f.seq++;
  let session = '';
  for (let i = 0; i < 4; i++)
    session += hash(`fleet:${address}:${f.seq}:${i}`, seed).toString(16).padStart(8, '0');
  f.sessions[session] = { address, expiresAt: now + MEMBER_SESSION_TIMEOUT * 1000 };
  return yes({ session, timeout: MEMBER_SESSION_TIMEOUT });
}

function touch(f: MockFleet, address: string, session: string, now: number): Outcome<true> {
  if (!answers(address) || isDown(f, now)) return unreachable();
  const s = f.sessions[session];
  if (!s || s.address !== address || now >= s.expiresAt) {
    delete f.sessions[session];
    return no('session-expired', 'Session expired');
  }
  s.expiresAt = now + MEMBER_SESSION_TIMEOUT * 1000;
  return yes(true);
}

/** Garage: a small router in the garage, up since 3 days before the demo started. */
export function overview(
  f: MockFleet,
  address: string,
  session: string,
  now: number,
  start: number,
): Outcome<FleetOverview> {
  const t = touch(f, address, session, now);
  if (!t.ok) return t;
  const MiB = 1024 * 1024;
  return yes({
    hostname: 'garage',
    model: 'Orbo Demo AX1800',
    version: '25.12.0',
    uptime: Math.floor((now - start) / 1000) + (3 * 24 + 6) * 3600 + 41 * 60,
    memory: { total: 256 * MiB, available: 171 * MiB },
    clients: 3,
    internet: true,
  });
}

export function logout(f: MockFleet, address: string, session: string): Outcome<void> {
  if (!answers(address)) return unreachable();
  delete f.sessions[session];
  return yes(undefined);
}

/** Make every session on the simulated routers expire (tests). */
export function expireAll(f: MockFleet): void {
  f.sessions = {};
}

/* ── fleet bulk (#172): Garage's uci, safe apply and firmware ──────── */

/** Garage's checks are `pending` for this long after apply, then `ok`. */
export const MEMBER_CHECK_MS = 2000;

export interface MockMember {
  /** Committed `system` and `wireless`. */
  uci: Record<string, UciConfig>;
  staged: ChangeOp[];
  apply?: { at: number; timeout: number };
  last?: ApplyStatus['last'];
  sys: sysm.MockSystem;
  /** Restarting after sysupgrade until this clock time (ms). */
  downUntil?: number;
}

const sec = (type: string, name: string, i: number, o: Record<string, string>): UciSection => ({
  '.anonymous': false,
  '.type': type,
  '.name': name,
  '.index': i,
  ...o,
});

function initialMember(): MockMember {
  const ap = (radio: string) => ({
    device: radio,
    mode: 'ap',
    ssid: 'Orbo-Home',
    network: 'lan',
    encryption: 'sae-mixed',
    key: WIFI_PASSWORD,
  });
  return {
    uci: {
      system: {
        cfg01e48a: {
          ...sec('system', 'cfg01e48a', 0, {
            hostname: 'garage',
            zonename: 'Europe/Paris',
            timezone: 'CET-1CEST,M3.5.0,M10.5.0/3',
          }),
          '.anonymous': true,
        },
      },
      wireless: {
        radio0: sec('wifi-device', 'radio0', 0, { type: 'mac80211', band: '2g', channel: 'auto' }),
        radio1: sec('wifi-device', 'radio1', 1, { type: 'mac80211', band: '5g', channel: '36' }),
        home_2g: sec('wifi-iface', 'home_2g', 2, ap('radio0')),
        home_5g: sec('wifi-iface', 'home_5g', 3, ap('radio1')),
      },
    },
    staged: [],
    sys: {},
  };
}

const memberOf = (f: MockFleet) => (f.garage ??= initialMember());

function isDown(f: MockFleet, now: number): boolean {
  const g = f.garage;
  if (!g?.downUntil) return false;
  if (now < g.downUntil) return true;
  // Back from the upgrade: the upload lived in RAM.
  delete g.downUntil;
  delete g.sys.upload;
  return false;
}

/** Runs `fn` on Garage after the same session check as `overview`. */
export function onMember<T>(
  f: MockFleet,
  address: string,
  session: string,
  now: number,
  fn: (g: MockMember, now: number) => Outcome<T>,
): Outcome<T> {
  const t = touch(f, address, session, now);
  return t.ok ? fn(memberOf(f), now) : t;
}

function withOps(uci: Record<string, UciConfig>, ops: ChangeOp[]): Record<string, UciConfig> {
  const out = JSON.parse(JSON.stringify(uci)) as Record<string, UciConfig>;
  for (const o of ops) {
    const s = o.op === 'set' ? out[o.config]?.[o.section] : undefined;
    if (s && o.op === 'set') Object.assign(s, o.values);
  }
  return out;
}

const CHECK_IDS = ['wan', 'lan', 'ui', 'dns'] as const;

export function memberStatus(g: MockMember, now: number): ApplyStatus {
  const a = g.apply;
  if (a && now - a.at >= a.timeout * 1000) {
    // Nobody kept it: rpcd's timer rolls it back; the changes are staged again.
    g.last = {
      outcome: 'rolled-back',
      at: Math.floor(now / 1000),
      reason: 'timeout',
      changes: g.staged.length,
    };
    delete g.apply;
  } else if (a) {
    const ok = now - a.at >= MEMBER_CHECK_MS;
    return {
      state: 'confirming',
      changes: g.staged.length,
      timeout: a.timeout,
      seconds_left: Math.ceil((a.timeout * 1000 - (now - a.at)) / 1000),
      checks: CHECK_IDS.map((id) => ({ id, status: ok ? 'ok' : 'pending' })),
      ...(g.last ? { last: g.last } : {}),
    };
  }
  return {
    state: g.staged.length ? 'staged' : 'idle',
    changes: g.staged.length,
    checks: [],
    ...(g.last ? { last: g.last } : {}),
  };
}

function stage(g: MockMember, ops: ChangeOp[], now: number): Outcome<ApplyStatus> {
  if (g.apply) return no('conflict', 'A change is waiting for confirmation');
  const fields: Record<string, string> = {};
  ops.forEach((o, i) => {
    if (o.op !== 'set' || !g.uci[o.config]?.[o.section]) fields[`ops.${i}`] = 'rejected';
  });
  if (Object.keys(fields).length) return no('invalid', 'Invalid change', fields);
  g.staged.push(...ops);
  return yes(memberStatus(g, now));
}

function applyNow(g: MockMember, timeout: number, now: number): Outcome<ApplyStatus> {
  if (g.apply) return no('conflict', 'A change is waiting for confirmation');
  if (!g.staged.length) return no('invalid', 'Nothing to apply', { changes: 'none' });
  g.apply = { at: now, timeout };
  return yes(memberStatus(g, now));
}

function keep(g: MockMember, now: number): Outcome<ApplyStatus> {
  memberStatus(g, now);
  if (!g.apply) return no('conflict', 'Nothing is waiting for confirmation');
  g.uci = withOps(g.uci, g.staged);
  g.last = { outcome: 'kept', at: Math.floor(now / 1000), changes: g.staged.length };
  g.staged = [];
  delete g.apply;
  return yes(memberStatus(g, now));
}

const sysOut = <T>(r: T | sysm.Issue): Outcome<T> => (sysm.isIssue(r) ? { ok: false, issue: r } : yes(r));

function sysupgrade(f: MockFleet, g: MockMember, now: number): Outcome<SystemUpload> {
  const u = g.sys.upload;
  if (u?.kind !== 'firmware' || u.state !== 'complete')
    return no('conflict', 'No firmware image uploaded', { upload: 'none' });
  if (!u.check) return no('conflict', 'Check the image first', { check: 'required' });
  if (!u.check.ok) return no('conflict', 'The image was rejected', { check: 'rejected' });
  u.state = 'flashing';
  const view = sysm.uploadView(u)!;
  // It restarts: offline for a few minutes, every session there is gone.
  g.downUntil = now + sysm.FLASH_SECONDS * 1000;
  for (const [id, s] of Object.entries(f.sessions)) if (s.address === GARAGE) delete f.sessions[id];
  return yes(view);
}

export type MemberRun = <T>(
  name: string,
  fn: (g: MockMember, now: number) => Outcome<T>,
) => Promise<Result<T>>;

/** The member calls of the mock backend, each through `run` (latency, Garage's session check). */
export function memberApi(f: () => MockFleet, run: MemberRun): FleetMember {
  return {
    uci: {
      get: (config) =>
        run('uci.get', (g) =>
          g.uci[config] ? yes(withOps(g.uci, g.staged)[config]!) : no('not-found', 'Not found'),
        ),
    },
    apply: {
      stage: (ops, _label) => run('orbo.apply.stage', (g, t) => stage(g, ops, t)),
      discard: () =>
        run('orbo.apply.discard', (g, t) => {
          if (g.apply) return no('conflict', 'A change is waiting for confirmation');
          g.staged = [];
          return yes(memberStatus(g, t));
        }),
      apply: (timeout = 60) => run('orbo.apply.apply', (g, t) => applyNow(g, timeout, t)),
      status: () => run('orbo.apply.status', (g, t) => yes(memberStatus(g, t))),
      keep: () => run('orbo.apply.keep', (g, t) => keep(g, t)),
    },
    maintenance: {
      status: () => run('orbo.system.status', (g, t) => yes(sysm.status(g.sys, t))),
      uploadStart: (kind, size) =>
        run('orbo.system.uploadStart', (g) => sysOut(sysm.start(g.sys, kind, size))),
      uploadChunk: (offset, data) =>
        run('orbo.system.uploadChunk', (g) => sysOut(sysm.chunk(g.sys, offset, data))),
      uploadCancel: () =>
        run('orbo.system.uploadCancel', (g, t) => {
          delete g.sys.upload;
          return yes(sysm.status(g.sys, t));
        }),
      firmwareCheck: () => run('orbo.system.firmwareCheck', (g) => sysOut(sysm.check(g.sys))),
      sysupgrade: () => run('orbo.system.sysupgrade', (g, t) => sysupgrade(f(), g, t)),
    },
  };
}
