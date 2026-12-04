import { mount } from 'svelte';
import { isDemo } from '$api';
import { applyTheme } from '$lib/theme';
import { initLanguage } from '$i18n';
import { takeReconnect } from '$api/handoff'; // reconnect token (#237)
import { registerWorker } from '$lib/pwa'; // home-screen app (#256)
import './app.css';

applyTheme();
registerWorker();
// Before the router reads the address: a reconnect link's token leaves the address bar for this tab.
takeReconnect();
// The saved language (#80) loads before the first render, so nothing flashes in English.
await initLanguage();

const target = document.getElementById('app');
if (!target) throw new Error('#app not found');

// The demo build runs on the mock backend; the shell shows the "Demo, no real router" banner (#10).
if (isDemo) document.documentElement.dataset.demo = 'true';

// ?gallery shows the component gallery in dev and demo builds; the router build drops it entirely.
const gallery = (import.meta.env.DEV || __ORBO_DEMO__) && new URLSearchParams(location.search).has('gallery');

export default gallery
  ? mount((await import('$lib/gallery/Gallery.svelte')).default, { target })
  : // App and everything it imports load after the language, so module-level strings are translated.
    mount((await import('./App.svelte')).default, { target });
