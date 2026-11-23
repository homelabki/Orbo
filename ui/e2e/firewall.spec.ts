import { expect, test, type Page } from '@playwright/test';

// Firewall zones and rules (#49) on the demo build: zones, matrix, zone rules through safe apply, lockout warning.

async function start(page: Page) {
  await page.goto('./#/firewall');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Firewall');
}

test('shows the zones, who can reach whom and the rules', async ({ page }) => {
  await start(page);
  await expect(page.getByRole('heading', { name: /Your network is protected\./ })).toBeVisible();
  const tiles = page.getByRole('list', { name: 'Zones' });
  for (const z of ['Internet', 'Home', 'Guest', 'Smart home']) await expect(tiles).toContainText(z);
  await expect(page.getByText('Guest → Home: blocked.')).toBeVisible();
  const table = page.getByRole('table', { name: /Traffic allowed from each zone/ });
  await expect(table.getByRole('row', { name: /^Internet/ })).toContainText('Forwards only');
  await expect(page.getByRole('list', { name: 'Traffic rules' })).toContainText('Kids school nights');
  await expect(page.getByRole('link', { name: /Edit in LuCI/ })).toHaveAttribute('target', '_blank');
  await page.getByText('Advanced details').click();
  await expect(page.getByText("option name 'guest'")).toBeVisible();
});

test('let Guest reach Smart home → review → apply → keep', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Change zone rules' }).click();
  const dialog = page.getByRole('dialog', { name: 'Change zone rules' });
  const sw = dialog
    .getByRole('group', { name: /From Guest/ })
    .getByRole('switch', { name: 'Can reach Smart home' });
  await sw.focus();
  await page.keyboard.press('Space');
  await expect(sw).toBeChecked();
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toBeHidden();

  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  const row = page.getByRole('table', { name: /Traffic allowed/ }).getByRole('row', { name: /^Guest/ });
  // Columns: Internet, VPN client (#54), Home, Guest, Smart home, VPN.
  await expect(row.getByRole('cell').nth(4)).toHaveText('Allowed');
});

test('warns before blocking router access from Home', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Edit Home' }).click();
  const dialog = page.getByRole('dialog', { name: 'Home policies' });
  await dialog.getByLabel('Access to the router').selectOption('REJECT');
  await expect(dialog.getByText(/can cut this browser off/)).toBeVisible();
  await expect(dialog.getByRole('button', { name: 'Save anyway' })).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(dialog).toBeHidden();
});

test('dark theme', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'dark' });
  await start(page);
  await expect(page.getByRole('heading', { name: 'Zone matrix' })).toBeVisible();
  const bg = await page.evaluate(() => getComputedStyle(document.body).backgroundColor);
  expect(bg).not.toBe('rgb(255, 255, 255)');
});

test('touch targets are at least 44 px on phones', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'phones only');
  await start(page);
  for (const name of ['Change zone rules', 'Edit Home', 'Edit Guest']) {
    const box = await page.getByRole('button', { name }).boundingBox();
    expect(box!.height).toBeGreaterThanOrEqual(44);
  }
  const width = await page.evaluate(() => document.documentElement.scrollWidth);
  expect(width).toBeLessThanOrEqual(page.viewportSize()!.width);
});
