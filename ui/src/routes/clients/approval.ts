// Device approval (#358): pure helpers of the Clients and dashboard cards. No Svelte.
import type { ApprovalStatus, Client, PendingChange } from '$api';

/** The devices to show: connected now and kept off the Internet until approved. */
export const waitingOf = (clients: Client[] | undefined): Client[] =>
  (clients ?? []).filter((c) => c.waiting && c.online);

/** Why approval is on but lets everybody through, when the user can do something about it. */
export function failing(s: ApprovalStatus | undefined): 'list' | 'write' | 'nft' | undefined {
  if (!s?.enabled || s.active) return undefined;
  return s.reason === 'list' || s.reason === 'write' || s.reason === 'nft' ? s.reason : undefined;
}

/** On or off in the staged changes; undefined when they do not touch it. */
export function stagedApproval(changes: PendingChange[] | null): boolean | undefined {
  let on: boolean | undefined;
  for (const c of changes ?? [])
    if (c.config === 'orbo' && c.section === 'approval' && c.option === 'enabled') on = c.value === '1';
  return on;
}
