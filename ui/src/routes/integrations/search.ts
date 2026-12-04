// Search entries for Settings › Integrations (#258, see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('integrations', 'home-assistant', {
    title: 'search.setting.homeAssistant',
    keywords: 'search.kw.homeAssistant',
    icon: 'home',
  }),
];
