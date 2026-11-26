// DMZ (#51): every connection from the internet that no port forward takes goes to one device. Pure,
// unit-tested.
//
// LuCI-compatible: a fw4 `redirect` from an internet zone with target DNAT, `proto all` and no external
// port (`src_dport`), as in OpenWrt's firewall guide. Orbo's own is `orbo_dmz`; one made in LuCI is
// edited in place (only `dest_ip`, `dest`, `enabled`). Off keeps the section with `enabled '0'`, so the
// device is remembered. fw4 applies redirects in section order: the DMZ goes after the port forwards
// (a new one is added at the end, and a port forward added while a DMZ exists is ordered before it).
import type { ChangeOp, UciValue } from '$api';
import { portList, protosOf, zoneOfIp } from './forwards';
import { BUILTIN, enabled, opt, sectionsOf, type Configs, type Zone } from './model';

export const DMZ_SECTION = 'orbo_dmz';

export interface Dmz {
  section: string;
  enabled: boolean;
  destIp: string;
  src: string;
}

const isDnat = (s: Record<string, unknown>) =>
  (typeof s.target === 'string' ? s.target : 'DNAT').toUpperCase() === 'DNAT';

/** The DMZ redirect: Orbo's `orbo_dmz`, else the first from an internet zone without an external port. */
export function readDmz(cfg: Configs, zones: Zone[]): Dmz | null {
  const internet = new Set(zones.filter((z) => z.internet).map((z) => z.name));
  const all = sectionsOf(cfg.firewall, 'redirect').filter(
    (s) => isDnat(s) && internet.has(opt(s, 'src') ?? '') && !opt(s, 'src_dport') && !!opt(s, 'dest_ip'),
  );
  const s = all.find((x) => x['.name'] === DMZ_SECTION) ?? all[0];
  if (!s) return null;
  return { section: s['.name'], enabled: enabled(s), destIp: opt(s, 'dest_ip')!, src: opt(s, 'src')! };
}

/** Ops that make the DMZ on (to `ip`) or off; nothing when it already is. */
export function dmzOps(
  cfg: Configs,
  zones: Zone[],
  cur: Dmz | null,
  want: { on: boolean; ip: string },
): ChangeOp[] {
  const ip = want.ip.trim();
  if (!cur) {
    if (!want.on || !ip) return [];
    return [
      {
        op: 'add',
        config: 'firewall',
        type: 'redirect',
        name: DMZ_SECTION,
        values: {
          name: 'DMZ',
          src: 'wan',
          proto: 'all',
          dest: zoneOfIp(zones, ip)?.name ?? 'lan',
          dest_ip: ip,
          target: 'DNAT',
        },
      },
    ];
  }
  if (!want.on)
    return cur.enabled
      ? [{ op: 'set', config: 'firewall', section: cur.section, values: { enabled: '0' } }]
      : [];
  const ops: ChangeOp[] = [];
  const values: Record<string, UciValue> = {};
  if (ip && ip !== cur.destIp) {
    values.dest_ip = ip;
    const s = cfg.firewall?.[cur.section];
    const zone = zoneOfIp(zones, ip)?.name;
    if (zone && opt(s, 'dest') !== undefined && opt(s, 'dest') !== zone) values.dest = zone;
  }
  if (Object.keys(values).length) ops.push({ op: 'set', config: 'firewall', section: cur.section, values });
  if (!cur.enabled)
    ops.push({ op: 'delete', config: 'firewall', section: cur.section, options: ['enabled'] });
  return ops;
}

/**
 * Ports the router itself answers from the internet (enabled ACCEPT rules from `src` with a port and
 * no `dest`, e.g. the VPN server): an IPv4 DMZ takes those too, so the card names them. IPv6-only rules
 * and OpenWrt's built-in ones (DHCP renew answers are replies, which a DMZ never takes) are left out.
 */
export function dmzTakes(cfg: Configs, src = 'wan'): string[] {
  return sectionsOf(cfg.firewall, 'rule')
    .filter(
      (s) =>
        enabled(s) &&
        opt(s, 'src') === src &&
        opt(s, 'family') !== 'ipv6' &&
        !BUILTIN.has(opt(s, 'name') ?? '') &&
        !opt(s, 'dest') &&
        (opt(s, 'target') ?? 'DROP').toUpperCase() === 'ACCEPT' &&
        portList(opt(s, 'dest_port')).length > 0 &&
        protosOf(s).some((p) => p === 'tcp' || p === 'udp'),
    )
    .map((s) => opt(s, 'name') ?? s['.name']);
}

/**
 * The `order` op that keeps a new port forward `name` before the DMZ, so the forward still works: every
 * port-forward redirect in its current order, then the new one (rpcd's `order` puts the listed
 * sections first, the DMZ and everything else follow). Null when there is no DMZ.
 */
export function orderBeforeDmz(
  cfg: Configs,
  zones: Zone[],
  forwards: string[],
  name: string,
): ChangeOp | null {
  if (!readDmz(cfg, zones)) return null;
  return { op: 'order', config: 'firewall', sections: [...forwards, name] };
}
