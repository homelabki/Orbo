// Search entries for the Wi-Fi screen (see src/lib/search/registry.ts).
import { backend } from '$api';
import { t } from '$i18n';
import { apply } from '$lib/apply/apply.svelte';
import { keywords, setting, where } from '$lib/search/content';
import type { SearchEntry, SearchModule } from '$lib/search/registry';
import { bandLabel } from './format';
import { readNets, toggleOps } from './model';

export const entries: SearchModule['entries'] = () => [
  {
    ...setting('wifi', '', { title: 'search.setting.wifiName', keywords: 'search.kw.wifiName' }),
    id: 'setting.wifi.wifi-name',
    route: '/wifi?edit=lan',
    field: undefined,
  },
  {
    ...setting('wifi', '', { title: 'search.setting.wifiPassword', keywords: 'search.kw.wifiPassword' }),
    id: 'setting.wifi.wifi-password',
    route: '/wifi?edit=lan',
    field: undefined,
  },
  setting('wifi', 'wifi-net-guest', {
    title: 'search.setting.guestWifi',
    keywords: 'search.kw.guestWifi',
    icon: 'guest',
  }),
  setting('wifi', 'wifi-channel', {
    title: 'search.setting.wifiChannel',
    keywords: 'search.kw.wifiChannel',
  }),
  setting('wifi', 'wifi-advisor', {
    title: 'search.setting.channelAdvisor',
    keywords: 'search.kw.channelAdvisor',
  }),
  // Wi-Fi quality per device (#355)
  setting('wifi', 'wifi-quality', { title: 'wifi.quality.title', keywords: 'search.kw.wifiQuality' }),
  // channel plan (#356): in the access points' part of the screen
  setting('wifi', 'wifi-sync', { title: 'wifi.plan.title', keywords: 'search.kw.wifiPlan' }),
  // wi-fi sync (#354)
  // wi-fi schedules (#360)
  setting('wifi', 'wifi-schedule', { title: 'wifi.schedule.title', keywords: 'search.kw.wifiSchedule' }),
  setting('wifi', 'wifi-sync', { title: 'search.setting.wifiSync', keywords: 'search.kw.wifiSync' }),
  // guest access (#359)
  setting('wifi', 'wifi-guest-pass', {
    title: 'search.setting.guestPass',
    keywords: 'search.kw.guestPass',
    icon: 'guest',
  }),
  // wi-fi passwords (#392)
  setting('wifi', 'wifi-passwords', { title: 'wifi.pw.title', keywords: 'search.kw.wifiPasswords' }),
  {
    id: 'action.wifi.add',
    group: 'actions',
    title: t('search.action.addWifi'),
    subtitle: where('wifi'),
    keywords: keywords('search.kw.addWifi'),
    icon: 'plus',
    route: '/wifi?add=1',
  },
];

/** Stage turning a Wi-Fi network on or off (the search action asks first). */
async function stageToggle(network: string, ssid: string, on: boolean) {
  const r = await backend.uci.get('wireless');
  if (!r.ok) throw new Error(r.error.message);
  const n = readNets({ wireless: r.data }).find((x) => x.network === network && x.ssid === ssid);
  if (!n) throw new Error('not found');
  const s = await apply.stage(
    toggleOps({ wireless: r.data }, n, on),
    t(on ? 'wifi.label.on' : 'wifi.label.off', { ssid }),
  );
  if (!s.ok) throw new Error(s.error.message);
}

/** Wi-Fi networks (one entry per name), the Guest Wi-Fi setting, and Guest on/off and QR code actions. */
export const provider: SearchModule['provider'] = async () => {
  const r = await backend.uci.get('wireless');
  if (!r.ok) return [];
  const nets = readNets({ wireless: r.data });
  const out: SearchEntry[] = [];
  for (const n of nets) {
    const first = n.ifaces[0]?.section ?? '';
    out.push({
      id: `network.${first}`,
      group: 'networks',
      title: n.ssid,
      subtitle: n.bands.length
        ? t('search.network.bands', {
            bands: n.bands.map((b) => bandLabel(b).replace(' GHz', '')).join(' + '),
          })
        : where('wifi'),
      keywords: [...keywords('search.kw.network'), n.network, ...keywords(`search.kw.lan.${n.network}`)],
      icon: 'wifi',
      route: '/wifi',
      field: `wifi-${first}`,
    });
  }
  const guest = nets.find((n) => n.network === 'guest');
  if (guest) {
    out.push(
      {
        id: 'action.wifi.guestToggle',
        group: 'actions',
        title: t(guest.enabled ? 'search.action.guestOff' : 'search.action.guestOn'),
        subtitle: t(guest.enabled ? 'search.action.guestOff.sub' : 'search.action.guestOn.sub', {
          ssid: guest.ssid,
        }),
        keywords: keywords('search.kw.guestWifi'),
        icon: 'power',
        action: {
          confirm: {
            title: t(guest.enabled ? 'search.action.guestOff.confirm' : 'search.action.guestOn.confirm', {
              ssid: guest.ssid,
            }),
            body: t('search.action.guest.body'),
            label: t(guest.enabled ? 'search.action.guestOff.label' : 'search.action.guestOn.label'),
          },
          run: () => stageToggle('guest', guest.ssid, !guest.enabled),
          done: t('search.action.guest.done'),
        },
      },
      {
        id: 'action.wifi.guestQr',
        group: 'actions',
        title: t('search.action.guestQr'),
        subtitle: t('search.action.guestQr.sub', { ssid: guest.ssid }),
        keywords: keywords('search.kw.qr'),
        icon: 'qr',
        route: '/wifi?share=guest',
      },
    );
  }
  return out;
};
