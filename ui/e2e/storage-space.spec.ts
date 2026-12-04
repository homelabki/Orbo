import { expect, test, type Page } from '@playwright/test';

// install space (#251) on the demo build: the Space for apps card on USB & sharing. The demo router has
// free LEBs on its firmware UBI device and an unused backup firmware slot, and the Photos drive.

async function start(page: Page) {
  await page.goto('./#/storage');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('USB & sharing');
}

async function installFrom(page: Page, pkg: string) {
  await page.getByRole('button', { name: new RegExp(`Install ${pkg}`) }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Install', exact: true }).click();
}

test('the flash report: what is left alone, and the free flash offer', async ({ page }) => {
  await start(page);
  const card = page.locator('#space');
  await expect(card.getByText('Space for apps', { exact: true })).toBeVisible();
  await expect(card).toContainText("Packages and settings are stored on the router's flash.");
  await expect(card).toContainText("153 MB of the router's flash is not used.");
  await expect(card).toContainText('A second firmware slot is not used by OpenWrt.');
  await card.getByText('What Orbo found on the flash').click();
  const parts = card.getByRole('table', { name: 'Flash partitions' });
  await expect(parts.getByRole('row', { name: /0:ART/ })).toContainText('Wi-Fi calibration');
  await expect(parts.getByRole('row', { name: /rootfs_1/ })).toContainText('Backup firmware');
  await expect(parts.getByRole('row', { name: /rootfs_1/ })).toContainText('Not used, left alone');
  await expect(parts.getByRole('row', { name: /^rootfs / })).toContainText('In use (ubi0)');
  await expect(card.getByRole('list', { name: 'Volumes of ubi0' })).toContainText('rootfs_data');
});

test('free flash: install ubi-utils, confirm, the job, then restart', async ({ page }) => {
  await start(page);
  const card = page.locator('#space');
  await card.getByRole('button', { name: 'Use 153 MB of free flash' }).click();
  await installFrom(page, 'ubi-utils');
  await card.getByRole('button', { name: 'Continue with 153 MB' }).click({ timeout: 15_000 });
  const dialog = page.getByRole('dialog', { name: 'Use the free flash for apps?' });
  await expect(dialog).toContainText('Nothing else on the flash is changed.');
  await dialog.getByRole('button', { name: 'Use free flash' }).click();
  await expect(card.getByText('Setting up the extra space…')).toBeVisible();
  await expect(card.getByText('Ready: restart to use the extra flash volume')).toBeVisible({
    timeout: 15_000,
  });
  await card.getByRole('button', { name: 'Restart now' }).click();
  await expect(page.getByText('The router is restarting')).toBeVisible();
});

test('a drive: erase confirmation, pending, then cancel', async ({ page }) => {
  await start(page);
  const card = page.locator('#space');
  await card.getByRole('button', { name: 'Use Photos for apps' }).click();
  await installFrom(page, 'e2fsprogs');
  await card.getByRole('button', { name: 'Continue with Photos' }).click({ timeout: 15_000 });
  const dialog = page.getByRole('dialog', { name: 'Erase Photos and use it for apps?' });
  await expect(dialog).toContainText('Everything on Photos is erased: it is formatted as ext4.');
  await expect(dialog).toContainText('Keep it plugged in.');
  await expect(dialog).toContainText(
    'To undo: Stop using it on this screen, or unplug the drive and restart.',
  );
  const go = dialog.getByRole('button', { name: 'Erase and use Photos' });
  await expect(go).toBeDisabled();
  await dialog.getByLabel('I understand that everything on Photos is erased').check();
  await go.click();
  await expect(card.getByText(/Ready: restart to use the drive/)).toBeVisible({ timeout: 15_000 });
  await card.getByRole('button', { name: 'Cancel' }).click();
  await expect(card.getByRole('button', { name: 'Use 153 MB of free flash' })).toBeVisible();
});
