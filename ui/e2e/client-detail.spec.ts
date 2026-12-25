import { expect, test, type Page } from '@playwright/test';

// Client detail (#39) on the demo build: fixed IP and block through safe apply, rename, Wake-on-LAN.

async function start(page: Page, mac = '3C:22:FB:90:11:AE') {
  await page.goto(`./#/clients/${mac}`);
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('textbox', { name: 'Device name' })).toBeVisible();
}

test('fixed IP → review → apply → keep', async ({ page }) => {
  await start(page);
  const card = page.getByRole('region', { name: 'Fixed IP' });
  await card.getByLabel('IP address').fill('192.168.1.59');
  await card.getByRole('button', { name: 'Save' }).click();
  await expect(card.getByText('Not applied yet')).toBeVisible();
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(card.getByText('Not applied yet')).toBeHidden();
  await expect(card.getByLabel('IP address')).toHaveValue('192.168.1.59');
});

test('block, rename, and Wake-on-LAN is off for Wi-Fi', async ({ page }) => {
  await start(page);
  await expect(page.getByRole('button', { name: 'Wake this device' })).toBeDisabled();
  await page.getByRole('button', { name: 'Block this device' }).click();
  await expect(page.getByRole('region', { name: 'Access' }).getByText('Not applied yet')).toBeVisible();

  await page.getByRole('textbox', { name: 'Device name' }).fill('Tablet');
  await page.getByRole('button', { name: 'Rename' }).click();
  await expect(page.getByText('Renamed to Tablet')).toBeVisible();
  await page.getByRole('navigation', { name: 'Breadcrumb' }).getByRole('link', { name: 'Clients' }).click();
  await expect(page.getByRole('link', { name: /Tablet/ }).first()).toBeVisible();
});

test('wake a wired device', async ({ page }) => {
  await start(page, '00:11:32:8E:4F:02');
  await page.getByRole('button', { name: 'Wake this device' }).click();
  await expect(page.getByText('Wake-up packet sent to NAS')).toBeVisible();
});

// Wi-Fi quality per device (#355)
test('Wi-Fi quality: a sentence, signal and link rate over a day, moves; not on a wired device', async ({
  page,
}) => {
  await start(page);
  const card = page.getByRole('region', { name: 'Wi-Fi quality' });
  await expect(card.getByText(/usable signal/)).toBeVisible();
  await expect(card.getByText('5 GHz → 2.4 GHz')).toBeVisible();
  await card.getByRole('button', { name: 'Link rate' }).click();
  await expect(card.getByText('To the device')).toBeVisible();
  await page.goto('./#/clients/00:11:32:8E:4F:02');
  await expect(page.getByRole('textbox', { name: 'Device name' })).toHaveValue('NAS');
  await expect(card).toHaveCount(0);
});

// guided connection check (#357)
test('why isn’t it working, for a device: what explains it, then the Internet check', async ({ page }) => {
  // The demo pauses the Kids at night: Sunday 14:02 in Paris, and the clock runs from there.
  await page.clock.install({ time: Date.UTC(2026, 10, 22, 13, 2) });
  await start(page);
  const card = page.getByRole('region', { name: "Why isn't it working?" });
  await expect(card.getByText(/nothing here limits it|works now, but/)).toBeVisible();
  await card.getByRole('link', { name: 'Check the Internet connection' }).click();
  await expect(page.getByText('The Internet works', { exact: true })).toBeVisible({ timeout: 10_000 });
  await expect(page).toHaveURL(/#\/internet$/);
});
