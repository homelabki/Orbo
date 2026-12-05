import { expect, test, type Page } from '@playwright/test';
import { NAV } from '../src/routes/nav';

// iPad sizes (#288): every screen fits the width (no sideways scrolling of the page), the shell shows the
// icon rail, the menu button and the search bar, and the dashboard's tiles and network strip are not squeezed.
// Runs in the `ipad` project (WebKit, touch, coarse pointer: playwright.config.ts); each test sets its viewport.

const SIZES = [
  { name: 'portrait 768', width: 768, height: 1024 },
  { name: 'portrait 820', width: 820, height: 1180 },
  { name: 'portrait 834', width: 834, height: 1194 },
  { name: 'portrait 1024', width: 1024, height: 1366 },
  { name: 'landscape 1024', width: 1024, height: 768 },
  { name: 'landscape 1180', width: 1180, height: 820 },
  { name: 'landscape 1366', width: 1366, height: 1024 },
];

const ROUTES = [...NAV.flatMap((g) => g.items.map((i) => i.id)), 'clients/8C:79:F5:1A:22:41'];

async function signIn(page: Page) {
  await page.goto('./');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toBeVisible();
}

const overflow = (page: Page) =>
  page.evaluate(() => {
    const se = document.scrollingElement!;
    return { scroll: se.scrollWidth, width: window.innerWidth };
  });

for (const size of SIZES) {
  test.describe(size.name, () => {
    test.use({ viewport: { width: size.width, height: size.height } });

    test(`every screen fits ${size.width}×${size.height}`, async ({ page }) => {
      test.setTimeout(120_000);
      await signIn(page);
      const banner = page.getByRole('banner');
      const wide = size.width >= 1180;
      for (const route of ROUTES) {
        await page.goto(`./#/${route}`);
        await expect(banner.getByRole('heading', { level: 1 })).not.toBeEmpty();
        await expect(page.locator('main h2, main h3').first()).toBeVisible();
        // Let the mock data and charts settle.
        await page.waitForTimeout(250);
        const o = await overflow(page);
        expect.soft(o.scroll, `#/${route} scrolls sideways`).toBeLessThanOrEqual(o.width);
        await expect(page.getByRole('navigation', { name: 'Main' }).first()).toBeVisible();
        await expect(banner.getByRole('button', { name: 'Open menu' })).toHaveCount(wide ? 0 : 1);
        await expect(banner.getByRole('searchbox')).toBeVisible();
      }
    });

    test(`dashboard at ${size.width}×${size.height}: tiles and network strip fit`, async ({ page }) => {
      await signIn(page);
      await expect(page.getByText('Everything is running smoothly')).toBeVisible();
      const tiles = page.locator('.quick .tiles > *');
      await expect(tiles.first()).toBeVisible();
      // A tile's title stays on one line (no "Pause / Kids" wrapping): at least 220 px per tile.
      for (const box of await tiles.evaluateAll((els) => els.map((e) => e.getBoundingClientRect().width)))
        expect(box).toBeGreaterThanOrEqual(220);
      // The network strip shows every node without scrolling sideways.
      const map = page.getByRole('region', { name: 'Network map' });
      await expect(map).toBeVisible();
      const m = await map.evaluate((e) => ({ scroll: e.scrollWidth, width: e.clientWidth }));
      expect(m.scroll).toBeLessThanOrEqual(m.width);
      await expect(map.getByRole('link', { name: /devices/ })).toBeInViewport();
    });
  });
}

test('tablet: the menu button opens the labelled navigation', async ({ page }) => {
  await page.setViewportSize({ width: 820, height: 1180 });
  await signIn(page);
  await page.getByRole('button', { name: 'Open menu' }).click();
  const drawer = page.getByRole('dialog', { name: 'Main' });
  await drawer.getByRole('link', { name: 'Firewall', exact: true }).click();
  await expect(page).toHaveURL(/#\/firewall$/);
  await expect(drawer).toBeHidden();
  // The account menu stays in the top bar on tablets.
  await expect(page.getByRole('banner').getByRole('button', { name: /root/ })).toBeVisible();
});
