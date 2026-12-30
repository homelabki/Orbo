// Search entries for the Maintenance screen (see src/lib/search/registry.ts).
import { backend } from '$api';
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('maintenance', 'backup', {
    title: 'search.setting.backup',
    keywords: 'search.kw.backup',
    icon: 'backup',
  }),
  setting('maintenance', 'firmware', { title: 'search.setting.firmware', keywords: 'search.kw.firmware' }),
  setting('maintenance', 'factory-reset', { title: 'search.setting.reset', keywords: 'search.kw.reset' }),
];

/** lights (#400): only on a device with LEDs. */
export const provider: SearchModule['provider'] = async () => {
  const r = await backend.leds.status();
  return r.ok && r.data.count
    ? [setting('maintenance', 'lights', { title: 'search.setting.leds', keywords: 'search.kw.leds' })]
    : [];
};
