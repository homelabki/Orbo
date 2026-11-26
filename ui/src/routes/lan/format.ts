// Plain-language labels of the LAN & VLANs screen.
import { t } from '$i18n';
import type { Network } from './model';

/** "Home", "Guests", "Smart home", or the VLAN's own name ("Cameras"), else "VLAN 50". */
export function netTitle(n: Pick<Network, 'id' | 'name' | 'vlan'>): string {
  if (['lan', 'guest', 'iot'].includes(n.id)) return t(`setup.ports.net.${n.id}`);
  return n.name || (n.vlan ? t('lan.vlan.unnamed', { vlan: n.vlan }) : n.id);
}

/** "12 h", "7 days", "45 min"; anything else as written. */
export function leaseLabel(v: string): string {
  const m = /^(\d+)([mhdw]?)$/.exec(v);
  if (!m) return v === 'infinite' ? t('lan.lease.infinite') : v;
  const n = +m[1]!;
  const unit = m[2] || 's';
  if (unit === 'd' && n % 7 === 0 && n >= 7) return tn('lan.lease.w', n / 7);
  return tn(`lan.lease.${unit}`, n);
}

/** "DHCP .100–.250 · 12 h leases", "VLAN 40 · DHCP .100–.149", "Fixed addresses only". */
export function howText(n: Network): string {
  const parts: string[] = [];
  if (n.vlan && n.vlan > 1) parts.push(t('lan.vlan.n', { vlan: n.vlan }));
  if (n.dhcp) {
    const tail = (ip: string) => ip.slice(ip.lastIndexOf('.'));
    const same = n.start.slice(0, n.start.lastIndexOf('.')) === n.end.slice(0, n.end.lastIndexOf('.'));
    parts.push(
      t('lan.how.dhcp', {
        start: same ? tail(n.start) : n.start,
        end: same ? tail(n.end) : n.end,
        lease: leaseLabel(n.leasetime),
      }),
    );
  } else parts.push(t('lan.how.noDhcp'));
  return parts.join(' · ');
}

/** `key` with `{count}`, or `key.one` when the count is 1 and that key exists. */
export function tn(key: string, count: number, params: Record<string, string | number> = {}): string {
  const one = `${key}.one`;
  return count === 1 && t(one) !== one ? t(one, { count, ...params }) : t(key, { count, ...params });
}
