// Search entries for the Routers screen (fleet, #79; see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('fleet', 'fleet-share', {
    title: 'search.setting.fleetShare',
    keywords: 'search.kw.fleetShare',
    icon: 'routers',
  }),
];
