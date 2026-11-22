// App-wide search content: one entry per nav item and the global actions. Screen-specific settings live next
// to their screen in `src/routes/<id>/search.ts`. Loaded with the palette, never at startup.
import { backend } from '$api';
import { t, type MessageKey } from '$i18n';
import { NAV } from '../../routes/nav';
import { logout } from '$lib/session.svelte';
import { setThemePreference } from '$lib/theme';
import type { SearchEntry, SearchModule } from './registry';

/** Comma-separated keywords from en.json; a missing key means none. */
export function keywords(key: string): string[] {
  const s = t(key);
  return s === key ? [] : s.split(',').map((w) => w.trim());
}

/** "Network › Wi-Fi" for a nav item, for subtitles. */
export function where(navId: string, ...more: string[]): string {
  for (const g of NAV) {
    const item = g.items.find((i) => i.id === navId);
    if (item) return [t(g.label), t(item.label), ...more].join(' › ');
  }
  return more.join(' › ');
}

/** A setting on a screen: opens `#/<navId>` and highlights `field`. */
export function setting(
  navId: string,
  field: string,
  o: { title: MessageKey; keywords?: string; icon?: SearchEntry['icon']; section?: MessageKey },
): SearchEntry {
  return {
    id: `setting.${navId}.${field}`,
    group: 'settings',
    title: t(o.title),
    subtitle: where(navId, ...(o.section ? [t(o.section)] : [])),
    keywords: o.keywords ? keywords(o.keywords) : undefined,
    icon: o.icon ?? NAV.flatMap((g) => g.items).find((i) => i.id === navId)?.icon,
    hint: t('search.hint.setting'),
    route: `/${navId}`,
    field,
  };
}

function dark(): boolean {
  const forced = document.documentElement.dataset.theme;
  if (forced) return forced === 'dark';
  return typeof matchMedia === 'function' && matchMedia('(prefers-color-scheme: dark)').matches;
}

export const core: SearchModule = {
  entries: () => [
    {
      id: 'action.reboot',
      group: 'actions',
      title: t('search.action.reboot'),
      subtitle: t('search.action.reboot.sub'),
      keywords: keywords('search.kw.reboot'),
      icon: 'power',
      danger: true,
      action: {
        confirm: {
          title: t('search.action.reboot.confirm'),
          body: t('search.action.reboot.body'),
          label: t('search.action.reboot.label'),
        },
        run: async () => {
          const r = await backend.system.reboot();
          if (!r.ok) throw new Error(r.error.message);
        },
        done: t('search.action.reboot.done'),
      },
    },
    dark()
      ? {
          id: 'action.theme',
          group: 'actions',
          title: t('search.action.themeLight'),
          subtitle: t('search.action.theme.sub'),
          keywords: keywords('search.kw.theme'),
          icon: 'sun',
          action: { run: () => setThemePreference('light') },
        }
      : {
          id: 'action.theme',
          group: 'actions',
          title: t('search.action.themeDark'),
          subtitle: t('search.action.theme.sub'),
          keywords: keywords('search.kw.theme'),
          icon: 'moon',
          action: { run: () => setThemePreference('dark') },
        },
    {
      id: 'action.logout',
      group: 'actions',
      title: t('search.action.logout'),
      keywords: keywords('search.kw.logout'),
      icon: 'logout',
      action: { run: () => logout() },
    },
    ...NAV.flatMap((g) =>
      g.items.map((item): SearchEntry => ({
        id: `page.${item.id}`,
        group: 'settings',
        title: t(item.label),
        subtitle: t(g.label),
        keywords: keywords(`search.kw.page.${item.id}`),
        icon: item.icon,
        hint: t('search.hint.page'),
        route: `/${item.id}`,
      })),
    ),
  ],
};
