import { defineConfig, devices } from '@playwright/test';

// e2e runs the demo build (mock backend) so it needs no router.
export default defineConfig({
  testDir: 'e2e',
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 1 : 0,
  reporter: process.env.CI ? [['list'], ['html', { open: 'never' }]] : 'list',
  use: { baseURL: 'http://localhost:4173/demo/', trace: 'retain-on-failure' },
  projects: [
    { name: 'desktop', use: { ...devices['Desktop Chrome'] } },
    { name: 'mobile', use: { ...devices['Pixel 7'] } },
  ],
  webServer: {
    command: 'npm run build:demo && npm run preview:demo',
    url: 'http://localhost:4173/demo/',
    reuseExistingServer: !process.env.CI,
    timeout: 120_000,
  },
});
