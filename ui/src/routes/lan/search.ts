// Search entries for the LAN & VLANs screen (see src/lib/search/registry.ts).
import { backend } from '$api';
import { t } from '$i18n';
import { keywords, setting, where } from '$lib/search/content';
import type { SearchEntry, SearchModule } from '$lib/search/registry';
import { netTitle } from './format';
import { readNetworks } from './model';

export const entries: SearchModule['entries'] = () => [
  setting('lan', 'ports', { title: 'search.setting.ports', keywords: 'search.kw.ports' }),
  setting('lan', 'cables', { title: 'search.setting.cables', keywords: 'search.kw.cables' }), // cable health (#393)
  setting('lan', 'dhcp', { title: 'search.setting.dhcp', keywords: 'search.kw.dhcp' }),
  setting('lan', 'dhcp', { title: 'search.setting.lanAddress', keywords: 'search.kw.lanAddress' }),
  setting('lan', 'dhcp', { title: 'search.setting.localDomain', keywords: 'search.kw.localDomain' }),
  setting('lan', 'leases', { title: 'search.setting.leases', keywords: 'search.kw.leases' }),
  setting('lan', 'vlans', { title: 'search.setting.vlans', keywords: 'search.kw.vlans' }),
  {
    id: 'action.lan.addLease',
    group: 'actions',
    title: t('search.action.addLease'),
    subtitle: where('lan'),
    keywords: keywords('search.kw.leases'),
    icon: 'plus',
    route: '/lan',
    field: 'leases',
  },
  {
    id: 'action.lan.addVlan',
    group: 'actions',
    title: t('search.action.addVlan'),
    subtitle: where('lan'),
    keywords: keywords('search.kw.vlans'),
    icon: 'plus',
    route: '/lan',
    field: 'vlans',
  },
];

/** Each local network (Home, Guests, Smart home, VLANs) with its address; "guest" finds the Guest port role. */
export const provider: SearchModule['provider'] = async () => {
  const [net, dhcp, poe] = await Promise.all([
    backend.uci.get('network'),
    backend.uci.get('dhcp'),
    backend.poe.status(),
  ]);
  // PoE (#402): only on a device that has it.
  const power =
    poe.ok && poe.data.available
      ? [setting('lan', 'ports', { title: 'search.setting.poe', keywords: 'search.kw.poe' })]
      : [];
  if (!net.ok) return power;
  const cfg = { network: net.data, ...(dhcp.ok ? { dhcp: dhcp.data } : {}) };
  const nets = readNetworks(cfg).map((n): SearchEntry => ({
    id: `lan.network.${n.id}`,
    group: 'settings',
    title: t('search.lan.network', { name: netTitle(n) }),
    subtitle: `${where('lan')} · ${n.address}/${n.mask}${n.vlan && n.vlan > 1 ? ` · VLAN ${n.vlan}` : ''}`,
    keywords: [n.id, ...keywords(`search.kw.lan.${n.id}`), ...keywords('search.kw.lanNetwork')],
    icon: n.id === 'guest' ? 'guest' : n.id === 'iot' ? 'smart-home' : 'lan',
    hint: t('search.hint.setting'),
    route: `/lan?network=${n.id}`,
    field: `network-${n.id}`,
  }));
  return [...power, ...nets];
};
