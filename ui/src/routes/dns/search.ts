// Search entries for the DNS & filtering screen (see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('dns', 'adblock', { title: 'search.setting.adblock', keywords: 'search.kw.adblock' }),
  setting('dns', 'dns-upstream', { title: 'search.setting.doh', keywords: 'search.kw.doh' }),
  setting('dns', 'dns-allowlist', { title: 'search.setting.allowlist', keywords: 'search.kw.allowlist' }),
  setting('dns', 'dns-query-log', { title: 'search.setting.queryLog', keywords: 'search.kw.queryLog' }),
  setting('dns', 'dns-names', { title: 'search.setting.localNames', keywords: 'search.kw.localNames' }),
  setting('dns', 'dns-local', { title: 'search.setting.localDomain', keywords: 'search.kw.localDomain' }),
];
