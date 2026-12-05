import { defineConfig, devices } from '@playwright/test';

// e2e runs the demo build (mock backend) so it needs no router.
// ORBO_E2E_PORT picks the preview port (default 4173) so several checkouts can
// run e2e at once; ORBO_E2E_REUSE=1 reuses a server already on that port.
const port = Number(process.env.ORBO_E2E_PORT ?? 4173);
const baseURL = `http://localhost:${port}/demo/`;

export default defineConfig({
  testDir: 'e2e',
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 1 : 0,
  reporter: process.env.CI ? [['list'], ['html', { open: 'never' }]] : 'list',
  use: { baseURL, trace: 'retain-on-failure' },
  projects: [
    { name: 'desktop', use: { ...devices['Desktop Chrome'] }, testIgnore: /tablet\.spec/ },
    { name: 'mobile', use: { ...devices['Pixel 7'] }, testIgnore: /tablet\.spec/ },
    // iPad sizes in Safari's engine (#288): touch, coarse pointer; each test sets its own viewport.
    { name: 'ipad', use: { ...devices['iPad (gen 7)'] }, testMatch: /tablet\.spec/ },
  ],
  webServer: {
    command: `npm run build:demo && npx vite preview --mode demo --outDir dist-demo --port ${port} --strictPort`,
    url: baseURL,
    reuseExistingServer: process.env.ORBO_E2E_REUSE === '1',
    timeout: 120_000,
  },
});
