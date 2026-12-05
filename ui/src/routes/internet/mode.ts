// router mode (#290): which mode the router runs in, and how to get to another one. Pure, no Svelte.
//
//   router     internet from a cable (an Internet port); Orbo routes: its own network, DHCP, firewall
//   repeater   internet from a Wi-Fi network only (#182); Orbo still routes, every Ethernet port is LAN
//   bridge     the Wi-Fi uplink relayed to the LAN ports with relayd (#232): devices are on the box's network
//   satellite  extends a main Orbo router's Wi-Fi (#250), set up in the wizard
import { hasWired, isBridge, isRepeater, opt, type Configs } from './ops';

export type RouterMode = 'router' | 'repeater' | 'bridge' | 'satellite';

export const MODES: RouterMode[] = ['router', 'repeater', 'bridge', 'satellite'];

export function modeOf(cfg: Configs): RouterMode {
  if (opt(cfg.orbo?.mesh, 'role') === 'satellite') return 'satellite';
  if (isBridge(cfg)) return 'bridge';
  if (isRepeater(cfg)) return 'repeater';
  return 'router';
}

/**
 * How to switch from the current mode to `to`, through the existing flows:
 *   none       already there
 *   wwan       join a Wi-Fi network as the only uplink (repeater), then bridge mode when `use` is bridge
 *   bridgeOn   bridge mode on (the router already is a repeater); relayd is installed on the way
 *   bridgeOff  bridge mode off: back to routing over the Wi-Fi uplink
 *   ports      set an Internet port on the LAN screen (a cable uplink)
 *   wizard     the setup wizard's Internet step (satellite on or off)
 *   blocked    not offered: `reason` says why
 */
export type ModeStep =
  | { kind: 'none' }
  | { kind: 'wwan'; use: 'repeater' | 'bridge' }
  | { kind: 'bridgeOn' }
  | { kind: 'bridgeOff' }
  | { kind: 'ports' }
  | { kind: 'wizard'; satellite: boolean }
  | { kind: 'blocked'; reason: 'main' };

export function modeStep(cfg: Configs, to: RouterMode): ModeStep {
  const from = modeOf(cfg);
  if (from === to) return { kind: 'none' };
  if (to === 'satellite')
    return opt(cfg.orbo?.mesh, 'role') === 'main'
      ? { kind: 'blocked', reason: 'main' }
      : { kind: 'wizard', satellite: true };
  if (from === 'satellite') return { kind: 'wizard', satellite: false };
  // Out of bridge mode, the router routes over its Wi-Fi uplink again (a cable then needs an Internet port).
  if (from === 'bridge') return { kind: 'bridgeOff' };
  if (to === 'router') return { kind: 'ports' };
  if (to === 'repeater') return { kind: 'wwan', use: 'repeater' };
  // to bridge: a repeater switches at once; a wired router joins a Wi-Fi first (it becomes a repeater).
  return from === 'repeater' && !hasWired(cfg) ? { kind: 'bridgeOn' } : { kind: 'wwan', use: 'bridge' };
}
