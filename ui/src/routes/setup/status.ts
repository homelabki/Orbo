// Is the router already set up? Decides the first-access redirect to #/setup and whether "Skip" shows.
// Also the entry point other screens use to re-run the setup (Settings › "Re-run setup").
import { backend } from '$api';
import { navigate, route } from '$lib/router.svelte';
import { resetDraft } from './draft.svelte';

/** Route of the setup wizard. Link to it with `href(SETUP_PATH)`, or call `rerunSetup()`. */
export const SETUP_PATH = '/setup';

export interface SetupStatus {
  /** An admin password is set and the router has been through setup (or was set up with LuCI). */
  configured: boolean;
}

/**
 * The router's setup status, from `orbo.wizard status`. Rejects when the router cannot answer: the
 * first-access redirect then leaves the user where they are, and the wizard hides Skip.
 */
export async function setupStatus(): Promise<SetupStatus> {
  const r = await backend.wizard.status();
  if (!r.ok) throw new Error(r.error.message);
  return { configured: r.data.configured };
}

/** First access: after sign-in, send an unconfigured router to the wizard. Returns whether it redirected. */
export async function redirectIfUnconfigured(
  status: () => Promise<SetupStatus> = setupStatus,
): Promise<boolean> {
  if (route.segments[0] === SETUP_PATH.slice(1)) return false;
  let configured = true;
  try {
    configured = (await status()).configured;
  } catch {
    // Unknown status: leave the user where they are.
  }
  if (configured) return false;
  navigate(SETUP_PATH, { replace: true });
  return true;
}

/** Start the setup again from the first step, keeping the current configuration until it is applied. */
export function rerunSetup(): void {
  resetDraft();
  navigate(SETUP_PATH);
}
