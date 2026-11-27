// Search entries for the Apps screen (#78, see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('apps', 'enabled', {
    title: 'search.setting.apps',
    keywords: 'search.kw.apps',
    icon: 'apps',
  }),
];
