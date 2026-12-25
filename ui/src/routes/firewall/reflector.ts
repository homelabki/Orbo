// Casting and printers across networks (#362): what the card shows and the ops safe apply stages. Pure,
// unit-tested. avahi reflects the announcements (router/init.d/orbo-reflector); the UCI is:
//
// - `orbo.mdns` (type `mdns`): `reflect` 1|0 and `list network`, Home (`lan`) always among them;
// - `firewall.orbo_mdns_<zone>`: a rule letting mDNS (UDP 5353) from the zone reach the router, only for
//   zones whose access to the router is not open already;
// - `firewall.orbo_mdns_<zone>_fwd`: a forwarding from Home to the zone, only when the user lets Home
//   connect and nothing allows it yet. Answers come back by connection tracking; nothing ever opens the
//   way from the zone to Home.
// Turning it off deletes every `orbo_mdns_*` section; forwardings made elsewhere are never touched.
// Networks that face the internet are not offered here, and the router refuses them too.
import type { ChangeOp } from '$api';
import { list, Ops } from '../internet/ops';
import { enabled, opt, sectionsOf, type Configs, type Zone } from './model';

const HOME = 'lan';
const OWN = /^orbo_mdns_/;
const safe = (s: string) => s.replace(/[^A-Za-z0-9_]/g, '_');
const ruleName = (z: Zone) => `orbo_mdns_${safe(z.name)}`;
const fwdName = (z: Zone) => `${ruleName(z)}_fwd`;

export interface CastNet {
  /** UCI network, e.g. `iot` or `vlan20`. */
  id: string;
  label: string;
  zone: Zone;
  /** Home may connect to it through a forwarding Orbo's card did not add (or both share a zone). */
  linked: boolean;
}

export interface CastState {
  on: boolean;
  /** Networks besides Home that can be reflected. */
  nets: CastNet[];
  /** The chosen ones; before it was ever set up: Smart home, else the first that is not Guest. */
  picked: string[];
  /** Orbo's own forwarding from Home is there (true before it was ever set up). */
  connect: boolean;
}

const homeZone = (zones: Zone[]) => zones.find((z) => z.networks.includes(HOME));

export function readCast(cfg: Configs, zones: Zone[]): CastState {
  const s = cfg.orbo?.mdns;
  const home = homeZone(zones);
  const fwds = sectionsOf(cfg.firewall, 'forwarding').filter(enabled);
  const nets: CastNet[] = !home
    ? []
    : zones
        .filter((z) => !z.internet)
        .flatMap((z) =>
          z.networks
            .filter((n) => {
              const i = cfg.network?.[n];
              return n !== HOME && opt(i, 'proto') === 'static' && opt(i, 'disabled') !== '1';
            })
            .map((n) => ({
              id: n,
              label: opt(cfg.orbo?.[n], 'name') ?? (z.networks.length === 1 ? z.label : n),
              zone: z,
              linked:
                z === home ||
                fwds.some(
                  (f) =>
                    !OWN.test(f['.name']) &&
                    [home.name, '*'].includes(opt(f, 'src') ?? '') &&
                    [z.name, '*'].includes(opt(f, 'dest') ?? ''),
                ),
            })),
        );
  const saved = list(s, 'network').filter((n) => nets.some((x) => x.id === n));
  const first = nets.find((n) => n.id === 'iot') ?? nets.find((n) => n.zone.role !== 'guest');
  const picked = saved.length ? saved : first ? [first.id] : [];
  const on = opt(s, 'reflect') === '1';
  return { on, nets, picked, connect: !on || fwds.some((f) => OWN.test(f['.name'])) };
}

/** Ops for the wanted state; nothing when it already is. */
export function castOps(
  cfg: Configs,
  zones: Zone[],
  want: { on: boolean; picked: string[]; connect: boolean },
): ChangeOp[] {
  const o = new Ops(cfg);
  const home = homeZone(zones);
  const keep = new Set<string>();
  if (want.on && home) {
    const nets = readCast(cfg, zones).nets.filter((n) => want.picked.includes(n.id));
    if (!nets.length) return [];
    o.ensure('orbo', 'mdns', 'mdns', { reflect: '1', network: [HOME, ...nets.map((n) => n.id)] });
    for (const z of new Set([home, ...nets.map((n) => n.zone)])) {
      if (z.input === 'ACCEPT') continue;
      keep.add(ruleName(z));
      o.ensure('firewall', 'rule', ruleName(z), {
        name: `Allow-${z.name}-mDNS`,
        src: z.name,
        proto: 'udp',
        dest_port: '5353',
        target: 'ACCEPT',
      });
    }
    for (const n of nets) {
      if (!want.connect || n.linked) continue;
      keep.add(fwdName(n.zone));
      o.ensure('firewall', 'forwarding', fwdName(n.zone), { src: home.name, dest: n.zone.name });
    }
  } else {
    o.set('orbo', 'mdns', { reflect: '0' });
  }
  for (const name of Object.keys(cfg.firewall ?? {}))
    if (OWN.test(name) && !keep.has(name)) o.remove('firewall', name);
  return o.ops;
}
