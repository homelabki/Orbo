// Which uplinks the UI shows (#199, #217). Pure, no Svelte.
//
// Rule: wan, wan2 and wwan are one "Internet" unless the router runs dual WAN (`isDual`: an mwan3
// policy with several tracked uplinks). Outside dual WAN the UI shows ONE internet item: the uplink
// carrying the traffic, wired or Wi-Fi, never a second dead one next to it. With dual WAN every
// uplink is shown, a member that is down included: that is a real problem.
import type { WanOverview, WanStatus } from '$api';

/** Online in netifd and not offline or left out in mwan3. */
export const isOnline = (u: WanStatus) => u.up && u.mwan3 !== 'offline' && u.mwan3 !== 'disabled';

/** Uplinks carrying traffic now (online and not standby). */
export const activeUplinks = (ov: WanOverview) =>
  ov.uplinks.filter((u) => isOnline(u) && u.mwan3 !== 'standby');

/**
 * Dual WAN: an mwan3 failover or balance policy with at least two uplinks it tracks (not left out).
 * The stock mwan3 config names a `balanced` policy even on a one-uplink router, hence the count.
 */
export const isDual = (ov: WanOverview) =>
  !!ov.policy && ov.uplinks.filter((u) => u.mwan3 && u.mwan3 !== 'disabled').length >= 2;

/**
 * Uplinks to show. Dual WAN: all. Otherwise one: the active uplink; when none is online, the one
 * mwan3 (or the setup) chose, i.e. the first not left out of mwan3, else the first configured.
 */
export function shownUplinks(ov: WanOverview): WanStatus[] {
  if (isDual(ov) || ov.uplinks.length < 2) return ov.uplinks;
  const active = activeUplinks(ov);
  if (active.length) return active.slice(0, 1);
  const standby = ov.uplinks.find(isOnline);
  if (standby) return [standby];
  return [ov.uplinks.find((u) => u.mwan3 !== 'disabled') ?? ov.uplinks[0]!];
}

/** The same overview with only the uplinks to show, for code that summarises it. */
export const shownOverview = (ov: WanOverview): WanOverview => ({ ...ov, uplinks: shownUplinks(ov) });
