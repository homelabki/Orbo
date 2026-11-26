// fleet (#79): the Routers screen's logic, without Svelte: what each other router's last answer
// means, the sessions this tab keeps (sessionStorage, never the password, never on the router), and
// the "This router" summary.
import type {
  ApiError,
  ChangeOp,
  Client,
  FleetOverview,
  FleetRouter,
  Result,
  SystemInfo,
  BoardInfo,
  UciConfig,
  WanOverview,
} from '$api';
import { internetUp, memberUrl, parseAddress } from '$api/fleet';
import { t, type MessageKey } from '$i18n';

/** How often the screen asks each router again while it is visible, ms. */
export const REFRESH_MS = 30_000;
export const STORE_KEY = 'orbo.fleet';

export type MemberState = 'checking' | 'signed-out' | 'signed-in' | 'unreachable' | 'certificate';

export interface MemberView {
  state: MemberState;
  overview?: FleetOverview;
  /** Last answer of any kind (ms), for "Last seen". */
  seen?: number;
}

/** What this tab remembers per router address: its session there and when it last answered. */
export type Store = Record<string, { session?: string; seen?: number }>;

type StorageLike = Pick<Storage, 'getItem' | 'setItem'>;

function storage(): StorageLike | null {
  try {
    return typeof sessionStorage === 'undefined' ? null : sessionStorage;
  } catch {
    return null;
  }
}

export function loadStore(s: StorageLike | null = storage()): Store {
  try {
    const v = JSON.parse(s?.getItem(STORE_KEY) ?? 'null') as unknown;
    return v && typeof v === 'object' && !Array.isArray(v) ? (v as Store) : {};
  } catch {
    return {};
  }
}

export function saveStore(store: Store, s: StorageLike | null = storage()): void {
  try {
    s?.setItem(STORE_KEY, JSON.stringify(store));
  } catch {
    /* private mode: sessions live in memory only */
  }
}

/** A network failure over HTTPS is most often the other router's self-signed certificate. */
export function unreachableState(protocol: string): MemberState {
  return protocol === 'https:' ? 'certificate' : 'unreachable';
}

/**
 * The state after an `overview` call (with the stored session, or none). Any answer from the router,
 * even "sign in first", proves it is reachable; only network errors and timeouts mean it is not.
 */
export function classify(
  r: Result<FleetOverview>,
  protocol: string,
  now: number,
  prev?: MemberView,
): MemberView {
  if (r.ok) return { state: 'signed-in', overview: r.data, seen: now };
  const k = r.error.kind;
  if (k === 'network' || k === 'timeout')
    return { state: unreachableState(protocol), ...(prev?.seen ? { seen: prev.seen } : {}) };
  return { state: 'signed-out', seen: now };
}

/** True when the session is gone and should be forgotten. */
export const sessionLost = (r: Result<unknown>) =>
  !r.ok && (r.error.kind === 'session-expired' || r.error.kind === 'permission-denied');

export const BADGE: Record<
  MemberState,
  { tone: 'neutral' | 'success' | 'warning' | 'danger' | 'info'; key: MessageKey }
> = {
  checking: { tone: 'neutral', key: 'fleet.state.checking' },
  'signed-out': { tone: 'info', key: 'fleet.state.signedOut' },
  'signed-in': { tone: 'success', key: 'fleet.state.signedIn' },
  unreachable: { tone: 'danger', key: 'fleet.state.unreachable' },
  certificate: { tone: 'warning', key: 'fleet.state.certificate' },
};

/** The router's name as the list shows it: the user's name, else its host name, else the address. */
export function displayName(r: Pick<FleetRouter, 'name' | 'address'>, ov?: FleetOverview): string {
  return r.name || ov?.hostname || r.address;
}

/** Memory in use, percent (what is not available). */
export function memoryPct(m: FleetOverview['memory']): number {
  return m.total > 0 ? Math.round((100 * Math.max(0, m.total - m.available)) / m.total) : 0;
}

/** "just now", "5 min ago", "3 h ago", "2 d ago". */
export function ago(ms: number, now: number): string {
  const s = Math.max(0, Math.floor((now - ms) / 1000));
  if (s < 60) return t('fleet.ago.now');
  if (s < 3600) return t('fleet.ago.m', { n: Math.floor(s / 60) });
  if (s < 86400) return t('fleet.ago.h', { n: Math.floor(s / 3600) });
  return t('fleet.ago.d', { n: Math.floor(s / 86400) });
}

/** "This router", from the same calls the dashboard makes. */
export function selfOverview(
  board: BoardInfo,
  info: SystemInfo,
  clients?: Client[],
  wan?: WanOverview,
): FleetOverview {
  const m = info.memory;
  return {
    hostname: board.hostname,
    model: board.model,
    version: board.release?.version ?? '',
    uptime: info.uptime,
    memory: { total: m.total, available: m.available ?? m.free + (m.buffered ?? 0) + (m.cached ?? 0) },
    ...(clients ? { clients: clients.filter((c) => c.online).length } : {}),
    ...(wan ? { internet: internetUp(wan) } : {}),
  };
}

/** The add dialog's error for an address (same rules as `orbo.fleet add`), or null. */
export function addressError(v: string, list: FleetRouter[]): string | null {
  const a = parseAddress(v);
  if ('error' in a) return t(a.error === 'required' ? 'fleet.add.required' : 'fleet.add.badAddress');
  if (list.some((r) => r.address === a.address)) return t('fleet.add.exists');
  return null;
}

/** What a failed list call means, in the add or rename dialog. */
export function fieldError(e: ApiError): string {
  const f = e.fields?.address ?? e.fields?.name;
  if (f === 'exists') return t('fleet.add.exists');
  if (f === 'too-many') return t('fleet.add.tooMany');
  if (f === 'too-long') return t('fleet.add.tooLong');
  if (f === 'bad-value' || f === 'required')
    return t(e.fields?.address ? 'fleet.add.badAddress' : 'fleet.add.badName');
  return e.message;
}

/** URL of the other router's own UI (new tab), in this page's scheme. */
export const openUrl = (address: string, protocol: string) => `${memberUrl(address, protocol)}/`;

/** "Let another Orbo router show this one": `orbo.main.fleet_cors`, staged through safe apply. */
export const shareOn = (orbo: UciConfig | undefined) => String(orbo?.main?.fleet_cors ?? '0') === '1';
export const shareOps = (on: boolean): ChangeOp[] => [
  { op: 'set', config: 'orbo', section: 'main', values: { fleet_cors: on ? '1' : '0' } },
];
