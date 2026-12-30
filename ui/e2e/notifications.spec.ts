import { expect, test } from '@playwright/test';

// Notifications (#253) on the demo build: the saved ntfy topic is never shown back, Telegram set up
// and tested (a refused token shows why), quiet hours saved, the e-mail install card. The System
// group links to the screen.

async function signIn(page: import('@playwright/test').Page, path: string) {
  await page.goto(path);
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
}

test('set up Telegram, send tests, save quiet hours; secrets are never shown back', async ({ page }) => {
  await signIn(page, './#/notifications');
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Notifications');
  await expect(page.getByLabel('Send notifications')).toBeChecked();
  await expect(page.getByLabel('Topic')).toHaveValue('');
  await expect(page.getByLabel('Topic')).toHaveAttribute('placeholder', 'Saved');

  // ntfy is set up in the demo home: its test goes through.
  await page.getByRole('button', { name: 'Send a test' }).first().click();
  await expect(page.getByText('Test sent')).toBeVisible();

  // Telegram: a token the demo refuses, then a good one.
  await page.getByLabel('Send with Telegram').check();
  await page.getByLabel('Bot token').fill('123456:ABCDEFGHIJKLMNOPQRSTUVWX0000');
  await page.getByLabel('Chat ID').fill('42');
  await page.getByRole('button', { name: 'Send a test' }).nth(1).click();
  await expect(page.getByText('Telegram refused the bot token.').first()).toBeVisible();
  await expect(page.getByLabel('Bot token')).toHaveValue('');
  await expect(page.getByLabel('Bot token')).toHaveAttribute('placeholder', 'Saved');
  await page.getByLabel('Bot token').fill('123456:ABCDEFGHIJKLMNOPQRSTUVWXYZabc');
  await page.getByRole('button', { name: 'Send a test' }).nth(1).click();
  await expect(page.getByText('Check your Telegram chat with the bot.')).toBeVisible();

  // Quiet hours and the hourly limit.
  await page.getByLabel('From', { exact: true }).fill('23:30');
  await page.getByLabel('At most').selectOption('3');
  await page.getByRole('button', { name: 'Save' }).click();
  await expect(page.getByText('Notification settings saved.')).toBeVisible();
  await page.reload();
  await expect(page.getByLabel('From', { exact: true })).toHaveValue('23:30');
  await expect(page.getByLabel('At most')).toHaveValue('3');
  await expect(page.getByLabel('Bot token')).toHaveValue('');

  // E-mail needs msmtp: the install card.
  await expect(page.getByRole('button', { name: /Install msmtp/ })).toBeVisible();
});

test('weekly summary: choose the day, preview, saved', async ({ page }) => {
  await signIn(page, './#/notifications');
  await page.getByLabel('Send a weekly summary').check();
  await page.getByLabel('Day', { exact: true }).selectOption('sun');
  await page.getByLabel('Time', { exact: true }).fill('23:00');
  await expect(page.getByText('goes out when they end, at 07:00')).toBeVisible();
  await page.getByRole('button', { name: 'Preview' }).click();
  await expect(page.getByTestId('weekly-message')).toContainText('Last backup:');
  await page.reload();
  await expect(page.getByLabel('Day', { exact: true })).toHaveValue('sun');
});

test('the System group links to notifications', async ({ page, isMobile }) => {
  test.skip(isMobile, 'the sidebar is a drawer on phones');
  await signIn(page, './#/dashboard');
  await page.getByRole('navigation').getByRole('link', { name: 'Notifications' }).click();
  await expect(page).toHaveURL(/#\/notifications$/);
  await expect(page.getByLabel('Send notifications')).toBeVisible();
});
