import { expect, test, type Page } from '@playwright/test';

// Apps (#78) on the demo build: netifyd is on, today's apps with their devices, the 7-day totals,
// the local-only note, turning it off and on (empty until the first count).

async function start(page: Page) {
  await page.goto('./#/apps');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Apps');
}

test('today: apps busiest first, an app opens its devices', async ({ page }) => {
  await start(page);
  await expect(page.getByRole('heading', { name: /Netflix used the most today/ })).toBeVisible();
  const list = page.getByRole('list', { name: 'Apps today' });
  await expect(list.getByRole('button').first()).toContainText('Netflix');
  const youtube = list.getByRole('button', { name: /^YouTube/ });
  await youtube.click();
  await expect(youtube).toHaveAttribute('aria-expanded', 'true');
  const table = page.getByRole('table', { name: 'Devices that used YouTube today' });
  await expect(table.getByRole('row').nth(1)).toContainText('Living-room TV');
  await expect(table.getByRole('row')).toHaveCount(5);
  await expect(page.getByText('Stays on your router.')).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Last 7 days' })).toBeVisible();
});

test('off and on again: empty until the first count', async ({ page }) => {
  await start(page);
  const sw = page.getByRole('switch', { name: 'Recognise apps' });
  await expect(sw).toBeChecked();
  await sw.click();
  await expect(page.getByRole('heading', { name: 'Per-app traffic is off' }).first()).toBeVisible();
  await expect(sw).not.toBeChecked();
  await sw.click();
  await expect(sw).toBeChecked();
  await expect(page.getByText('Data appears a minute after turning it on.')).toBeVisible();
});

test('dark theme at phone width has no horizontal page scroll', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'dark' });
  await page.setViewportSize({ width: 360, height: 800 });
  await start(page);
  await expect(page.getByRole('heading', { name: /used the most today/ })).toBeVisible();
  await page.getByRole('button', { name: /^Netflix/ }).click();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
});
