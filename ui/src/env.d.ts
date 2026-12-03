/// <reference types="svelte" />
/// <reference types="vite/client" />

/** True in the demo build (GitHub Pages, mock backend). */
declare const __ORBO_DEMO__: boolean;

/** Orbo version (ORBO_VERSION, else PKG_VERSION in package/orbo/Makefile, at build time). */
declare const __ORBO_VERSION__: string;
