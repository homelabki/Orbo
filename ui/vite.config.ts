/// <reference types="vitest/config" />
import { defineConfig, parseAst, type Plugin } from 'vite';
import { svelte } from '@sveltejs/vite-plugin-svelte';
import tailwindcss from '@tailwindcss/vite';
import { svelteTesting } from '@testing-library/svelte/vite';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { fileURLToPath, URL } from 'node:url';
import { buildVersion } from './src/lib/buildVersion';
import { packKeys } from './src/i18n/pack';
import { NAV } from './src/routes/nav';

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
// English itself ships packed (#274, src/i18n/pack.ts): its strings as an array, its keys as one
// front-coded string (about 5 KB gzipped smaller than the JSON object).
const enPath = fileURLToPath(new URL('./src/i18n/en.json', import.meta.url));
const enKeys = (): string[] =>
  Object.keys(JSON.parse(readFileSync(enPath, 'utf8')) as Record<string, string>);
function i18nValues(): Plugin {
  const dir = fileURLToPath(new URL('./src/i18n/', import.meta.url));
  return {
    name: 'orbo-i18n-values',
    apply: 'build',
    enforce: 'pre',
    transform(code, id) {
      if (!id.startsWith(dir) || !id.endsWith('.json')) return null;
      const dict = JSON.parse(code) as Record<string, string>;
      if (id === enPath)
        return {
          code: JSON.stringify({ k: packKeys(Object.keys(dict)), v: Object.values(dict) }),
          map: null,
        };
      // A string that is the same as in English ("Wi-Fi", "DNS") ships as null too: t() falls back to it.
      const en = JSON.parse(readFileSync(enPath, 'utf8')) as Record<string, string>;
      return {
        code: JSON.stringify(Object.keys(en).map((k) => (dict[k] === en[k] ? null : (dict[k] ?? null)))),
        map: null,
      };
    },
  };
}

// i18n ids (#274): in the build, a key written as a literal where `t()` reads it becomes the key's index
// in en.json (`t('some.key', …)` → `t(42, …)`, also both sides of `t(on ? 'a.on' : 'a.off')`), so the
// screens do not carry every key in full; `t()` takes either. Also the keys handed to `keywords()` and
// `setting()` (the search palette, src/lib/search/content.ts), which pass them to `t()`. Keys built at
// run time (`t(`theme.${v}`)`) or held in other data (`label: 'nav.home'`) stay strings, looked up by name.
interface Node {
  type: string;
  start: number;
  end: number;
  [k: string]: unknown;
}
function i18nIds(): Plugin {
  const src = fileURLToPath(new URL('./src/', import.meta.url));
  let ids: Map<string, number>;
  return {
    name: 'orbo-i18n-ids',
    apply: 'build',
    enforce: 'post',
    buildStart() {
      ids = new Map(enKeys().map((k, i) => [k, i]));
    },
    transform(code, id) {
      if (!id.startsWith(src) || id.includes('/src/sw/') || !/\.(ts|svelte)(\?|$)/.test(id)) return null;
      if (!/\b(t|keywords|setting)\(/.test(code)) return null;
      const edits: [number, number, string][] = [];
      const key = (n: unknown): void => {
        const node = n as Node | null;
        if (!node) return;
        if (node.type === 'Literal' && typeof node.value === 'string') {
          const i = ids.get(node.value);
          if (i !== undefined) edits.push([node.start, node.end, String(i)]);
        } else if (node.type === 'ConditionalExpression') {
          key(node.consequent);
          key(node.alternate);
        } else if (node.type === 'LogicalExpression') {
          key(node.left);
          key(node.right);
        }
      };
      const walk = (n: unknown): void => {
        if (Array.isArray(n)) return n.forEach(walk);
        if (!n || typeof n !== 'object') return;
        const node = n as Node;
        if (node.type === 'CallExpression') {
          const callee = node.callee as Node & { name?: string };
          const args = node.arguments as Node[];
          if (callee.type === 'Identifier' && (callee.name === 't' || callee.name === 'keywords'))
            key(args[0]);
          if (
            callee.type === 'Identifier' &&
            callee.name === 'setting' &&
            args[2]?.type === 'ObjectExpression'
          )
            for (const p of args[2].properties as Node[]) {
              const name = (p.key as { name?: string } | undefined)?.name;
              if (
                p.type === 'Property' &&
                !p.computed &&
                ['title', 'keywords', 'section'].includes(name ?? '')
              )
                key(p.value);
            }
        }
        for (const k in node) if (k !== 'type' && k !== 'start' && k !== 'end') walk(node[k]);
      };
      walk(parseAst(code));
      if (!edits.length) return null;
      let out = code;
      for (const [s0, e0, r] of edits.sort((x, y) => y[0] - x[0])) out = out.slice(0, s0) + r + out.slice(e0);
      return { code: out, map: null };
    },
  };
}

// Service worker (#256): src/sw/worker.ts becomes /sw.js, a chunk of its own with a fixed name at the
// root (its scope is the whole UI). Router build only: the demo has no worker. src/lib/pwa.ts registers
// it on HTTPS only (a worker needs a secure context).
function serviceWorker(): Plugin {
  return {
    name: 'orbo-service-worker',
    apply: 'build',
    buildStart() {
      this.emitFile({
        type: 'chunk',
        id: fileURLToPath(new URL('./src/sw/worker.ts', import.meta.url)),
        fileName: 'sw.js',
      });
    },
    generateBundle(_, bundle) {
      // A classic worker script: an import or export (a module shared with the app) would break it.
      const sw = bundle['sw.js'];
      if (sw?.type === 'chunk' && (sw.imports.length || sw.dynamicImports.length || sw.exports.length))
        this.error('sw.js must not import or export anything (keep src/sw/ to itself)');
    },
  };
}

// The offline screen's strings (offline.* in each language file), inlined into the worker.
function offlineStrings(): Record<string, Record<string, string>> {
  const out: Record<string, Record<string, string>> = {};
  const dir = fileURLToPath(new URL('./src/i18n/', import.meta.url));
  for (const f of readdirSync(dir).filter((n) => n.endsWith('.json'))) {
    const dict = JSON.parse(readFileSync(dir + f, 'utf8')) as Record<string, string>;
    const strings: Record<string, string> = {};
    for (const [k, v] of Object.entries(dict)) if (k.startsWith('offline.')) strings[k.slice(8)] = v;
    out[f.slice(0, -5)] = strings;
  }
  return out;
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
//   <group> the screens of one sidebar group (src/routes/nav.ts: overview, network, security, ...) and
//           what only they use (#274): screens of a group share most of their code and words, so one
//           file per group is about 19 KB gzipped smaller than one per screen, and the screens next to
//           each other in the sidebar open without another fetch;
// everything else stays in its own lazy chunk (the search palette, French). A route folder outside the
// sidebar (none today but setup) keeps its own chunk.
interface ChunkModule {
  isEntry: boolean;
  importers: readonly string[];
  dynamicImporters: readonly string[];
}
function chunkName(): (id: string, ctx: { getModuleInfo(id: string): ChunkModule | null }) => string | null {
  const group = new Map(NAV.flatMap((g) => g.items.map((i) => [i.id, g.id] as const)));
  const areas = new Map<string, Set<string>>();
  const root = (id: string, m: ChunkModule): string | null => {
    // The sign-in screen counts as the shell: it is the first paint when signed out, and small.
    if (m.isEntry || /\/src\/(App\.svelte|routes\/login\/)/.test(id)) return 'shell';
    if (!m.dynamicImporters.length) return null;
    return /\/src\/routes\/([^/]+)\//.exec(id)?.[1] ?? id;
  };
  return (id, ctx) => {
    // The service worker stays alone (sw.js imports nothing).
    if (id.includes('/src/sw/')) return null;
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
    if (a.size > 1) return 'shared';
    return a.size ? (group.get([...a][0]!) ?? null) : null;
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
    plugins: [
      i18nValues(),
      i18nIds(),
      tailwindcss(),
      svelte(),
      ...(mode === 'test' ? [svelteTesting()] : []),
      ...(demo || mode === 'test' ? [] : [serviceWorker()]),
    ],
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
      __ORBO_OFFLINE__: JSON.stringify(offlineStrings()),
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
