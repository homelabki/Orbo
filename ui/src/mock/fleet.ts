// fleet (#79): the demo's `orbo.fleet` (following router/lib/orbo/fleet.uc) and two other Orbo
// routers the browser would reach through their own /ubus: "Garage" (192.168.1.2) signs in with any
// non-empty password except `wrong`; "Cabin" (10.20.0.1) never answers. Nothing is fetched: the
// other routers are simulated here, each with sessions of its own.
import { FLEET_MAX, FLEET_NAME_MAX, MEMBER_SESSION_TIMEOUT, parseAddress } from '../api/fleet';
import type { ApiError } from '../api/errors';
import type { FleetOverview, FleetRouter, FleetSession } from '../api/types';
import { hash } from './clock';

export const GARAGE = '192.168.1.2';
export const CABIN = '10.20.0.1';
export const MEMBER_WRONG_PASSWORD = 'wrong';

export interface MockFleet {
  next: number;
  routers: FleetRouter[];
  /** Sessions on the simulated routers: id → address and expiry (clock ms). */
  sessions: Record<string, { address: string; expiresAt: number }>;
  seq: number;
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
  if (!answers(address)) return unreachable();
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
  if (!answers(address)) return unreachable();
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
