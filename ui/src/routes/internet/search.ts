// Search entries for the Internet screen (see src/lib/search/registry.ts).
import { t } from '$i18n';
import { keywords, setting, where } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('internet', 'failover', { title: 'search.setting.failover', keywords: 'search.kw.failover' }),
  setting('internet', 'uplink', { title: 'search.setting.uplink', keywords: 'search.kw.uplink' }),
  setting('internet', 'ddns', { title: 'search.setting.ddns', keywords: 'search.kw.ddns' }),
  setting('internet', 'ipv6', { title: 'search.setting.ipv6', keywords: 'search.kw.ipv6' }),
  // router mode (#290)
  setting('internet', 'mode', { title: 'search.setting.mode', keywords: 'search.kw.mode' }),
  // connection quality (#254)
  setting('internet', 'quality', { title: 'search.setting.quality', keywords: 'search.kw.quality' }),
  // public address (#426)
  setting('internet', 'uplink', { title: 'internet.pubip.title', keywords: 'search.kw.pubip' }),
  // data allowance (#363)
  setting('internet', 'allowance', { title: 'internet.allowance.title', keywords: 'search.kw.allowance' }),
  // scheduled speed tests (#397)
  setting('internet', 'speedtest', { title: 'internet.speedsched.title', keywords: 'search.kw.speedsched' }),
  // guided connection check (#357)
  {
    id: 'action.internet.check',
    group: 'actions',
    title: t('internet.check.title'),
    subtitle: where('internet'),
    keywords: keywords('search.kw.check'),
    icon: 'internet',
    route: '/internet',
    field: 'check',
  },
  {
    id: 'action.internet.addUplink',
    group: 'actions',
    title: t('search.action.addUplink'),
    subtitle: where('internet'),
    keywords: keywords('search.kw.addUplink'),
    icon: 'plus',
    route: '/internet',
    field: 'add-uplink',
  },
];
