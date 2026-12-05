// Quick toggles of the dashboard (#36): which big switches it shows (up to MAX_QUICK), in order. Chosen
// from the dashboard's "Customize" side sheet only (#287), kept on the router in `orbo.main.quick`
// (#204) so every browser shows the same ones. `pause:<group id>` pauses one parental group;
// `vpn-client:<id>` turns one imported VPN client on or off (#307).
import { backend, type Result, type UciValue } from '$api';

export type QuickId =
  | 'guest-wifi'
  | 'adblock'
  | 'vpn-server'
  | `pause:${string}`
  // more quick toggles (#307)
  | 'main-wifi'
  | 'tailscale'
  | 'upnp'
  | `vpn-client:${string}`;

/** Two rows of four on a wide screen (#307; the router's QUICK_MAX). */
export const MAX_QUICK = 8;
/** The design's four: Guest Wi-Fi, Pause kids, Ad blocking, VPN server. `pause:*` takes the first group. */
export const DEFAULT_QUICK: QuickId[] = ['guest-wifi', 'pause:*', 'adblock', 'vpn-server'];
/** Where this browser kept its choice before #204; moved to the router once, then removed. */
const LEGACY_KEY = 'orbo.dashboard.quick';
/** Ids Settings used to write to `orbo.main.quick` before #204. */
const LEGACY: Record<string, QuickId> = { 'pause-kids': 'pause:*', 'ad-blocking': 'adblock' };

const valid = (s: unknown): s is QuickId =>
  typeof s === 'string' &&
  /^(guest-wifi|adblock|vpn-server|main-wifi|tailscale|upnp|pause:([A-Za-z0-9_]+|\*)|vpn-client:[A-Za-z0-9_]+)$/.test(
    s,
  );

/** Known ids in order, old Settings ids translated, unknown ones (and the router's `none`) dropped. */
export function normalize(list: readonly unknown[]): QuickId[] {
  const ids = list.map((x) => (typeof x === 'string' ? (LEGACY[x] ?? x) : x)).filter(valid);
  return ids.filter((x, i) => ids.indexOf(x) === i).slice(0, MAX_QUICK);
}

/** `orbo.main.quick` → ids, or null when nothing was ever chosen (no option: the defaults). */
export function quickOf(v: UciValue | boolean | number | undefined): QuickId[] | null {
  const list = Array.isArray(v) ? v : typeof v === 'string' ? [v] : null;
  return list ? normalize(list) : null;
}

function legacyLocal(): QuickId[] | null {
  try {
    const v = JSON.parse(localStorage.getItem(LEGACY_KEY) ?? 'null') as unknown;
    return Array.isArray(v) ? normalize(v) : null;
  } catch {
    return null;
  }
}

function dropLegacyLocal(): void {
  try {
    localStorage.removeItem(LEGACY_KEY);
  } catch {
    // ignore
  }
}

class QuickStore {
  ids = $state<QuickId[]>([...DEFAULT_QUICK]);
  /** The router's choice has been read (or could not be: then this browser's or the defaults). */
  loaded = $state(false);
  #loading: Promise<void> | null = null;

  /** Read `orbo.main.quick` once per page load; a choice only this browser had is moved to the router. */
  load(): Promise<void> {
    this.#loading ??= this.#read();
    return this.#loading;
  }

  async #read(): Promise<void> {
    const r = await backend.uci.get('orbo');
    if (!r.ok && r.error.kind !== 'not-found') {
      this.ids = legacyLocal() ?? [...DEFAULT_QUICK];
      this.loaded = true;
      this.#loading = null; // read again next time
      return;
    }
    const saved = quickOf(r.ok ? r.data.main?.quick : undefined);
    const local = legacyLocal();
    if (saved) {
      this.ids = saved;
      if (local) dropLegacyLocal();
    } else if (local) {
      this.ids = local;
      if ((await backend.maintenance.setQuick(local)).ok) dropLegacyLocal();
    } else {
      this.ids = [...DEFAULT_QUICK];
    }
    this.loaded = true;
  }

  /** Saves in the order they were made (#307: quick arrow-key moves while one is still saving). */
  #saving: Promise<unknown> = Promise.resolve();

  /** Save a new choice on the router; shown right away, put back if the router refuses it. */
  async set(ids: QuickId[]): Promise<Result<{ quick: string[] }>> {
    const before = this.ids;
    const next = normalize(ids);
    this.ids = next;
    const run = this.#saving.then(() => backend.maintenance.setQuick(next));
    this.#saving = run;
    const r = await run;
    if (!r.ok && this.ids === next) this.ids = before;
    return r;
  }

  reset(): Promise<Result<{ quick: string[] }>> {
    return this.set([...DEFAULT_QUICK]);
  }

  /** Forget what was read (tests, and the demo's reset). */
  forget(): void {
    this.ids = [...DEFAULT_QUICK];
    this.loaded = false;
    this.#loading = null;
  }
}

export const quick = new QuickStore();
