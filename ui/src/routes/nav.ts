// Sidebar navigation: the six groups of the design system's AppShell, in this order, never a seventh.
// A new screen goes into one of these groups. Each item's `id` is also its route (`#/<id>`) and the folder
// that holds its screen (`src/routes/<id>/Page.svelte`); until that file exists the item shows "coming soon".
import type { MessageKey } from '$i18n';
import type { IconName } from '$lib/icons';

export interface NavItem {
  id: string;
  icon: IconName;
  label: MessageKey;
}

export interface NavGroup {
  id: string;
  label: MessageKey;
  items: NavItem[];
}

export const NAV: NavGroup[] = [
  {
    id: 'overview',
    label: 'nav.group.overview',
    items: [
      { id: 'dashboard', icon: 'dashboard', label: 'nav.dashboard' },
      { id: 'topology', icon: 'topology', label: 'nav.topology' },
    ],
  },
  {
    id: 'clients',
    label: 'nav.group.clients',
    items: [{ id: 'clients', icon: 'clients', label: 'nav.clients' }],
  },
  {
    id: 'network',
    label: 'nav.group.network',
    items: [
      { id: 'internet', icon: 'internet', label: 'nav.internet' },
      { id: 'lan', icon: 'lan', label: 'nav.lan' },
      { id: 'wifi', icon: 'wifi', label: 'nav.wifi' },
    ],
  },
  {
    id: 'security',
    label: 'nav.group.security',
    items: [
      { id: 'firewall', icon: 'firewall', label: 'nav.firewall' },
      { id: 'exposure', icon: 'eye', label: 'nav.exposure' }, // what is open (#396)
      { id: 'vpn', icon: 'vpn', label: 'nav.vpn' },
      { id: 'tailscale', icon: 'mesh', label: 'nav.tailscale' }, // tailscale (#209)
      { id: 'dns', icon: 'dns', label: 'nav.dns' },
      { id: 'parental', icon: 'parental', label: 'nav.parental' },
    ],
  },
  {
    id: 'insights',
    label: 'nav.group.insights',
    items: [
      { id: 'traffic', icon: 'traffic', label: 'nav.traffic' },
      { id: 'qos', icon: 'qos', label: 'nav.qos' },
      { id: 'logs', icon: 'logs', label: 'nav.logs' },
      { id: 'apps', icon: 'apps', label: 'nav.apps' }, // apps (#78)
    ],
  },
  {
    id: 'system',
    label: 'nav.group.system',
    items: [
      { id: 'settings', icon: 'settings', label: 'nav.settings' },
      { id: 'integrations', icon: 'home', label: 'nav.integrations' }, // home assistant (#258)
      { id: 'maintenance', icon: 'maintenance', label: 'nav.maintenance' },
      { id: 'packages', icon: 'packages', label: 'nav.packages' },
      { id: 'storage', icon: 'storage', label: 'nav.storage' }, // storage (#77)
      { id: 'terminal', icon: 'terminal', label: 'nav.terminal' }, // terminal (#202)
      { id: 'notifications', icon: 'bell', label: 'nav.notifications' }, // notifications (#253)
    ],
  },
];

/** The screen `#/` opens. */
export const HOME = 'dashboard';

export const NAV_ITEMS: NavItem[] = NAV.flatMap((g) => g.items);

export function navItem(id: string | undefined): NavItem | undefined {
  return NAV_ITEMS.find((i) => i.id === id);
}
