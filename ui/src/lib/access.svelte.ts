// accounts (#257): what the signed-in account may do, from rpcd's grants for this session
// (`session access` without an object). The router enforces every call itself; the UI only uses this
// to hide or disable what would be refused. Unknown (not loaded, or an older router) means "allowed",
// so a failed lookup never locks an admin out of the screens.
import type { SessionAcl } from '$api';

export const access = $state({
  /** Who signed in (remembered by this browser: rpcd does not tell a session its user name). */
  username: 'root',
  acl: null as SessionAcl | null,
});

/** fnmatch-style `*` / `?` as rpcd uses for object and method names in its grants. */
function glob(pattern: string, s: string): boolean {
  const re = pattern
    .replace(/[.+^${}()|[\]\\]/g, '\\$&')
    .replace(/\*/g, '.*')
    .replace(/\?/g, '.');
  return new RegExp(`^${re}$`).test(s);
}

function granted(map: Record<string, string[]> | undefined, object: string, fn: string): boolean {
  return Object.entries(map ?? {}).some(([o, fns]) => glob(o, object) && fns.some((f) => glob(f, fn)));
}

/** May this session call `object method`? */
export function can(object: string, fn: string): boolean {
  return access.acl === null || granted(access.acl.ubus, object, fn);
}

/** May this session change anything through Orbo (the `orbo` ACL group's write part)? */
export function canWrite(): boolean {
  return access.acl === null || granted(access.acl['access-group'], 'orbo', 'write');
}

/** Signed in with an account that may look but not change (read-only, #257). */
export function readOnly(): boolean {
  return !canWrite();
}

/** family (#263): may only pause / resume parental groups (the `orbo-family` group, not `orbo`). */
export function family(acl = access.acl): boolean {
  const g = acl?.['access-group'];
  return !!g && !granted(g, 'orbo', 'read') && granted(g, 'orbo-family', 'write');
}

/** May this session use Orbo at all (the `orbo` group's read part, or a family account)? */
export function canUseOrbo(acl: SessionAcl | null): boolean {
  return acl === null || granted(acl['access-group'], 'orbo', 'read') || family(acl);
}

/** two-step (#395): the password was right and rpcd waits for the code before giving any Orbo right. */
export function needsCode(acl: SessionAcl | null): boolean {
  return acl !== null && !canUseOrbo(acl) && granted(acl.ubus, 'orbo.twostep', 'verify');
}

const USER_KEY = 'orbo.user';

export function rememberUser(username: string): void {
  access.username = username;
  try {
    localStorage.setItem(USER_KEY, username);
  } catch {
    /* storage unavailable: shown as root after a reload */
  }
}

export function storedUser(): string {
  try {
    return localStorage.getItem(USER_KEY) || 'root';
  } catch {
    return 'root';
  }
}

export function setAcl(acl: SessionAcl | null): void {
  access.acl = acl;
}

export function clearAccess(): void {
  access.acl = null;
}
