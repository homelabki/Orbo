import { expect, test, type Page } from '@playwright/test';

// accounts (#257) on the demo build: root adds a read-only account in Settings › Accounts, then that
// account signs in and sees everything greyed out (banner, switches, primary buttons, no Add).

async function signIn(page: Page, user: string, password: string, path = './#/settings') {
  await page.goto(path);
  await page.getByLabel('User', { exact: true }).fill(user);
  await page.getByLabel('Password', { exact: true }).fill(password);
  await page.getByRole('button', { name: 'Sign in' }).click();
}

test('root adds a read-only account, which can look but not change', async ({ page, isMobile }) => {
  await signIn(page, 'root', 'demo');
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Settings');
  const card = page.getByRole('region', { name: 'Accounts' });
  await expect(card.getByText('viewer')).toBeVisible();
  await card.getByRole('button', { name: 'Add account' }).click();
  const dialog = page.getByRole('dialog', { name: 'Add an account' });
  await dialog.getByLabel('User name').fill('maya');
  await dialog.getByLabel('New password').fill('copper-lantern-river-42');
  await dialog.getByLabel('Type it again').fill('copper-lantern-river-42');
  await dialog.getByRole('button', { name: 'Add account' }).click();
  await expect(page.getByText('maya added')).toBeVisible();
  await expect(card.locator('[data-account="maya"]').getByText('Read-only')).toBeVisible();

  // Sign out, sign in as maya.
  if (isMobile) {
    await page.getByRole('button', { name: 'Open menu' }).click();
    await page.getByRole('dialog', { name: 'Main' }).getByRole('button', { name: 'Log out' }).click();
  } else {
    await page.getByRole('button', { name: /Account and theme/ }).click();
    await page.getByRole('button', { name: 'Log out' }).click();
  }
  await page.getByLabel('User', { exact: true }).fill('maya');
  await page.getByLabel('Password', { exact: true }).fill('copper-lantern-river-42');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByText('Signed in as maya: read-only')).toBeVisible();
  await expect(card.locator('[data-account="maya"]').getByText('You')).toBeVisible();
  await expect(card.getByRole('button', { name: 'Add account' })).toHaveCount(0);
  await expect(page.getByRole('switch', { name: /Force HTTPS/ })).toBeDisabled();
  await expect(page.getByRole('button', { name: 'Save' }).first()).toBeDisabled();

  await page.goto('./#/');
  await expect(page.getByRole('switch', { name: 'Ad blocking' })).toBeDisabled();
});

test('a wrong password for another account is refused', async ({ page }) => {
  await signIn(page, 'viewer', 'demo', './#/');
  await expect(page.getByText('Wrong user name or password.')).toBeVisible();
});
