// Search entries for the Internet screen (see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('internet', 'failover', { title: 'search.setting.failover', keywords: 'search.kw.failover' }),
];
