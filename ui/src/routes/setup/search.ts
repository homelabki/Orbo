// Search entry for the setup wizard: "Re-run setup" (see src/lib/search/registry.ts).
import { t } from '$i18n';
import { keywords } from '$lib/search/content';
import type { SearchModule } from '$lib/search/registry';
import { rerunSetup } from './status';

export const entries: SearchModule['entries'] = () => [
  {
    id: 'action.setup',
    group: 'actions',
    title: t('setup.rerun'),
    subtitle: t('setup.rerun.sub'),
    keywords: keywords('search.kw.setup'),
    icon: 'settings',
    // Opening the wizard changes nothing on the router, so it needs no confirmation.
    action: { run: rerunSetup },
  },
];
