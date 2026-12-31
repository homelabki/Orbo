// Is the router already set up? Decides the first-access redirect to #/setup and whether "Skip" shows.
// Also the entry point other screens use to re-run the setup (Settings › "Re-run setup").
import { backend } from '$api';
import { navigate, route } from '$lib/router.svelte';
import { goTo, resetDraft, setSection } from './draft.svelte';

/** Route of the setup wizard. Link to it with `href(SETUP_PATH)`, or call `rerunSetup()`. */
export const SETUP_PATH = '/setup';

export interface SetupStatus {
  /** An admin password is set and the router has been through setup (or was set up with LuCI). */
  configured: boolean;
  /** switch mode (#401) is on or proposed. */
  switch?: boolean;
  radios?: boolean;
}

/**
 * The router's setup status, from `orbo.wizard status`. Rejects when the router cannot answer: the
 * first-access redirect then leaves the user where they are, and the wizard hides Skip.
 */
export async function setupStatus(): Promise<SetupStatus> {
  const r = await backend.wizard.status();
  if (!r.ok) throw new Error(r.error.message);
  const { configured, switch: sw, radios } = r.data;
  return { configured, radios: radios.length > 0, ...(sw ? { switch: true } : {}) };
}

const finished = new Set<(status: SetupStatus) => void>();

/**
 * `orbo.wizard finish` (the review step, after Keep). On success, tells the open wizard that the router is
 * now configured, so Skip shows when `#/setup` is opened again (#133).
 */
export async function finishSetup(): ReturnType<typeof backend.wizard.finish> {
  const r = await backend.wizard.finish();
  if (r.ok) for (const fn of finished) fn({ configured: r.data.configured });
  return r;
}

/** Called after each successful `finishSetup()`. Returns a stop function. */
export function onSetupFinished(fn: (status: SetupStatus) => void): () => void {
  finished.add(fn);
  return () => finished.delete(fn);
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

/**
 * mesh (#250): satellite mode on or off goes through the wizard's Internet step (it moves every port to
 * LAN, skips the LAN and Wi-Fi steps and shows the reconnect guide). On: that step opens on the satellite
 * choice (or the access point one, #345: `'ap'`); off: on the router's suggestion. `'switch'` (#401) opens the
 * Port roles step, its Internet step is skipped.
 */
export function setupSatellite(on: boolean | 'ap' | 'switch'): void {
  resetDraft();
  if (on === 'switch') {
    setSection('internet', { mode: 'switch', uplinks: [] });
    goTo('ports');
    return navigate(SETUP_PATH);
  }
  if (on === 'ap') setSection('internet', { mode: 'ap', uplinks: [] });
  else if (on)
    setSection('internet', { mode: 'satellite', uplinks: [], satellite: { code: '', backhaul: 'wireless' } });
  goTo('internet');
  navigate(SETUP_PATH);
}
