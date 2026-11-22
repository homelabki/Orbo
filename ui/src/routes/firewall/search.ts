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
];

export const provider: SearchModule['provider'] = async () => {
  const r = await backend.uci.get('firewall');
  if (!r.ok) return [];
  const out: SearchEntry[] = [];
  for (const s of Object.values(r.data)) {
    const type = s['.type'];
    const name = s.name;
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
