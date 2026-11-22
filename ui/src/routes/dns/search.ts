// Search entries for the DNS & filtering screen (see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('dns', 'adblock', { title: 'search.setting.adblock', keywords: 'search.kw.adblock' }),
];
