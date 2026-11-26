// Quick toggles of the dashboard (#36): which four big switches it shows, in order. Chosen in Settings
// (and from the dashboard's "Customize"), kept in this browser. `pause:<group id>` pauses one parental group.
export type QuickId = 'guest-wifi' | 'adblock' | 'vpn-server' | `pause:${string}`;

export const MAX_QUICK = 4;
/** The design's four: Guest Wi-Fi, Pause kids, Ad blocking, VPN server. `pause:*` takes the first group. */
export const DEFAULT_QUICK: QuickId[] = ['guest-wifi', 'pause:*', 'adblock', 'vpn-server'];
const KEY = 'orbo.dashboard.quick';

const valid = (s: unknown): s is QuickId =>
  typeof s === 'string' &&
  (s === 'guest-wifi' || s === 'adblock' || s === 'vpn-server' || /^pause:([A-Za-z0-9_]+|\*)$/.test(s));

function read(): QuickId[] {
  try {
    const v = JSON.parse(localStorage.getItem(KEY) ?? 'null') as unknown;
    if (Array.isArray(v)) return [...new Set(v.filter(valid))].slice(0, MAX_QUICK);
  } catch {
    // unavailable or broken: defaults
  }
  return [...DEFAULT_QUICK];
}

class QuickStore {
  ids = $state<QuickId[]>(read());

  set(ids: QuickId[]): void {
    this.ids = [...new Set(ids.filter(valid))].slice(0, MAX_QUICK);
    try {
      localStorage.setItem(KEY, JSON.stringify(this.ids));
    } catch {
      // not remembered
    }
  }

  reset(): void {
    this.ids = [...DEFAULT_QUICK];
    try {
      localStorage.removeItem(KEY);
    } catch {
      // ignore
    }
  }
}

export const quick = new QuickStore();
