// Search entries for the VPN screen (#52, see src/lib/search/registry.ts).
import { setting } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('vpn', 'vpn-server', { title: 'search.setting.vpnServer', keywords: 'search.kw.vpnServer' }),
  setting('vpn', 'vpn-add-name', { title: 'search.setting.vpnDevice', keywords: 'search.kw.vpnDevice' }),
  // vpn clients (#53)
  setting('vpn', 'vpn-clients', { title: 'search.setting.vpnClient', keywords: 'search.kw.vpnClient' }),
];
