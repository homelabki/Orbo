import { defineConfig, devices } from '@playwright/test';

// README screenshots (#75): `npm run screenshots` renders the demo build in light and dark and
// writes PNGs to docs/assets/screenshots/. Not part of `npm run e2e`.
const port = Number(process.env.ORBO_E2E_PORT ?? 4173);
const baseURL = `http://localhost:${port}/demo/`;

export default defineConfig({
  testDir: 'screenshots',
  testMatch: '*.shots.ts',
  fullyParallel: true,
  reporter: 'list',
  use: { ...devices['Desktop Chrome'], baseURL },
  webServer: {
    command: `npm run build:demo && npx vite preview --mode demo --outDir dist-demo --port ${port} --strictPort`,
    url: baseURL,
    reuseExistingServer: process.env.ORBO_E2E_REUSE === '1',
    timeout: 120_000,
  },
});
