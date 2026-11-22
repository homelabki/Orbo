// Signed-in state of the app. The shell renders only while `session.phase === 'app'`; otherwise the login
// screen shows. The URL is never touched on the way to login, so after signing in again the user lands on the
// screen they were on (or the deep link they opened).
import { backend, type ApiError, type Backend, type BoardInfo } from '$api';

export type Phase = 'boot' | 'login' | 'app';
/** Why the login screen is showing, for its message. */
export type LoginReason = 'expired' | 'signed-out' | null;

/** What the login screen shows before a session exists (rpcd answers nothing without one). */
export interface RouterHint {
  hostname: string;
  model: string;
  release: string;
}

export const session = $state({
  phase: 'boot' as Phase,
  reason: null as LoginReason,
  /** Set when the boot check could not reach the router. */
  error: null as ApiError | null,
  board: null as BoardInfo | null,
});

const HINT_KEY = 'orbo.router';

export function routerHint(): RouterHint | null {
  try {
    const v = JSON.parse(localStorage.getItem(HINT_KEY) ?? 'null') as RouterHint | null;
    return v && typeof v.hostname === 'string' ? v : null;
  } catch {
    return null;
  }
}

function saveHint(b: BoardInfo) {
  try {
    const hint: RouterHint = { hostname: b.hostname, model: b.model, release: b.release.version };
    localStorage.setItem(HINT_KEY, JSON.stringify(hint));
  } catch {
    /* storage unavailable: the login screen falls back to the address */
  }
}

let api: Backend = backend;
let wired: Backend | null = null;

/** Check the stored session and pick the first screen. Call once at startup. */
export async function boot(b: Backend = backend): Promise<void> {
  api = b;
  if (wired !== b) {
    wired = b;
    b.session.onExpired(expired);
  }
  const r = await api.session.resume();
  session.error = r.ok ? null : r.error;
  if (r.ok && r.data) await enter();
  else session.phase = 'login';
}

/** The login screen calls this after `session.login` succeeds. */
export async function signedIn(): Promise<void> {
  session.reason = null;
  session.error = null;
  await enter();
}

/** Load the board info first so the shell renders complete (model name), then show it. */
async function enter() {
  const r = await api.system.board();
  if (r.ok) {
    session.board = r.data;
    saveHint(r.data);
  } else if (r.error.kind === 'session-expired') {
    session.phase = 'login';
    session.reason = 'expired';
    return;
  }
  session.phase = 'app';
}

/** Any call found the session gone (idle timeout, reboot, logout elsewhere). */
export function expired(): void {
  if (session.phase !== 'app') return;
  session.phase = 'login';
  session.reason = 'expired';
}

export async function logout(): Promise<void> {
  await api.session.logout();
  session.phase = 'login';
  session.reason = 'signed-out';
}

/**
 * Is the session still alive? The shell calls this on navigation and when the tab becomes visible again,
 * never on a timer: every call refreshes rpcd's idle timeout, and polling would keep sessions alive forever.
 */
export async function checkSession(): Promise<void> {
  if (session.phase !== 'app') return;
  const r = await api.session.resume();
  if (r.ok && !r.data) expired();
}

/** Back to the login screen without a message (demo restart). */
export function toLogin(): void {
  session.phase = 'login';
  session.reason = null;
}

/** "Orbo Demo AX3000" → "AX3000": the short model name shown next to the logo. */
export function shortModel(model: string | undefined): string {
  const words = (model ?? '').trim().split(/\s+/).filter(Boolean);
  const last = words.at(-1) ?? '';
  return /\d/.test(last) ? last : words.join(' ');
}
