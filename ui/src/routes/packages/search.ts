// Search entries for the Packages screen (see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('packages', 'updates', {
    title: 'search.setting.pkgUpdates',
    keywords: 'search.kw.pkgUpdates',
    icon: 'packages',
  }),
];
