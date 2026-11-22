// Demo build helpers for the app shell (demo banner, "Restart demo"). Safe to import in the router
// build: `isDemo` is a build-time constant and `resetDemo` does nothing there.
import * as impl from '$backend';

/** True in the demo build (GitHub Pages, mock backend, "Demo, no real router" banner). */
export const isDemo: boolean = __ORBO_DEMO__;

/** Restore the demo fixtures and sign out. The caller reloads or routes to the login screen. */
export function resetDemo(): void {
  if (!__ORBO_DEMO__) return;
  (impl as unknown as { resetDemo?: () => void }).resetDemo?.();
}
