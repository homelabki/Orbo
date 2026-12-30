// Search entries for the Settings screen (see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('settings', 'hostname', { title: 'search.setting.hostname', keywords: 'search.kw.hostname' }),
  setting('settings', 'admin-password', {
    title: 'search.setting.adminPassword',
    keywords: 'search.kw.adminPassword',
    icon: 'user',
  }),
  // accounts (#257)
  setting('settings', 'accounts', {
    title: 'search.setting.accounts',
    keywords: 'search.kw.accounts',
    icon: 'user',
  }),
  // two-step sign-in (#395)
  setting('settings', 'two-step', {
    title: 'search.setting.twostep',
    keywords: 'search.kw.twostep',
    icon: 'user',
  }),
  setting('settings', 'timezone', { title: 'search.setting.timezone', keywords: 'search.kw.timezone' }),
  setting('settings', 'theme', { title: 'search.setting.theme', keywords: 'search.kw.theme', icon: 'moon' }),
  // self-update (#225)
  setting('settings', 'orbo-update', {
    title: 'search.setting.orboUpdate',
    keywords: 'search.kw.orboUpdate',
    icon: 'refresh',
  }),
  // access point updates (#394)
  setting('settings', 'ap-updates', {
    title: 'search.setting.apUpdates',
    keywords: 'search.kw.apUpdates',
    icon: 'refresh',
  }),
];
