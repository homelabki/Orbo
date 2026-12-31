// Search entries for the Firewall screen: settings and the named rules (see src/lib/search/registry.ts).
import { backend } from '$api';
import { t } from '$i18n';
import { keywords, setting, where } from '$lib/search/content';
import type { SearchEntry, SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('firewall', 'port-forwards', {
    title: 'search.setting.portForwards',
    keywords: 'search.kw.portForwards',
  }),
  setting('firewall', 'casting', { title: 'search.setting.casting', keywords: 'search.kw.casting' }),
  setting('firewall', 'banip', { title: 'search.setting.banip', keywords: 'search.kw.banip' }), // banip (#364)
  setting('firewall', 'firewall-reach', { title: 'search.setting.zones', keywords: 'search.kw.zones' }),
  setting('firewall', 'firewall-zones', {
    title: 'search.setting.zonePolicy',
    keywords: 'search.kw.zonePolicy',
  }),
  setting('firewall', 'firewall-rules', { title: 'search.setting.rules', keywords: 'search.kw.rule' }),
  {
    id: 'action.firewall.addForward',
    group: 'actions',
    title: t('search.action.addForward'),
    subtitle: where('firewall'),
    keywords: keywords('search.kw.portForwards'),
    icon: 'plus',
    route: '/firewall',
    field: 'port-forwards',
  },
];

const ZONE: Record<string, string> = {
  lan: 'setup.ports.net.lan',
  wan: 'setup.ports.net.wan',
  guest: 'setup.ports.net.guest',
  iot: 'setup.ports.net.iot',
  orbo_tv: 'setup.ports.net.tv', // TV box port (#425)
  orbo_tvwan: 'firewall.zone.tvwan',
};

export const provider: SearchModule['provider'] = async () => {
  const r = await backend.uci.get('firewall');
  if (!r.ok) return [];
  const out: SearchEntry[] = [];
  for (const s of Object.values(r.data)) {
    const type = s['.type'];
    const name = s.name;
    if (type === 'zone' && typeof name === 'string') {
      const label = ZONE[name] ? t(ZONE[name]) : name;
      out.push({
        id: `zone.${s['.name']}`,
        group: 'rules',
        title: t('search.firewall.zone', { name: label }),
        subtitle: where('firewall'),
        keywords: [name, ...keywords('search.kw.zones')],
        icon: 'firewall',
        hint: t('search.rule.zone'),
        route: '/firewall',
        field: `zone-${name}`,
      });
      continue;
    }
    if ((type !== 'rule' && type !== 'redirect') || typeof name !== 'string') continue;
    const target = String(s.target ?? '').toUpperCase();
    out.push({
      id: `rule.${s['.name']}`,
      group: 'rules',
      title: name,
      subtitle: where('firewall'),
      keywords: keywords(type === 'redirect' ? 'search.kw.portForwards' : 'search.kw.rule'),
      icon: 'firewall',
      hint:
        type === 'redirect'
          ? t('search.rule.forward')
          : target === 'ACCEPT'
            ? t('search.rule.allow')
            : t('search.rule.block'),
      route: '/firewall',
      field: `rule-${s['.name']}`,
    });
  }
  return out;
};
