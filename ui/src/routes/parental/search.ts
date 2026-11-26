// Search entries for the Parental controls screen (#57): its settings and every group.
import { backend } from '$api';
import { t } from '$i18n';
import { keywords, setting, where } from '$lib/search/content';
import type { SearchEntry, SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('parental', 'parental-schedule', {
    title: 'parental.search.schedule',
    keywords: 'parental.search.kw.schedule',
  }),
  setting('parental', 'parental-devices', {
    title: 'parental.search.devices',
    keywords: 'parental.search.kw.devices',
  }),
];

export const provider: SearchModule['provider'] = async () => {
  const r = await backend.uci.get('orbo_parental');
  if (!r.ok) return [];
  const out: SearchEntry[] = [];
  for (const s of Object.values(r.data)) {
    if (s['.type'] !== 'group') continue;
    const name = typeof s.name === 'string' && s.name ? s.name : s['.name'];
    out.push({
      id: `parental.group.${s['.name']}`,
      group: 'settings',
      title: t('parental.search.group', { name }),
      subtitle: where('parental'),
      keywords: keywords('search.kw.page.parental'),
      icon: 'parental',
      hint: t('search.hint.setting'),
      route: '/parental',
      field: `group-${s['.name']}`,
    });
  }
  return out;
};
