import { expect, test, type Page } from '@playwright/test';

// Setup wizard frame (#21) on the demo build: stepper, Back / Next, reload, Skip and re-run.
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
  await expect(page.getByRole('button', { name: 'Back', exact: true })).toBeDisabled();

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

/* ── step 5, LAN (#31) ───────────────────────────────────────────────── */

async function openStep(page: Page, title: string) {
  await signIn(page);
  for (let i = 0; i < 8 && (await heading(page).textContent()) !== title; i++) {
    await expect(next(page)).toBeEnabled();
    const before = await heading(page).textContent();
    await next(page).click();
    await expect(heading(page)).not.toHaveText(before ?? '');
  }
  await expect(heading(page)).toHaveText(title);
}

test('LAN: a new router address warns about the reconnect and fixes the range', async ({ page }) => {
  await openStep(page, 'Set up your home network');
  await expect(page.getByText('No reconnect needed.')).toBeVisible();
  await expect(page.getByText('151 addresses')).toBeVisible();

  await page.getByLabel('Router address').fill('10.0.0.1');
  await page.getByLabel('Router address').blur();
  await expect(page.getByText('You will need to reconnect.')).toBeVisible();
  await expect(next(page)).toBeDisabled();
  await page.getByRole('button', { name: 'Use 10.0.0.100 – 10.0.0.250' }).click();
  await expect(page.getByLabel('First device address')).toHaveValue('10.0.0.100');

  const dns = page.getByRole('radio', { name: /encrypted DNS/ });
  await dns.focus();
  await page.keyboard.press('ArrowDown');
  await page.keyboard.press('ArrowDown');
  await expect(page.getByRole('radio', { name: /^Custom/ })).toBeFocused();
  await page.getByLabel('First server').fill('9.9.9.9');
  await next(page).click();
  await expect(heading(page)).toHaveText('Name your Wi-Fi');

  await page.getByRole('button', { name: 'Back' }).click();
  await expect(page.getByLabel('Router address')).toHaveValue('10.0.0.1');
  await expect(page.getByLabel('First server')).toHaveValue('9.9.9.9');
});

test('LAN fits 360 px with 44 px targets, light and dark', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'mobile only');
  await page.setViewportSize({ width: 360, height: 780 });
  await openStep(page, 'Set up your home network');
  await expect(page.getByLabel('Router address')).toBeVisible();
  for (const scheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme: scheme });
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
    ).toBeLessThanOrEqual(0);
    const small = await page
      .locator('.wizard main')
      .locator('button:visible, summary:visible, input:visible, select:visible')
      .evaluateAll((els) =>
        els
          .map((el) => ({ el, r: el.getBoundingClientRect() }))
          .filter(({ r }) => r.height < 44)
          .map(({ el, r }) => `${el.outerHTML.slice(0, 60)} ${r.width}x${r.height}`),
      );
    expect(small).toEqual([]);
  }
});

// Step 2, admin password (#23), on a fresh install (demo control `firstRun()`: no root password yet).
const KEY = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICDTLxiVhH57JaMO6RzPbWGsizRfuW2hDnB2P2f91rdY sam@laptop';

test('admin password: Next unlocks at Fair, keys only needs a valid key', async ({ page, isMobile }) => {
  await signIn(page);
  await page.evaluate(() =>
    (window as unknown as { __orboDemo: { firstRun(): void } }).__orboDemo.firstRun(),
  );
  await next(page).click();
  await expect(heading(page)).toHaveText('Set the admin password');
  await expect(next(page)).toBeDisabled();

  const pw = page.getByLabel('New password');
  const again = page.getByLabel('Type it again');
  await pw.fill('aaaaaaaaaaaa');
  await again.fill('aaaaaaaaaaaa');
  await expect(page.getByText('Weak', { exact: true })).toBeVisible();
  await expect(next(page)).toBeDisabled();

  await pw.fill('copper-lantern-river-42');
  await again.fill('copper-lantern-river-42');
  await expect(page.getByText('Good', { exact: true })).toBeVisible();
  await expect(page.getByText('Both passwords match.')).toBeVisible();
  await page.getByRole('button', { name: 'Show passwords' }).click();
  await expect(pw).toHaveAttribute('type', 'text');

  const keyOnly = page.getByRole('switch', { name: 'Allow SSH with keys only' });
  await keyOnly.focus();
  await page.keyboard.press('Space');
  await expect(keyOnly).not.toBeChecked();
  await expect(page.getByText('Add a valid key first')).toBeVisible();

  await page.getByLabel('Your SSH public key').fill(KEY);
  await expect(page.getByText('Key looks valid')).toBeVisible();
  await keyOnly.check();
  await expect(page.getByText('SSH will stop accepting the password')).toBeVisible();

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
          .filter(({ r }) => r.height < 44)
          .map(({ el, r }) => `${el.textContent?.trim()} ${r.width}x${r.height}`),
      );
    expect(small).toEqual([]);
  }

  await next(page).click();
  await expect(heading(page)).toHaveText('What is each port for?');
  await page.reload();
  await page.getByRole('button', { name: 'Back' }).click();
  await expect(page.getByLabel('New password')).toHaveValue('copper-lantern-river-42');
  await expect(page.getByRole('switch', { name: 'Allow SSH with keys only' })).toBeChecked();
});

// Step 7, system (#33): starts on the step through a saved draft, in a browser set to Zurich time.
test.describe('system step', () => {
  test.use({ timezoneId: 'Europe/Zurich' });

  test('name, time zone from the browser, update check off, theme', async ({ page, isMobile }) => {
    await page.addInitScript(() => {
      const key = 'orbo.setup.draft';
      if (!sessionStorage.getItem(key))
        sessionStorage.setItem(key, JSON.stringify({ current: 'system', sections: {} }));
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
