// Search entries for the Notifications screen (#253, see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('notifications', 'quiet-hours', {
    title: 'search.setting.notifyQuiet',
    keywords: 'search.kw.notifyQuiet',
    icon: 'bell',
  }),
];
