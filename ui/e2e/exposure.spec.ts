import { expect, test, type Page } from '@playwright/test';

// What's open (#396) on the demo build: the list with its opinions, and closing one through safe apply.

async function start(page: Page) {
  await page.goto('./#/exposure');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText("What's open");
}

test('lists what is open and closes a port forward → apply → keep', async ({ page }) => {
  await start(page);
  await expect(page.getByRole('heading', { name: '1 opening is worth a look' })).toBeVisible();
  const list = page.getByRole('list', { name: 'Openings' });
  for (const name of ['Minecraft server', 'NAS photos', 'Home VPN server (WireGuard)', 'Tailscale'])
    await expect(list.getByText(name, { exact: true })).toBeVisible();
  await expect(page.getByText('Public address').first()).toBeVisible();
  await page.getByText('Turned off (1)').click();
  await expect(page.getByText('Old camera')).toBeVisible();

  await page.getByRole('button', { name: 'Close Minecraft server' }).click();
  await expect(page.getByText(/what you closed is still open/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(list.getByText('Minecraft server')).toBeHidden();
  await expect(page.getByText('Turned off (2)')).toBeVisible();
});

test('fits a phone, with large enough buttons', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'phones only');
  await start(page);
  const box = await page.getByRole('button', { name: 'Close NAS photos' }).boundingBox();
  expect(box!.height).toBeGreaterThanOrEqual(44);
  const width = await page.evaluate(() => document.documentElement.scrollWidth);
  expect(width).toBeLessThanOrEqual(page.viewportSize()!.width);
});
