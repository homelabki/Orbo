import { expect, test, type Page } from '@playwright/test';

// QoS / SQM (#60) on the demo build: the smart queue, bufferbloat before/after, a speed test,
// and a shaped-speed change through safe apply.

async function start(page: Page) {
  await page.goto('./#/qos');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('QoS / SQM');
}

test('shows the smart queue, the grade and the recent tests', async ({ page }) => {
  await start(page);
  await expect(page.getByRole('heading', { name: /Smart queue is on/ })).toBeVisible();
  await expect(page.getByText('Grade A under load')).toBeVisible();
  await expect(page.getByRole('switch', { name: /Smart queue \(SQM\)/ })).toBeChecked();
  await expect(page.getByLabel('Download', { exact: true })).toHaveValue('900');
  await expect(page.getByText(/When .* takes over, Orbo shapes it at 285 \/ 28 Mbps/)).toBeVisible();
  await expect(page.getByText('+4 ms', { exact: true })).toBeVisible();
  await expect(page.getByRole('table').getByRole('row')).toHaveCount(6);
});

test('change the shaped download speed → apply → keep', async ({ page }) => {
  await start(page);
  await page.getByLabel('Download', { exact: true }).fill('850');
  await page.getByRole('button', { name: 'Save' }).click();
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(page.getByLabel('Download', { exact: true })).toHaveValue('850');
});

test('runs a speed test', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Run speed test' }).click();
  await expect(page.getByRole('button', { name: 'Stop test' })).toBeVisible();
  await page.getByRole('button', { name: 'Stop test' }).click();
  await expect(page.getByRole('button', { name: 'Run speed test' })).toBeVisible();
});

test('dark theme at phone width has no horizontal page scroll', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'dark' });
  await page.setViewportSize({ width: 360, height: 800 });
  await start(page);
  await expect(page.getByRole('heading', { name: /Smart queue is on/ })).toBeVisible();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
});
