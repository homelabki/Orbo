import AxeBuilder from '@axe-core/playwright';
import { expect, test, type Page } from '@playwright/test';
import { NAV_ITEMS } from '../src/routes/nav';

// Accessibility (#71): axe (WCAG 2.1 A + AA rules) on every screen of the demo build, in the light and
// the dark theme. Contrast comes from the tokens, so one viewport is enough; the mobile project skips.

const SCREENS = [...NAV_ITEMS.map((i) => i.id), 'clients/3C:22:FB:90:11:AE'];

async function scan(page: Page) {
  const r = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
  const found = r.violations.map(
    (v) =>
      `${v.id} (${v.impact}): ${v.help}\n  ${v.nodes.map((n) => `${n.target.join(' ')} ${n.any[0]?.message ?? ''}`).join('\n  ')}`,
  );
  expect(found, found.join('\n')).toEqual([]);
}

for (const theme of ['light', 'dark'] as const) {
  test.describe(`${theme} theme`, () => {
    test.beforeEach(async ({ page, isMobile }) => {
      test.skip(isMobile, 'contrast and names do not depend on the viewport');
      await page.emulateMedia({ colorScheme: theme, reducedMotion: 'reduce' });
    });

    test('sign-in screen', async ({ page }) => {
      await page.goto('./');
      await expect(page.getByRole('button', { name: 'Sign in' })).toBeVisible();
      await scan(page);
    });

    test('setup wizard, every step', async ({ page }) => {
      // The wizard opens where it was left (step 1 here); walk it with Next and scan each step.
      await page.goto('./#/setup');
      await page.getByLabel('Password', { exact: true }).fill('demo');
      await page.getByRole('button', { name: 'Sign in' }).click();
      const heading = page.getByRole('heading', { level: 1 });
      const next = page.getByRole('button', { name: /^Next: / });
      await expect(page.getByText('Step 1 of 8')).toBeVisible();
      const seen: string[] = [];
      for (let i = 0; i < 10; i++) {
        await page.waitForTimeout(500);
        await scan(page);
        seen.push((await heading.textContent()) ?? '');
        if (!(await next.isVisible())) break;
        await expect(next).toBeEnabled();
        await next.click();
        await expect(heading).not.toHaveText(seen.at(-1)!);
      }
      expect(seen.length).toBeGreaterThanOrEqual(8);
    });

    for (const screen of SCREENS) {
      test(screen, async ({ page }) => {
        await page.goto(`./#/${screen}`);
        await page.getByLabel('Password', { exact: true }).fill('demo');
        await page.getByRole('button', { name: 'Sign in' }).click();
        await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
        // Let the screen's data arrive (the mock answers within a few hundred ms).
        await page.waitForTimeout(800);
        await scan(page);
      });
    }
  });
}

test('component gallery: every component and state, both themes side by side', async ({ page, isMobile }) => {
  test.skip(isMobile, 'one viewport is enough');
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.goto('./?gallery');
  await expect(
    page.getByRole('region', { name: 'dark theme' }).getByRole('table', { name: 'Clients' }),
  ).toBeVisible();
  await scan(page);
});

test('dialogs and the search palette', async ({ page, isMobile }) => {
  test.skip(isMobile, 'one viewport is enough');
  await page.goto('./#/packages');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await page.getByRole('button', { name: 'Remove htop' }).click();
  await expect(page.getByRole('dialog', { name: 'Remove htop?' })).toBeVisible();
  await scan(page);
  await page.keyboard.press('Escape');
  await page.keyboard.press('Control+k');
  await expect(page.getByRole('dialog')).toBeVisible();
  await scan(page);
});

test('phone layout: dashboard and the navigation drawer', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'phone only');
  await page.goto('./#/dashboard');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  await page.waitForTimeout(800);
  await scan(page);
});
