import { expect, test, type Page } from '@playwright/test';

// Routers (#79) on the demo build: this router first, Garage (signs in with any password but
// "wrong") and Cabin (unreachable), add / rename / remove, and the "Let another Orbo router show
// this one" switch staged through safe apply.

async function start(page: Page) {
  await page.goto('./#/fleet');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Routers');
}

const card = (page: Page, name: string) => page.locator('article').filter({ hasText: name });

test('this router first, Garage signed out, Cabin unreachable', async ({ page }) => {
  await start(page);
  const articles = page.locator('article');
  await expect(articles).toHaveCount(3);
  await expect(articles.first()).toContainText('This router');
  await expect(articles.first()).toContainText('Orbo Demo AX3000');
  await expect(articles.first()).toContainText('You are here');
  await expect(card(page, 'Garage')).toContainText('Signed out');
  await expect(card(page, 'Cabin')).toContainText('Unreachable');
  await expect(card(page, 'Cabin')).toContainText('It does not answer');
  await expect(card(page, 'Garage').getByRole('link', { name: 'Open' })).toHaveAttribute(
    'href',
    /^http:\/\/192\.168\.1\.2:8888\/$/,
  );
  await expect(page.getByRole('heading', { name: '2 other Orbo routers · 0 signed in' })).toBeVisible();
});

test('sign in to Garage: wrong password, then its overview; sign out again', async ({ page }) => {
  await start(page);
  const garage = card(page, 'Garage');
  await garage.getByRole('button', { name: 'Sign in' }).click();
  const dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Sign in to Garage');
  await dialog.getByLabel('Password').fill('wrong');
  await dialog.getByRole('button', { name: 'Sign in' }).click();
  await expect(dialog).toContainText('Wrong password');
  await dialog.getByLabel('Password').fill('garage-pw');
  await dialog.getByRole('button', { name: 'Sign in' }).click();
  await expect(dialog).toBeHidden();
  await expect(garage).toContainText('Signed in');
  await expect(garage).toContainText('Orbo Demo AX1800');
  await expect(garage).toContainText('OpenWrt 25.12.0');
  await expect(garage).toContainText(/Devices online\s*3/);
  await expect(garage).toContainText('Online');
  await expect(garage).toContainText('Last seen just now');
  await expect(page.getByRole('heading', { name: '2 other Orbo routers · 1 signed in' })).toBeVisible();

  // The session is kept in this tab: a reload stays signed in.
  await page.reload();
  await expect(card(page, 'Garage')).toContainText('Signed in');

  await card(page, 'Garage').getByRole('button', { name: 'Sign out' }).click();
  await expect(card(page, 'Garage')).toContainText('Signed out');
});

test('add, rename and remove a router', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Add router' }).first().click();
  const dialog = page.getByRole('dialog');
  await dialog.getByLabel('Address').fill('192.168.1.2');
  await dialog.getByRole('button', { name: 'Add router' }).click();
  await expect(dialog).toContainText('already in the list');
  await dialog.getByLabel('Address').fill('http://office');
  await dialog.getByRole('button', { name: 'Add router' }).click();
  await expect(dialog).toContainText('not an address');
  await dialog.getByLabel('Address').fill('Office.lan');
  await dialog.getByLabel('Name').fill('Office');
  await dialog.getByRole('button', { name: 'Add router' }).click();
  await expect(dialog).toBeHidden();
  await expect(page.locator('article')).toHaveCount(4);
  await expect(card(page, 'Office')).toContainText('office.lan');
  await expect(card(page, 'Office')).toContainText('Unreachable');

  await card(page, 'Office').getByRole('button', { name: 'Rename' }).click();
  await page.getByRole('dialog').getByLabel('Name').fill('Study');
  await page.getByRole('dialog').getByRole('button', { name: 'Save' }).click();
  await expect(card(page, 'Study')).toBeVisible();

  await card(page, 'Study').getByRole('button', { name: 'Remove' }).click();
  await expect(page.getByRole('dialog')).toContainText('Remove Study?');
  await page.getByRole('dialog').getByRole('button', { name: 'Remove' }).click();
  await expect(page.locator('article')).toHaveCount(3);
});

test('let another Orbo router show this one: staged through safe apply', async ({ page }) => {
  await start(page);
  const toggle = page.getByRole('switch', { name: 'Let another Orbo router show this one' });
  await expect(toggle).not.toBeChecked();
  await expect(page.getByText('so keep a strong password')).toBeVisible();
  await toggle.click();
  await expect(page.getByText('Change ready')).toBeVisible();
  await expect(toggle).toBeChecked();
  await expect(page.getByText('On: keep a strong root password')).toBeVisible();
});
