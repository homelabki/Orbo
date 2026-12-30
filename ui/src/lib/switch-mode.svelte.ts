// switch mode (#401): whether this device is a switch, and the screens that make no sense on one. A switch does
// not route: no internet, firewall, VPN, DNS or traffic of its own, and usually no radio. Its screens stay
// reachable by address; the navigation and the search leave them out.
import { backend } from '$api';

const ROUTER_ONLY = new Set([
  'internet',
  'firewall',
  'exposure',
  'vpn',
  'tailscale',
  'dns',
  'parental',
  'traffic',
  'qos',
  'apps',
]);

const state = $state({ on: false, radios: true });

/** Read the role again; a failed call changes nothing. */
export async function loadSwitchMode(): Promise<void> {
  const r = await backend.uci.get('orbo');
  if (!r.ok) return;
  const on = r.data.mesh?.role === 'switch';
  if (on) {
    const w = await backend.uci.get('wireless');
    state.radios = w.ok && Object.values(w.data).some((s) => s['.type'] === 'wifi-device');
  }
  state.on = on;
}

export const switchMode = {
  get on(): boolean {
    return state.on;
  },
  /** The screen `#/<id>` is left out of the navigation and the search. */
  hides: (id: string): boolean => state.on && (ROUTER_ONLY.has(id) || (id === 'wifi' && !state.radios)),
};
