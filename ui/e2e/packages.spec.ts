import { expect, test, type Page } from '@playwright/test';

// Packages (#67) on the demo build: summary with feeds and flash, Orbo features, updates, search and
// install from the feeds, removal confirmed and run as a job.

async function start(page: Page) {
  await page.goto('./#/packages');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Packages');
}

test('summary, features and updates', async ({ page }) => {
  await start(page);
  await expect(page.getByRole('heading', { name: /packages installed, 3 updates ready/ })).toBeVisible();
  await expect(page.getByRole('region', { name: 'Package summary' })).toContainText('Orbo');
  await expect(page.getByRole('link', { name: 'Open Dual WAN' })).toBeVisible();
  await expect(page.getByRole('button', { name: /Install, / }).first()).toBeVisible();
  await page.getByRole('radio', { name: 'Updates (3)' }).click();
  await expect(page.getByRole('button', { name: 'Update mwan3' })).toBeVisible();
  // mesh (#250): the mesh Wi-Fi package is an optional feature now, never installed by orbo itself.
  await expect(page.getByText(/usteer/)).toHaveCount(0);
});

test('search the feeds and install a package', async ({ page }) => {
  await start(page);
  await page.getByRole('radio', { name: 'Available' }).click();
  await expect(page.getByText('Type at least 2 letters to search the feeds.')).toBeVisible();
  await page.getByRole('textbox', { name: 'Search packages' }).fill('nano');
  await page.getByRole('button', { name: 'Install nano' }).click();
  await expect(page.getByRole('heading', { name: 'Installing nano' })).toBeVisible();
  await expect(page.getByText('nano installed')).toBeVisible({ timeout: 15_000 });
});

test('remove asks first and orbo cannot be removed', async ({ page }) => {
  await start(page);
  // The list first (a count of 0 also passes while it loads); exact: "Remove orbo-tailscale" exists.
  await expect(page.getByRole('button', { name: 'Remove htop' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Remove orbo', exact: true })).toHaveCount(0);
  await page.getByRole('button', { name: 'Remove htop' }).click();
  const dialog = page.getByRole('dialog', { name: 'Remove htop?' });
  await dialog.getByRole('button', { name: 'Remove' }).click();
  await expect(page.getByRole('heading', { name: 'Removing htop' })).toBeVisible();
  await expect(page.getByText('htop removed')).toBeVisible({ timeout: 15_000 });
});

test('dark theme at phone width has no horizontal page scroll', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'dark' });
  await page.setViewportSize({ width: 360, height: 800 });
  await start(page);
  await expect(page.getByRole('heading', { name: /packages installed/ })).toBeVisible();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
});

test('installing an optional feature asks first and shows its size (#48)', async ({ page }) => {
  await start(page);
  const row = page.getByRole('listitem').filter({ hasText: 'Traffic per device' });
  await row.getByRole('button', { name: /Install, / }).click();
  const dialog = page.getByRole('dialog', { name: 'Install nlbwmon?' });
  await expect(dialog).toContainText('184 KB');
  await dialog.getByRole('button', { name: 'Cancel' }).click();
  await expect(dialog).toHaveCount(0);
  await row.getByRole('button', { name: /Install, / }).click();
  await page
    .getByRole('dialog', { name: 'Install nlbwmon?' })
    .getByRole('button', { name: 'Install' })
    .click();
  await expect(page.getByText('nlbwmon installed')).toBeVisible({ timeout: 15_000 });
  await expect(row.getByRole('link', { name: 'Open Traffic per device' })).toBeVisible();
});

// install space (#210): installs that would fill the flash to 90% ask first; ones that do not fit are blocked.
test('warns before an install that fills the storage, blocks one that does not fit', async ({ page }) => {
  await start(page);
  await page.getByRole('radio', { name: 'Available' }).click();
  const search = page.getByRole('textbox', { name: 'Search packages' });
  await search.fill('node');
  await page.getByRole('button', { name: 'Install node' }).click();
  const blocked = page.getByRole('dialog', { name: 'Install node?' });
  await expect(blocked).toContainText('Not enough free storage');
  await expect(blocked.getByRole('button', { name: 'Install', exact: true })).toHaveCount(0);
  await blocked.getByRole('button', { name: 'Got it' }).click();
  await expect(blocked).toHaveCount(0);

  await search.fill('python3');
  await page.getByRole('button', { name: 'Install python3' }).click();
  const warn = page.getByRole('dialog', { name: 'Install python3?' });
  await expect(warn).toContainText(/Storage will be 9\d% full/);
  await expect(warn).toContainText('Free afterwards');
  await warn.getByRole('button', { name: 'Install anyway' }).click();
  await expect(page.getByRole('heading', { name: 'Installing python3' })).toBeVisible();
  await expect(page.getByText('python3 installed')).toBeVisible({ timeout: 15_000 });
});
