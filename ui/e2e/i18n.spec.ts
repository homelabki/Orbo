import { expect, test, type Page } from '@playwright/test';
import { readFileSync } from 'node:fs';
import { NAV_ITEMS } from '../src/routes/nav';

const fr = JSON.parse(readFileSync(new URL('../src/i18n/fr.json', import.meta.url), 'utf8')) as Record<
  string,
  string
>;

// French (#80): Settings › Appearance › Language switches every screen; English stays the default.
// Longer French strings must not break layouts: no screen scrolls sideways at 360 px.

async function signIn(page: Page, path: string, button = 'Sign in') {
  await page.goto(path);
  await page
    .getByLabel(/^Password$/)
    .or(page.getByLabel(fr['login.password']!, { exact: true }))
    .fill('demo');
  await page.getByRole('button', { name: button }).click();
}

test('switch to French in Settings and back to English', async ({ page }) => {
  await signIn(page, './#/settings');
  await expect(page.locator('html')).toHaveAttribute('lang', 'en');
  await page.getByRole('combobox', { name: 'Language' }).selectOption('fr');
  await expect(page.locator('html')).toHaveAttribute('lang', 'fr');
  // The reload keeps the session; the screen is now in French.
  await expect(page.getByRole('combobox', { name: fr['settings.lang.label']! })).toHaveValue('fr');
  await page.getByRole('combobox', { name: fr['settings.lang.label']! }).selectOption('en');
  await expect(page.getByRole('combobox', { name: 'Language' })).toHaveValue('en');
});

test.describe('French layouts at 360 px', () => {
  test.beforeEach(async ({ page, isMobile }) => {
    test.skip(!isMobile, 'phone width only');
    await page.setViewportSize({ width: 360, height: 780 });
    await page.addInitScript(() => localStorage.setItem('orbo.lang', 'fr'));
  });

  for (const id of [...NAV_ITEMS.map((i) => i.id), 'setup']) {
    test(id, async ({ page }) => {
      await signIn(page, `./#/${id}`, fr['login.submit']!);
      await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
      await page.waitForTimeout(600);
      await expect(page.locator('html')).toHaveAttribute('lang', 'fr');
      const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
      expect(overflow).toBeLessThanOrEqual(0);
    });
  }
});
