// Search entries for the Tailscale screen (#209, see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('tailscale', 'enabled', {
    title: 'search.setting.tailscale',
    keywords: 'search.kw.tailscale',
    icon: 'mesh',
  }),
];
