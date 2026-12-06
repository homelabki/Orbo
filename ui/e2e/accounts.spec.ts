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

// family (#263): the demo's `family` account sees only the parental groups with Pause / Resume.
test('a family account only pauses and resumes the parental groups', async ({ page }) => {
  await page.clock.setFixedTime(Date.UTC(2026, 10, 22, 13, 2)); // Sun 14:02 Paris: the Kids are online
  await signIn(page, 'family', 'harbor-kids-7319', './#/wifi');
  await expect(page.getByRole('heading', { name: 'Internet pauses' })).toBeVisible();
  // A deep link elsewhere: not available, no navigation at all.
  await expect(page.getByText('Not available for this account')).toBeVisible();
  await expect(page.getByRole('navigation')).toHaveCount(0);
  await page.getByRole('link', { name: 'Back to pauses' }).click();

  const card = page.getByRole('region', { name: 'Kids' });
  await expect(card.getByText('Online')).toBeVisible();
  await card.getByRole('button', { name: 'Pause now' }).click();
  await expect(card.getByText('Paused', { exact: true })).toBeVisible();
  await expect(card.getByText('Paused until you resume. Schedules still apply after that.')).toBeVisible();
  // At once: no safe-apply review or pending pill.
  await expect(page.getByRole('dialog')).toHaveCount(0);
  await card.getByRole('button', { name: 'Resume' }).click();
  await expect(card.getByRole('button', { name: 'Pause now' })).toBeVisible();

  await page.getByRole('button', { name: 'Log out' }).click();
  await expect(page.getByRole('button', { name: 'Sign in' })).toBeVisible();
});

test('root gives an account the Family role', async ({ page }) => {
  await signIn(page, 'root', 'demo');
  const card = page.getByRole('region', { name: 'Accounts' });
  await expect(card.locator('[data-account="family"]').getByText('Family', { exact: true })).toBeVisible();
  await card.locator('[data-account="viewer"]').getByRole('button', { name: 'Edit' }).click();
  const dialog = page.getByRole('dialog');
  await dialog.getByRole('radio', { name: 'Family' }).click();
  await expect(dialog.getByText('Can only pause and resume the parental control groups.')).toBeVisible();
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(card.locator('[data-account="viewer"]').getByText('Family', { exact: true })).toBeVisible();
});
