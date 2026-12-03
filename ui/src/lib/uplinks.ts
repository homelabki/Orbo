// Which uplinks the UI shows (#199, #217). Pure, no Svelte.
//
// Rule: wan, wan2 and wwan are one "Internet" unless the router runs dual WAN (`isDual`: an mwan3
// policy with several tracked uplinks). Outside dual WAN the UI shows ONE internet item: the uplink
// carrying the traffic, wired or Wi-Fi, never a second dead one next to it. With dual WAN every
// uplink is shown, a member that is down included: that is a real problem.
import type { PortInfo, RouterEvent, UplinkId, WanOverview, WanStatus } from '$api';
import { t } from '$i18n';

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

/**
 * A wired uplink that is down because no cable is plugged into its port, from `ports.list` (#199).
 * False when the ports are unknown or the uplink is not wired.
 */
export function unplugged(u: WanStatus, ports?: PortInfo[]): boolean {
  if (u.up || u.interface === 'wwan' || u.proto === 'modem' || !u.device || !ports) return false;
  const dev = u.device.split('.')[0];
  return ports.find((p) => p.device === dev)?.carrier === false;
}

/**
 * Not used for Internet now: left out of mwan3, or (outside dual WAN) not the one shown while
 * another uplink carries the traffic. Never true for the only uplink.
 */
export function unused(u: WanStatus, ov?: WanOverview): boolean {
  if (u.mwan3 === 'disabled') return true;
  if (!ov || isDual(ov) || ov.uplinks.length < 2) return false;
  return !shownUplinks(ov).some((x) => x.interface === u.interface);
}

export type UplinkTone = 'success' | 'warning' | 'danger' | 'neutral';

/**
 * Badge of one uplink: online, standby, offline, no cable or not in use. An uplink not in use (the
 * setup chose another one, e.g. the Wi-Fi uplink) is neutral, never red: the internet is not down
 * because of it (#199, #217). Pass the overview to apply the single-Internet rule.
 */
export function uplinkState(
  u: WanStatus,
  ports?: PortInfo[],
  ov?: WanOverview,
): { tone: UplinkTone; key: string } {
  const cable = unplugged(u, ports);
  if (unused(u, ov))
    return { tone: 'neutral', key: cable ? 'internet.state.unplugged' : 'internet.state.disabled' };
  if (!u.up || u.mwan3 === 'offline')
    return { tone: 'danger', key: cable ? 'internet.state.unplugged' : 'internet.state.offline' };
  if (u.mwan3 === 'standby') return { tone: 'warning', key: 'internet.state.standby' };
  return { tone: 'success', key: 'internet.state.online' };
}

/* ── events (#217) ───────────────────────────────────────────────────── */

const UPLINK_IDS: readonly string[] = ['wan', 'wan2', 'wwan'];

/** Uplink an interface belongs to: `wan6` and `wan_6` → `wan`, `wwan` → `wwan`; else undefined. */
export function uplinkOf(iface: string | undefined): UplinkId | undefined {
  if (!iface) return undefined;
  const base = iface.replace(/_?6$/, '');
  return UPLINK_IDS.includes(base) ? (base as UplinkId) : undefined;
}

/**
 * Name of an event's interface by use: an uplink's name ("Fiber", "Internet"), also for its IPv6
 * sibling (`wan6` → "Internet (IPv6)"), else the interface as netifd names it.
 */
export function ifaceName(iface: string, ov?: WanOverview): string {
  const id = uplinkOf(iface);
  const u = id ? ov?.uplinks.find((x) => x.interface === id) : undefined;
  const name = u?.name || (id ? t(`internet.uplink.${id}`) : iface);
  return id && iface !== id ? t('events.ipv6Of', { name }) : name;
}

/** Text of an event, with interface names by use ("Fiber went down…"). */
export function eventText(e: RouterEvent, ov?: WanOverview): string {
  const iface = String(e.params.iface ?? '');
  return t(e.key, { ...e.params, ...(iface ? { iface: ifaceName(iface, ov) } : {}) });
}

const DOWN_KEYS = ['events.iface.down', 'events.iface.failed', 'events.wan.offline', 'events.wan.lost'];

/**
 * An uplink "disconnected" event that is noise under the single-Internet rule: outside dual WAN,
 * about an uplink that is not in use now while another one carries the traffic. The router no longer
 * records these (router/lib/orbo/events.uc › quiet); this hides older ones and the demo's.
 */
export function quietEvent(e: RouterEvent, ov?: WanOverview): boolean {
  if (!ov || !DOWN_KEYS.includes(e.key)) return false;
  const id = uplinkOf(String(e.params.iface ?? e.iface ?? ''));
  const u = id && ov.uplinks.find((x) => x.interface === id);
  if (!u || isDual(ov)) return false;
  return unused(u, ov) && activeUplinks(ov).some((x) => x.interface !== id);
}
