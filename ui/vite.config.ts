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

// Chunks (#238). The size budget counts every file gzipped on its own, so many small chunks cost more than
// a few big ones (each repeats its imports and gzip cannot share words across files). Each module goes
// where the screens that load it say, from the dynamic imports above it ("areas": the shell = main.ts
// and App, else the route folder or the file of each lazy entry). main.ts itself stays in its own small
// entry chunk (see below):
//   lib     loaded by the shell (App and the sign-in screen): the Svelte runtime, $lib, $api, en.json,
//           the router; the first paint needs nearly all of it anyway, so one file;
//   setup   used only by the setup wizard (its steps load together);
//   shared  lazy modules used by two areas or more (models and components that pages share);
// everything else stays in its own lazy chunk (each screen, the search palette, French).
interface ChunkModule {
  isEntry: boolean;
  importers: readonly string[];
  dynamicImporters: readonly string[];
}
function chunkName(): (id: string, ctx: { getModuleInfo(id: string): ChunkModule | null }) => string | null {
  const areas = new Map<string, Set<string>>();
  const root = (id: string, m: ChunkModule): string | null => {
    // The sign-in screen counts as the shell: it is the first paint when signed out, and small.
    if (m.isEntry || /\/src\/(App\.svelte|routes\/login\/)/.test(id)) return 'shell';
    if (!m.dynamicImporters.length) return null;
    return /\/src\/routes\/([^/]+)\//.exec(id)?.[1] ?? id;
  };
  return (id, ctx) => {
    // main.ts stays alone: it awaits the language and App before mounting (top-level await), so in the
    // same chunk as App's imports it would wait on itself and never render.
    if (id.endsWith('/src/main.ts') || ctx.getModuleInfo(id)?.isEntry) return null;
    let a = areas.get(id);
    if (!a) {
      a = new Set();
      const seen = new Set([id]);
      const queue = [id];
      for (let m = queue.pop(); m !== undefined; m = queue.pop()) {
        const info = ctx.getModuleInfo(m);
        if (!info) continue;
        const r = root(m, info);
        if (r) a.add(r);
        for (const i of info.importers) {
          if (!seen.has(i)) {
            seen.add(i);
            queue.push(i);
          }
        }
      }
      areas.set(id, a);
    }
    if (a.has('shell')) return 'lib';
    if (a.size && [...a].every((x) => x === 'setup')) return 'setup';
    return a.size > 1 ? 'shared' : null;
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
      rolldownOptions: {
        // Modules a group does not name stay with the chunk that imports them, not pulled into a group.
        output: { codeSplitting: { groups: [{ name: chunkName() }], includeDependenciesRecursively: false } },
      },
    },
    server: {
      // `npm run dev` proxies /ubus to a real router: ORBO_ROUTER=http://192.168.1.1:8888 npm run dev
      proxy: process.env.ORBO_ROUTER ? { '/ubus': process.env.ORBO_ROUTER } : undefined,
      // accounts (#257): the demo's read-only session follows the router's ACL file.
      fs: { allow: ['.', '../router/acl'] },
    },
    test: {
      environment: 'jsdom',
      include: ['src/**/*.test.ts'],
      setupFiles: ['src/test-setup.ts'],
    },
  };
});
