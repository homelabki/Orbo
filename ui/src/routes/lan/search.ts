// Search entries for the LAN & VLANs screen (see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('lan', 'ports', { title: 'search.setting.ports', keywords: 'search.kw.ports' }),
  setting('lan', 'dhcp', { title: 'search.setting.dhcp', keywords: 'search.kw.dhcp' }),
];
