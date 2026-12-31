// Search entries for the Logs screen (see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  // change history (#399)
  {
    ...setting('logs', 'changes', { title: 'search.setting.history', keywords: 'search.kw.history' }),
    route: '/logs?view=changes',
  },
];
