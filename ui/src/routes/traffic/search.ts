// Search entries for the Traffic screen (see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('traffic', 'history', {
    title: 'search.setting.trafficHistory',
    keywords: 'search.kw.trafficHistory',
    icon: 'traffic',
  }),
];
