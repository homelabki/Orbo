/// <reference types="vitest/config" />
import { defineConfig } from 'vite';
import { svelte } from '@sveltejs/vite-plugin-svelte';
import tailwindcss from '@tailwindcss/vite';
import { svelteTesting } from '@testing-library/svelte/vite';
import { readFileSync } from 'node:fs';
import { fileURLToPath, URL } from 'node:url';

const pkg = JSON.parse(readFileSync(new URL('./package.json', import.meta.url), 'utf8')) as {
  version: string;
};

// Two targets:
//   router (default): served by uhttpd at / on ports 8888/8889, talks to /ubus.
//   demo (--mode demo): served under /demo/ on GitHub Pages, uses the in-browser mock backend.
// `$backend` resolves to exactly one implementation so the other is never bundled.
export default defineConfig(({ mode }) => {
  const demo = mode === 'demo';
  return {
    base: demo ? '/demo/' : '/',
    plugins: [tailwindcss(), svelte(), ...(mode === 'test' ? [svelteTesting()] : [])],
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
      // Shown on the login screen. The package build can pass ORBO_VERSION=$(PKG_VERSION).
      __ORBO_VERSION__: JSON.stringify(process.env.ORBO_VERSION ?? pkg.version),
    },
    build: {
      target: 'es2022',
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
