// accounts (#257): what the Accounts card offers for each rpcd login, mirroring router/ucode/orbo-accounts.uc
// (root is never changed, the last admin is never removed or demoted) plus "not yourself" (the router
// would let an admin remove their own account; the screen does not, so nobody signs themselves out).
import type { Account } from '$api';

export type EditableRole = 'admin' | 'readonly' | 'family'; // family (#263)

/** Same rule as the plugin (rpcd takes any name; this keeps it simple to type in LuCI and Orbo). */
const USERNAME = /^[A-Za-z0-9_][A-Za-z0-9_.-]{0,31}$/;

export function usernameIssue(name: string, list: Account[]): 'required' | 'bad-name' | 'exists' | null {
  if (!name) return 'required';
  if (!USERNAME.test(name)) return 'bad-name';
  return list.some((a) => a.username === name) ? 'exists' : null;
}

/** Admins that would be left if `username` had `role` (null: removed). Accounts without a password do not count. */
export function adminsAfter(list: Account[], username: string, role: EditableRole | null): number {
  return list.filter((a) => (a.username === username ? role : a.role) === 'admin' && a.password !== 'none')
    .length;
}

/** Why an account cannot be removed, or null. */
export function removeBlock(a: Account, list: Account[], me: string): 'root' | 'self' | 'last-admin' | null {
  if (a.root) return 'root';
  if (a.username === me) return 'self';
  if (a.role === 'admin' && adminsAfter(list, a.username, null) === 0) return 'last-admin';
  return null;
}

/** Why the role of an account cannot change to `role`, or null. */
export function roleBlock(
  a: Account,
  role: EditableRole,
  list: Account[],
  me: string,
): 'root' | 'self' | 'last-admin' | null {
  if (a.root) return 'root';
  if (role === a.role) return null;
  if (a.username === me) return 'self';
  if (a.role === 'admin' && adminsAfter(list, a.username, role) === 0) return 'last-admin';
  return null;
}

const RANK = ['admin', 'readonly', 'family'];

/** Root first, then admins, read-only, family and custom accounts, by name. */
export function sorted(list: Account[]): Account[] {
  const rank = (a: Account) => (a.root ? 0 : RANK.includes(a.role) ? RANK.indexOf(a.role) + 1 : 4);
  return [...list].sort((a, b) => rank(a) - rank(b) || a.username.localeCompare(b.username));
}
