import { expect, test, type Page } from '@playwright/test';

// Setup wizard frame (#21) on the demo build: stepper, Back / Next, reload, mesh node mode, Skip and re-run.
// The demo router is configured (orbo.main.configured = 1 in the mock), so Skip shows.

const heading = (page: Page) => page.getByRole('heading', { level: 1 });
const next = (page: Page) => page.getByRole('button', { name: /^Next: / });

async function signIn(page: Page, path = './#/setup') {
  await page.goto(path);
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
}

test('walk the steps from the keyboard and keep the place on reload', async ({ page, isMobile }) => {
  await signIn(page);
  await expect(heading(page)).toHaveText('Welcome to Orbo');
  await expect(page).toHaveTitle('Setup: Welcome · Orbo');
  await expect(page.getByText('Step 1 of 8')).toBeVisible();
  await expect(page.getByRole('button', { name: 'Back' })).toBeDisabled();

  await next(page).focus();
  await page.keyboard.press('Enter');
  await expect(heading(page)).toHaveText('Set the admin password');
  await expect(heading(page)).toBeFocused();
  await expect(page.getByText('Step 2 of 8')).toBeVisible();
  await next(page).click();
  await expect(heading(page)).toHaveText('What is each port for?');

  await page.reload();
  await expect(heading(page)).toHaveText('What is each port for?');
  await expect(page.getByText('Step 3 of 8')).toBeVisible();

  await page.getByRole('button', { name: 'Back' }).click();
  await expect(heading(page)).toHaveText('Set the admin password');
  if (!isMobile) {
    await page
      .getByRole('navigation', { name: 'Setup progress' })
      .getByRole('button', { name: /Welcome/ })
      .click();
    await expect(heading(page)).toHaveText('Welcome to Orbo');
  }
});

test('mesh node mode skips Port roles, Internet and LAN', async ({ page }) => {
  await signIn(page);
  await page.getByText('Mesh node', { exact: true }).click();
  await expect(page.getByText('Step 1 of 5')).toBeVisible();
  await next(page).click();
  await expect(next(page)).toHaveText('Next: Wi-Fi');
  await next(page).click();
  await expect(heading(page)).toHaveText('Name your Wi-Fi');
  await expect(page.getByText('Step 3 of 5')).toBeVisible();
});

test('Skip keeps the configuration and goes to the dashboard; re-run from search', async ({
  page,
  isMobile,
}) => {
  await signIn(page);
  await page.getByRole('button', { name: 'Skip, keep current configuration' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Dashboard');

  if (isMobile) await page.getByRole('banner').getByRole('button', { name: 'Search Orbo' }).click();
  else await page.keyboard.press('ControlOrMeta+k');
  await page
    .getByRole('dialog', { name: 'Search' })
    .getByRole('combobox', { name: 'Search Orbo' })
    .fill('re-run setup');
  await page.keyboard.press('Enter');
  await expect(heading(page)).toHaveText('Welcome to Orbo');
});

test('first access on a fresh install opens the wizard without Skip', async ({ page }) => {
  await page.goto('./#/clients');
  await page.evaluate(() =>
    (window as unknown as { __orboDemo: { firstRun(): void } }).__orboDemo.firstRun(),
  );
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(heading(page)).toHaveText('Welcome to Orbo');
  await expect(page).toHaveURL(/#\/setup$/);
  await expect(page.getByRole('button', { name: /^Skip/ })).toHaveCount(0);
});

test('fits 360 px with 44 px targets, light and dark', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'mobile only');
  await page.setViewportSize({ width: 360, height: 780 });
  await signIn(page);
  for (const scheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme: scheme });
    await expect(heading(page)).toHaveText('Welcome to Orbo');
    await expect(page.getByRole('button', { name: 'Skip, keep current configuration' })).toHaveText('Skip');
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
    ).toBeLessThanOrEqual(0);
    const small = await page
      .locator('.wizard')
      .locator('a:visible, button:visible, label:has(input)')
      .evaluateAll((els) =>
        els
          .map((el) => ({ el, r: el.getBoundingClientRect() }))
          .filter(({ r }) => r.height < 44 || r.width < 44)
          .map(({ el, r }) => `${el.textContent?.trim()} ${r.width}x${r.height}`),
      );
    expect(small).toEqual([]);
  }
});

// Step 7, system (#33): starts on the step through a saved draft, in a browser set to Zurich time.
test.describe('system step', () => {
  test.use({ timezoneId: 'Europe/Zurich' });

  test('name, time zone from the browser, update check off, theme', async ({ page, isMobile }) => {
    await page.addInitScript(() => {
      const key = 'orbo.setup.draft';
      if (!sessionStorage.getItem(key))
        sessionStorage.setItem(key, JSON.stringify({ mode: 'router', current: 'system', sections: {} }));
    });
    await signIn(page);
    await expect(heading(page)).toHaveText('Last details');

    const zone = page.getByRole('combobox', { name: 'Time zone' });
    await expect(zone).toHaveValue('Europe/Zurich');
    await expect(page.getByText('Detected from your browser')).toBeVisible();
    const updates = page.getByRole('switch', { name: 'Check for updates automatically' });
    await expect(updates).not.toBeChecked();
    await expect(page.getByText('Orbo never sends telemetry.')).toBeVisible();

    await zone.click();
    await zone.fill('new york');
    await expect(page.getByRole('option', { name: 'America/New York' })).toBeVisible();
    await page.keyboard.press('Enter');
    await expect(zone).toHaveValue('America/New York');
    await expect(page.getByText('Detected from your browser')).toBeHidden();

    const host = page.getByLabel('Router name');
    await host.fill('attic_ap');
    await expect(page.getByText(/Use letters, digits and hyphens only/)).toBeVisible();
    await expect(next(page)).toBeDisabled();
    await host.fill('attic-ap');
    await expect(next(page)).toBeEnabled();

    await updates.check();
    await page.getByRole('radio', { name: 'System' }).focus();
    await page.keyboard.press('ArrowRight');
    await page.keyboard.press('ArrowRight');
    await expect(page.getByRole('radio', { name: 'Dark' })).toBeFocused();
    await expect(page.getByRole('radio', { name: 'Dark' })).toHaveAttribute('aria-checked', 'true');
    await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
    await expect(page.getByText("orbo.main.update_check='1'")).toBeVisible();

    if (isMobile) {
      await page.setViewportSize({ width: 360, height: 780 });
      expect(
        await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
      ).toBeLessThanOrEqual(0);
      const small = await page
        .locator('.wizard main')
        .locator('a:visible, button:visible, label:has(input), summary')
        .evaluateAll((els) =>
          els
            .map((el) => ({ el, r: el.getBoundingClientRect() }))
            .filter(({ r }) => r.height < 44 || r.width < 44)
            .map(({ el, r }) => `${el.textContent?.trim()} ${r.width}x${r.height}`),
        );
      expect(small).toEqual([]);
    }

    await next(page).click();
    await expect(heading(page)).toHaveText('Review and apply');
    await page.reload();
    await page.getByRole('button', { name: 'Back' }).click();
    await expect(page.getByLabel('Router name')).toHaveValue('attic-ap');
    await expect(page.getByRole('combobox', { name: 'Time zone' })).toHaveValue('America/New York');
    await expect(page.getByRole('switch', { name: 'Check for updates automatically' })).toBeChecked();
  });
});
