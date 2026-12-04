/// <reference types="svelte" />
/// <reference types="vite/client" />

/** True in the demo build (GitHub Pages, mock backend). */
declare const __ORBO_DEMO__: boolean;

/** Orbo version (ORBO_VERSION, else PKG_VERSION in package/orbo/Makefile, at build time). */
declare const __ORBO_VERSION__: string;

/** The "router unreachable" screen's strings per language, from the offline.* keys (service worker, #256). */
declare const __ORBO_OFFLINE__: Record<string, import('./sw/cache').OfflineText> & {
  en: import('./sw/cache').OfflineText;
};
