// Firewall screen (#49): the UCI ops that safe apply stages for zone edits. Pure, unit-tested.
//
// - Who can reach whom: one `forwarding` section per allowed From → To pair. Allowing a pair re-enables a
//   disabled forwarding when there is one, else adds `orbo_fwd_<from>_<to>` (Orbo's sections are
//   `orbo_`-prefixed, so a user's own are never clobbered). Blocking a pair deletes its exact forwardings;
//   a wildcard (`*`) forwarding is left to LuCI.
// - Zone policies: `input` (access to the router itself) and `forward` (between devices of the zone) on the
//   zone's own section. `output` is not edited here.
// - The merged Internet zone (#293) stands for several fw4 zones: a pair is allowed or blocked for every
//   member pair, a policy is set on every member zone.
import type { ChangeOp } from '$api';
import { enabled, membersOf, opt, sectionsOf, type Configs, type Policy, type Zone } from './model';

const safe = (s: string) => s.replace(/[^A-Za-z0-9_]/g, '_');

/** Ops that make `from` → `to` allowed or blocked, nothing when it already is. */
export function forwardingOps(cfg: Configs, from: string, to: string, allow: boolean): ChangeOp[] {
  const fw = cfg.firewall ?? {};
  const exact = sectionsOf(fw, 'forwarding').filter((s) => opt(s, 'src') === from && opt(s, 'dest') === to);
  const on = exact.filter(enabled);
  if (allow) {
    if (on.length) return [];
    const off = exact[0];
    if (off) return [{ op: 'delete', config: 'firewall', section: off['.name'], options: ['enabled'] }];
    const name = `orbo_fwd_${safe(from)}_${safe(to)}`;
    return [
      fw[name]
        ? { op: 'add', config: 'firewall', type: 'forwarding', values: { src: from, dest: to } }
        : { op: 'add', config: 'firewall', type: 'forwarding', name, values: { src: from, dest: to } },
    ];
  }
  return on.map((s) => ({ op: 'delete', config: 'firewall', section: s['.name'] }));
}

/**
 * `want` maps `"<from>><to>"` (zones of this screen) to allowed; pairs left out are not touched. With
 * `zones`, a merged zone's pair is every member pair.
 */
export function matrixOps(cfg: Configs, want: Record<string, boolean>, zones: Zone[] = []): ChangeOp[] {
  return Object.entries(want).flatMap(([k, allow]) => {
    const [from, to] = k.split('>') as [string, string];
    return membersOf(zones, from).flatMap((f) =>
      membersOf(zones, to)
        .filter((x) => x !== f)
        .flatMap((x) => forwardingOps(cfg, f, x, allow)),
    );
  });
}

export const pairKey = (from: string, to: string) => `${from}>${to}`;

/**
 * Ops that set the zone's router access and in-zone policy, nothing when unchanged. A policy changed from
 * what the zone shows is set on every member zone that differs (merged Internet zone, #293).
 */
export function policyOps(zone: Zone, next: { input: Policy; forward: Policy }): ChangeOp[] {
  return zone.members.flatMap((m): ChangeOp[] => {
    const values: Record<string, string> = {};
    if (next.input !== zone.input && next.input !== m.input) values.input = next.input;
    if (next.forward !== zone.forward && next.forward !== m.forward) values.forward = next.forward;
    return Object.keys(values).length ? [{ op: 'set', config: 'firewall', section: m.section, values }] : [];
  });
}
