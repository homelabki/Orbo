// Shared by the wizard frame and its Welcome (restore) and Review steps. Kept out of draft.svelte.ts and
// status.ts, which the app shell loads (src/App.svelte), so the shell's chunk does not grow.
import { backend } from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { navigate } from '$lib/router.svelte';
import { resetDraft } from './draft.svelte';

/** Forget the draft and go to the dashboard. */
export function toDashboard(): void {
  resetDraft();
  navigate('/');
}

/** Drop the changes the router staged again after a revert (the draft still holds them). */
export async function discardStaged(): Promise<void> {
  apply.dismiss();
  if (apply.state === 'staged') {
    await backend.apply.discard();
    await apply.refresh();
  }
}
