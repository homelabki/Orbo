// Search entries for the USB & sharing screen (storage, #77; see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('storage', 'smb', {
    title: 'search.setting.storageShare',
    keywords: 'search.kw.storageShare',
    icon: 'storage',
  }),
];
