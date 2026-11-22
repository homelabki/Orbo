// Search entries for the Clients screen: every device the router knows (see src/lib/search/registry.ts).
import { backend } from '$api';
import { t } from '$i18n';
import type { SearchEntry, SearchModule } from '$lib/search/registry';

export const provider: SearchModule['provider'] = async () => {
  const [leases, hints] = await Promise.all([backend.hosts.leases(), backend.hosts.hints()]);
  const byMac = new Map<string, { name?: string; ip?: string }>();
  if (leases.ok) {
    for (const l of leases.data.dhcp_leases) {
      byMac.set(l.macaddr.toUpperCase(), { name: l.hostname, ip: l.ipaddr });
    }
  }
  if (hints.ok) {
    for (const [mac, h] of Object.entries(hints.data)) {
      const k = mac.toUpperCase();
      const known = byMac.get(k);
      byMac.set(k, { name: known?.name ?? h.name, ip: known?.ip ?? h.ipaddrs?.[0] });
    }
  }
  return [...byMac].map(([mac, c]): SearchEntry => ({
    id: `client.${mac}`,
    group: 'clients',
    title: c.name || t('search.client.unnamed'),
    subtitle: [c.ip, mac].filter(Boolean).join(' · '),
    icon: 'clients',
    route: '/clients',
    field: `client-${mac.toLowerCase()}`,
  }));
};
