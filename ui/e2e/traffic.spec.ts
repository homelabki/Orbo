import { expect, test, type Page } from '@playwright/test';

// Traffic (#59) on the demo build: totals for 24 h and 30 days, networks adding up, top devices,
// the network filter, the history setting and the nlbwmon install card.

async function start(page: Page) {
  await page.goto('./#/traffic');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Traffic');
}

const gb = (s: string) => {
  const m = /([\d.]+) (GB|MB|TB)/.exec(s);
  if (!m) return NaN;
  return Number(m[1]) * (m[2] === 'TB' ? 1000 : m[2] === 'MB' ? 0.001 : 1);
};

test('24 hours: headline, networks add up to the total, top devices', async ({ page }) => {
  await start(page);
  await expect(
    page.getByRole('heading', { name: /58\.\d GB used in the last 24 hours, most of it at home/ }),
  ).toBeVisible();
  const nets = page.locator('.nets li');
  await expect(nets).toHaveCount(4);
  await expect(nets.last()).toContainText('Router itself');
  const values = await nets.locator('.end').allTextContents();
  const total = values.map(gb).reduce((a, b) => a + b, 0);
  expect(Math.abs(total - 58.2)).toBeLessThan(0.3);
  const table = page.getByRole('table');
  await expect(table.getByRole('row')).toHaveCount(11);
  await expect(table.getByRole('row').nth(1)).toContainText('Samsung-TV');
  await expect(page.getByRole('link', { name: /All \d+ devices/ })).toBeVisible();
});

test('30 days and the network filter', async ({ page }) => {
  await start(page);
  await page.getByRole('radio', { name: '30 days' }).click();
  await expect(page.getByRole('heading', { name: /used in the last 30 days/ })).toBeVisible();
  await expect(page.getByText('Last 30 days, per day')).toBeVisible();
  await page.getByRole('combobox', { name: 'Network' }).selectOption('guest');
  const rows = page.getByRole('table').getByRole('row');
  const n = await rows.count();
  for (let i = 1; i < n; i++) await expect(rows.nth(i)).toContainText('Guest');
});

test('history setting and the nlbwmon card', async ({ page }) => {
  await start(page);
  const sw = page.getByRole('switch', { name: 'Keep history after reboot' });
  await expect(sw).toBeChecked();
  await sw.click();
  await expect(page.getByText('History is kept in memory only')).toBeVisible();
  await expect(sw).not.toBeChecked();
  await expect(page.getByRole('button', { name: /Install/ }).first()).toBeVisible();
});

test('dark theme at phone width has no horizontal page scroll', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'dark' });
  await page.setViewportSize({ width: 360, height: 800 });
  await start(page);
  await expect(page.getByRole('heading', { name: /used in the last 24 hours/ })).toBeVisible();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
});
