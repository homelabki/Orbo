// accounts (#257): the demo's rpcd login sections, following router/ucode/orbo-accounts.uc, and the
// ACL rpcd gives each role (built from router/acl/orbo.json, so a read-only demo session is refused
// exactly the calls the router refuses).
import acl from '../../../router/acl/orbo.json';
import { err, ok, type Result } from '../api/errors';
import type { Account, SessionAcl } from '../api/types';

export type Role = 'admin' | 'readonly' | 'family'; // family (#263)

/** An account besides root. The demo keeps the password itself (in this browser's sessionStorage only). */
export interface MockAccount {
  username: string;
  password: string;
  role: Role;
}

/** The demo home's read-only account (made in LuCI, say). */
export const DEMO_ACCOUNTS: MockAccount[] = [
  { username: 'viewer', password: 'harbor-view-7319', role: 'readonly' },
  // family (#263): pause / resume the parental groups, nothing else.
  { username: 'family', password: 'harbor-kids-7319', role: 'family' },
];

const scopes = acl.orbo as {
  read: { ubus: Record<string, string[]> };
  write: { ubus: Record<string, string[]> };
};
const names = (u: Record<string, string[]>) =>
  Object.entries(u).flatMap(([o, fns]) => fns.map((f) => `${o}.${f}`));
/** family (#263): the `orbo-family` group. */
const fam = acl['orbo-family'] as typeof scopes;
const WRITES = new Set([...names(scopes.write.ubus), ...names(fam.write.ubus)]);
/** What a family session may call: its group, plus the mock's own names for `session access`. */
const FAMILY = new Set([...names(fam.read.ubus), ...names(fam.write.ubus), 'session.resume', 'session.acl']);

/** Is this mock call name (`object.method`) a write in the ACL? */
export const isWrite = (call: string): boolean => WRITES.has(call);

/** Would rpcd refuse `call` (mock name `object.method`) to a session with `role`? */
export const denied = (role: Role | undefined, call: string): boolean =>
  role === 'family' ? !FAMILY.has(call) : role === 'readonly' && WRITES.has(call);

/** two-step (#395): what a session may call before its code is checked (the `orbo-twostep` group). */
const STEP = acl['orbo-twostep'].read.ubus as Record<string, string[]>;
const STEP_CALLS = new Set([...names(STEP), 'session.resume', 'session.acl']);
export const deniedBeforeCode = (call: string): boolean => !STEP_CALLS.has(call);
export const ACL_BEFORE_CODE: SessionAcl = {
  'access-group': { 'orbo-twostep': ['read'], unauthenticated: ['read'] },
  ubus: STEP,
};

/** What `session access` answers for a role (the `orbo` group only, like an Orbo-only router). */
export function aclFor(role: Role): SessionAcl {
  const ubus: Record<string, string[]> = {};
  const add = (u: Record<string, string[]>) => {
    for (const [o, fns] of Object.entries(u)) ubus[o] = [...(ubus[o] ?? []), ...fns];
  };
  if (role === 'family') {
    add(fam.read.ubus);
    add(fam.write.ubus);
    return { 'access-group': { 'orbo-family': ['read', 'write'], unauthenticated: ['read'] }, ubus };
  }
  add(scopes.read.ubus);
  if (role === 'admin') add(scopes.write.ubus);
  return {
    'access-group': { orbo: role === 'admin' ? ['read', 'write'] : ['read'], unauthenticated: ['read'] },
    ubus,
  };
}

const ROOT: Account = {
  username: 'root',
  role: 'admin',
  root: true,
  password: 'shadow',
  read: ['*'],
  write: ['*'],
};

export function list(extra: MockAccount[]): Account[] {
  return [
    ROOT,
    ...extra.map((a): Account => ({
      username: a.username,
      role: a.role,
      root: false,
      password: 'hash',
      read: a.role === 'family' ? ['orbo-family'] : ['*'],
      write: a.role === 'admin' ? ['*'] : a.role === 'family' ? ['orbo-family'] : [],
    })),
  ];
}

const USERNAME = /^[A-Za-z0-9_][A-Za-z0-9_.-]{0,31}$/;

function passwordIssue(pw: unknown): string | null {
  if (typeof pw !== 'string' || !pw) return 'required';
  if (/[\n\r\0]/.test(pw)) return 'bad-value';
  if (new TextEncoder().encode(pw).length > 256) return 'too-long';
  return [...pw].length < 10 ? 'too-short' : null;
}

const invalid = (call: string, fields: Record<string, string>) =>
  err('invalid', 'invalid account', { call, code: 2, fields });

const isRole = (r: unknown): r is Role => r === 'admin' || r === 'readonly' || r === 'family';

/** Mutates `extra`. */
export function add(
  extra: MockAccount[],
  a: { username: string; password: string; role: string },
  call: string,
): Result<Account[]> {
  const fields: Record<string, string> = {};
  if (!a.username) fields.username = 'required';
  else if (!USERNAME.test(a.username)) fields.username = 'bad-name';
  const pw = passwordIssue(a.password);
  if (pw) fields.password = pw;
  if (!isRole(a.role)) fields.role = a.role ? 'bad-value' : 'required';
  if (Object.keys(fields).length) return invalid(call, fields);
  if (a.username === 'root' || extra.some((x) => x.username === a.username))
    return invalid(call, { username: 'exists' });
  extra.push({ username: a.username, password: a.password, role: a.role as Role });
  return ok(list(extra));
}

function target(extra: MockAccount[], username: string, call: string): Result<MockAccount> {
  if (!username) return invalid(call, { username: 'required' });
  if (username === 'root') return invalid(call, { username: 'not-allowed' });
  const a = extra.find((x) => x.username === username);
  return a ? ok(a) : invalid(call, { username: 'not-found' });
}

/** Mutates `extra`. root is always an admin here, so `last-admin` cannot happen in the demo. */
export function update(
  extra: MockAccount[],
  username: string,
  changes: { role?: string; password?: string },
  call: string,
): Result<Account[]> {
  const t = target(extra, username, call);
  if (!t.ok) return t;
  const fields: Record<string, string> = {};
  if (changes.role !== undefined && !isRole(changes.role)) fields.role = 'bad-value';
  if (changes.password !== undefined) {
    const pw = passwordIssue(changes.password);
    if (pw) fields.password = pw;
  }
  if (changes.role === undefined && changes.password === undefined) fields.role = 'required';
  if (Object.keys(fields).length) return invalid(call, fields);
  if (changes.role !== undefined) t.data.role = changes.role as Role;
  if (changes.password !== undefined) t.data.password = changes.password;
  return ok(list(extra));
}

/** Mutates `extra`. */
export function remove(extra: MockAccount[], username: string, call: string): Result<Account[]> {
  const t = target(extra, username, call);
  if (!t.ok) return t;
  extra.splice(extra.indexOf(t.data), 1);
  return ok(list(extra));
}
