/// <reference types="vitest/config" />
import { defineConfig, type Plugin } from 'vite';
import { svelte } from '@sveltejs/vite-plugin-svelte';
import tailwindcss from '@tailwindcss/vite';
import { svelteTesting } from '@testing-library/svelte/vite';
import { existsSync, readFileSync } from 'node:fs';
import { fileURLToPath, URL } from 'node:url';
import { buildVersion } from './src/lib/buildVersion';

// The version the UI shows (login, Settings › About), #200: ORBO_VERSION, else PKG_VERSION from
// package/orbo/Makefile (the release version, set by scripts/release-prepare.sh), else package.json
// (0.0.0, when ui/ is built outside the repository).
const read = (rel: string): string | undefined => {
  const path = fileURLToPath(new URL(rel, import.meta.url));
  return existsSync(path) ? readFileSync(path, 'utf8') : undefined;
};
const version = buildVersion(
  process.env.ORBO_VERSION,
  read('../package/orbo/Makefile'),
  read('./package.json'),
);

// i18n (#175): a translation ships as a plain array of its strings in en.json's key order. English is
// already in the bundle with its keys, so the other languages need not repeat them (about 16 KB
// gzipped per language). Build only: tests and `npm run dev` import the JSON as it is, and
// `fromValues()` in src/i18n/index.ts reads both forms. A missing key becomes null (English is used).
function i18nValues(): Plugin {
  const enPath = fileURLToPath(new URL('./src/i18n/en.json', import.meta.url));
  const dir = fileURLToPath(new URL('./src/i18n/', import.meta.url));
  return {
    name: 'orbo-i18n-values',
    apply: 'build',
    enforce: 'pre',
    transform(code, id) {
      if (!id.startsWith(dir) || !id.endsWith('.json') || id === enPath) return null;
      const keys = Object.keys(JSON.parse(readFileSync(enPath, 'utf8')) as Record<string, string>);
      const dict = JSON.parse(code) as Record<string, string>;
      return { code: JSON.stringify(keys.map((k) => dict[k] ?? null)), map: null };
    },
  };
}

// Two targets:
//   router (default): served by uhttpd at / on ports 8888/8889, talks to /ubus.
//   demo (--mode demo): served under /demo/ on GitHub Pages, uses the in-browser mock backend.
// `$backend` resolves to exactly one implementation so the other is never bundled.
export default defineConfig(({ mode }) => {
  const demo = mode === 'demo';
  return {
    base: demo ? '/demo/' : '/',
    plugins: [i18nValues(), tailwindcss(), svelte(), ...(mode === 'test' ? [svelteTesting()] : [])],
    resolve: {
      alias: {
        $lib: fileURLToPath(new URL('./src/lib', import.meta.url)),
        $api: fileURLToPath(new URL('./src/api', import.meta.url)),
        $i18n: fileURLToPath(new URL('./src/i18n', import.meta.url)),
        $backend: fileURLToPath(
          new URL(
            demo || mode === 'test' ? './src/mock/backend.ts' : './src/api/backend.ts',
            import.meta.url,
          ),
        ),
      },
    },
    define: {
      __ORBO_DEMO__: JSON.stringify(demo),
      __ORBO_VERSION__: JSON.stringify(version),
    },
    build: {
      target: 'es2022',
      // One stylesheet (#175): every screen's scoped CSS repeats the same small rules (.muted, .small,
      // tables, chips), which gzip only shares within one file. Merged, the UI is about 27 KB gzipped
      // smaller; the first load fetches all the CSS (225 KB raw, 33 KB gzipped) instead of 27 KB.
      cssCodeSplit: false,
      assetsInlineLimit: 0,
      reportCompressedSize: true,
      modulePreload: { polyfill: false },
    },
    server: {
      // `npm run dev` proxies /ubus to a real router: ORBO_ROUTER=http://192.168.1.1:8888 npm run dev
      proxy: process.env.ORBO_ROUTER ? { '/ubus': process.env.ORBO_ROUTER } : undefined,
    },
    test: {
      environment: 'jsdom',
      include: ['src/**/*.test.ts'],
      setupFiles: ['src/test-setup.ts'],
    },
  };
});
