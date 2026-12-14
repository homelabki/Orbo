import { devices, expect, test, type Page } from '@playwright/test';
import { fileURLToPath } from 'node:url';

// The README's hero and screenshot grid (#75), from the demo build, in both themes. Regenerate with
// `npm run screenshots` (see docs/screenshots.md); the PNGs are committed.

const OUT = fileURLToPath(new URL('../../docs/assets/screenshots/', import.meta.url));

interface Shot {
  name: string;
  path: string;
  /** Text that is on screen once the data has arrived. */
  ready: string | RegExp;
  mobile?: boolean;
  /** Setup wizard: press Next this many times first. */
  steps?: number;
}

// A phone (Pixel 7 viewport and touch); the browser type is set by the config, not per test.
const { defaultBrowserType: _browser, ...PHONE } = devices['Pixel 7'];

const SHOTS: Shot[] = [
  { name: 'dashboard', path: '#/dashboard', ready: 'Everything is running smoothly' },
  { name: 'wizard-ports', path: '#/setup', ready: 'What is each port for?', steps: 2 },
  { name: 'clients', path: '#/clients', ready: /^24 devices connected/ },
  { name: 'wifi', path: '#/wifi', ready: /^3 Wi-Fi networks are on\./ },
  { name: 'vpn', path: '#/vpn', ready: /WireGuard/ },
  { name: 'mobile-dashboard', path: '#/dashboard', ready: 'Everything is running smoothly', mobile: true },
];

async function open(page: Page, shot: Shot) {
  await page.goto(`./${shot.path}`);
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  for (let i = 0; i < (shot.steps ?? 0); i++) {
    const heading = page.getByRole('heading', { level: 1 });
    const before = await heading.textContent();
    await page.getByRole('button', { name: /^Next: / }).click();
    await expect(heading).not.toHaveText(before ?? '');
  }
  await expect(page.getByText(shot.ready).first()).toBeAttached();
  // The live chart starts empty and fills in three minutes: the last hour has its line at once.
  if (shot.path === '#/dashboard') {
    await page.getByText('1 h', { exact: true }).first().click();
    await page.evaluate(() => window.scrollTo(0, 0));
  }
  // Live tiles and charts settle, fonts are the system's, so a short wait is enough.
  await page.waitForTimeout(1500);
}

for (const theme of ['light', 'dark'] as const) {
  for (const shot of SHOTS) {
    test.describe(() => {
      if (shot.mobile) test.use(PHONE);
      else test.use({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 1 });

      test(`${shot.name} (${theme})`, async ({ page }) => {
        await page.emulateMedia({ colorScheme: theme, reducedMotion: 'reduce' });
        await open(page, shot);
        await page.screenshot({ path: `${OUT}${shot.name}-${theme}.png`, animations: 'disabled' });
      });
    });
  }
}
