import { expect, test } from '@playwright/test';

// Terminal (#202) on the demo build: the root-shell warning, the ttyd install card, then the demo's
// stand-in terminal with Close and Open again. The nav entry and search find it.

test('install ttyd, then the terminal opens; Close and open again', async ({ page }) => {
  await page.goto('./#/terminal');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Terminal');
  await expect(page.getByText('This is a root shell on the router')).toBeVisible();

  await page.getByRole('button', { name: /Install orbo-ttyd/ }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Install', exact: true }).click();
  const screen = page.getByRole('img', { name: 'Demo: no router behind this page' });
  await expect(screen).toBeVisible({ timeout: 15_000 });
  await expect(page.getByText('Open', { exact: true })).toBeVisible();
  await expect(page.getByText(/after 30 minutes without activity/)).toBeVisible();

  await page.getByRole('button', { name: 'Close' }).click();
  await expect(page.getByText('The terminal is closed')).toBeVisible();
  await expect(screen).toBeHidden();
  await page.getByRole('button', { name: 'Open the terminal' }).click();
  await expect(screen).toBeVisible();
  await page.getByRole('button', { name: 'Reconnect' }).click();
  await expect(screen).toBeVisible();
});

test('the System group links to the terminal', async ({ page, isMobile }) => {
  test.skip(isMobile, 'the sidebar is a drawer on phones');
  await page.goto('./#/dashboard');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await page.getByRole('navigation').getByRole('link', { name: 'Terminal' }).click();
  await expect(page).toHaveURL(/#\/terminal$/);
  await expect(page.getByText('This is a root shell on the router')).toBeVisible();
});
