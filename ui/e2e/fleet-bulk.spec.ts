import { expect, test, type Page } from '@playwright/test';

// Fleet bulk (#172) on the demo build: a Wi-Fi password and a firmware upgrade sent to Garage
// through its own safe apply and sysupgrade. Cabin never answers, so it cannot be picked.

async function start(page: Page) {
  await page.goto('./#/fleet');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  const garage = page.locator('article').filter({ hasText: 'Garage' });
  await garage.getByRole('button', { name: 'Sign in' }).click();
  await page.getByRole('dialog').getByLabel('Password').fill('garage-pw');
  await page.getByRole('dialog').getByRole('button', { name: 'Sign in' }).click();
  await expect(garage).toContainText('Signed in');
}

const fastForward = (page: Page, s: number) =>
  page.evaluate(
    (n) => (window as unknown as { __orboDemo: { fastForward(s: number): void } }).__orboDemo.fastForward(n),
    s,
  );

test('a Wi-Fi password for every signed-in router, kept after its checks pass', async ({ page }) => {
  await start(page);
  await expect(page.getByText('This router is not changed here')).toBeVisible();
  await page.getByRole('button', { name: 'Change a setting' }).click();
  const dialog = page.getByRole('dialog');
  await expect(dialog.getByRole('checkbox', { name: 'Garage' })).toBeChecked();
  await expect(dialog.getByRole('checkbox', { name: /Cabin/ })).toBeDisabled();
  await expect(dialog).toContainText('Sign in first');
  await dialog.getByLabel('Setting').selectOption('wifi-key');
  await dialog.getByLabel('Wi-Fi network name').fill('Orbo-Home');
  await dialog.getByLabel('New password').fill('short');
  await expect(dialog).toContainText('Use 8 to 63 characters.');
  await expect(dialog.getByRole('button', { name: 'Apply' })).toBeDisabled();
  await dialog.getByLabel('New password').fill('garage-new-pass');
  await dialog.getByRole('button', { name: 'Apply' }).click();
  const row = dialog.locator('li').filter({ hasText: 'Garage' });
  await expect(row).toContainText('Done', { timeout: 15_000 });
  await dialog.getByRole('button', { name: 'Done' }).click();
  await expect(dialog).toBeHidden();

  // The same password again: nothing to change.
  await page.getByRole('button', { name: 'Change a setting' }).click();
  await dialog.getByLabel('Setting').selectOption('wifi-key');
  await dialog.getByLabel('Wi-Fi network name').fill('Orbo-Home');
  await dialog.getByLabel('New password').fill('garage-new-pass');
  await dialog.getByRole('button', { name: 'Apply' }).click();
  await expect(row).toContainText('Already set', { timeout: 15_000 });
});

test('firmware: a wrong image is skipped, a good one installed and Garage comes back', async ({ page }) => {
  await start(page);
  const dialog = page.getByRole('dialog');

  await page.getByRole('button', { name: 'Upgrade firmware' }).click();
  await expect(dialog).toContainText('offline for several minutes');
  await expect(dialog.getByRole('button', { name: 'Upgrade' })).toBeDisabled();
  await dialog
    .getByLabel('Firmware file')
    .setInputFiles({ name: 'tiny.bin', mimeType: 'application/octet-stream', buffer: Buffer.alloc(1000) });
  await dialog.getByRole('button', { name: 'Upgrade' }).click();
  const row = dialog.locator('li').filter({ hasText: 'Garage' });
  await expect(row).toContainText('Skipped', { timeout: 15_000 });
  await expect(row).toContainText('does not fit');
  await dialog.getByRole('button', { name: 'Done' }).click();

  await page.getByRole('button', { name: 'Upgrade firmware' }).click();
  await dialog.getByLabel('Firmware file').setInputFiles({
    name: 'openwrt-sysupgrade.bin',
    mimeType: 'application/octet-stream',
    buffer: Buffer.alloc(1024 * 1024 + 100, 7),
  });
  await dialog.getByRole('button', { name: 'Upgrade' }).click();
  await expect(row).toContainText('Restarting', { timeout: 30_000 });
  await expect(dialog).toContainText('keep this page open');
  await expect(row).toContainText('Offline while it installs', { timeout: 15_000 });
  await fastForward(page, 200);
  await expect(row).toContainText('Back online', { timeout: 15_000 });
  await dialog.getByRole('button', { name: 'Done' }).click();
  // Its sessions went away with the restart.
  await expect(page.locator('article').filter({ hasText: 'Garage' })).toContainText('Signed out');
});
