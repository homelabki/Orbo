import { expect, test, type Page } from '@playwright/test';

// Settings (#64) on the demo build: password change, hostname through safe apply, Force HTTPS staged
// on Orbo's own instance, theme, quick toggles, About.

async function start(page: Page) {
  await page.goto('./#/settings');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Settings');
}

test('change the root password', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Change password' }).click();
  const dialog = page.getByRole('dialog', { name: 'Change the root password' });
  await dialog.getByLabel('New password').fill('copper-lantern-river-42');
  await dialog.getByLabel('Type it again').fill('copper-lantern-river-4');
  await expect(dialog.getByText('The two passwords are different')).toBeVisible();
  await dialog.getByLabel('Type it again').fill('copper-lantern-river-42');
  await dialog.getByRole('button', { name: 'Change password' }).click();
  await expect(page.getByText('Password changed')).toBeVisible();
});

test('rename the router → apply → keep', async ({ page }) => {
  await start(page);
  await page.getByRole('textbox', { name: 'Hostname' }).fill('gateway');
  await expect(page.getByText('Reachable as gateway.')).toBeVisible();
  await page.getByRole('button', { name: 'Save' }).first().click();
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(page.getByRole('textbox', { name: 'Hostname' })).toHaveValue('gateway');
});

test('Force HTTPS is staged, theme and quick toggles', async ({ page }) => {
  await start(page);
  await page.getByRole('switch', { name: /Force HTTPS/ }).click();
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('radio', { name: 'Dark' }).click();
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
  // Quick toggles (#204): saved on the router right away, and the dashboard shows the same ones.
  await page.getByRole('checkbox', { name: 'VPN server' }).uncheck();
  await expect(page.getByRole('checkbox', { name: 'VPN server' })).not.toBeChecked();
  await expect(page.getByText('No telemetry, no external calls.', { exact: false })).toBeVisible();
  await page.goto('./#/');
  await expect(page.getByRole('switch', { name: 'Ad blocking' })).toBeVisible();
  await expect(page.getByRole('switch', { name: 'VPN server' })).toHaveCount(0);
});

test('dark theme at phone width has no horizontal page scroll', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'dark' });
  await page.setViewportSize({ width: 360, height: 800 });
  await start(page);
  await expect(page.getByRole('heading', { name: /Sign-in, the router/ })).toBeVisible();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
});
