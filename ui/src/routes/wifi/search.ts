// Search entries for the Wi-Fi screen (see src/lib/search/registry.ts).
import { backend } from '$api';
import { t } from '$i18n';
import { keywords, setting, where } from '$lib/search/content';
import type { SearchEntry, SearchModule } from '$lib/search/registry';

export const entries: SearchModule['entries'] = () => [
  setting('wifi', 'wifi-name', { title: 'search.setting.wifiName', keywords: 'search.kw.wifiName' }),
  setting('wifi', 'wifi-password', {
    title: 'search.setting.wifiPassword',
    keywords: 'search.kw.wifiPassword',
  }),
  setting('wifi', 'guest-wifi', {
    title: 'search.setting.guestWifi',
    keywords: 'search.kw.guestWifi',
    icon: 'guest',
  }),
  setting('wifi', 'wifi-channel', {
    title: 'search.setting.wifiChannel',
    keywords: 'search.kw.wifiChannel',
  }),
];

const BAND: Record<string, string> = { '2g': '2.4', '5g': '5', '6g': '6', '60g': '60' };

/** Wi-Fi networks (access points), one entry per name, with the bands it is on. */
export const provider: SearchModule['provider'] = async () => {
  const r = await backend.wireless.status();
  if (!r.ok) return [];
  const nets = new Map<string, { section: string; bands: Set<string> }>();
  for (const radio of Object.values(r.data)) {
    for (const i of radio.interfaces) {
      const ssid = i.config.ssid;
      if (i.config.mode !== 'ap' || !ssid) continue;
      const net = nets.get(ssid) ?? { section: i.section, bands: new Set<string>() };
      if (radio.config.band) net.bands.add(radio.config.band);
      nets.set(ssid, net);
    }
  }
  return [...nets].map(([ssid, n]): SearchEntry => {
    const bands = [...n.bands]
      .sort()
      .map((b) => BAND[b] ?? b)
      .join(' + ');
    return {
      id: `network.${n.section}`,
      group: 'networks',
      title: ssid,
      subtitle: bands ? t('search.network.bands', { bands }) : where('wifi'),
      keywords: keywords('search.kw.network'),
      icon: 'wifi',
      route: '/wifi',
      field: `wifi-${n.section}`,
    };
  });
};
