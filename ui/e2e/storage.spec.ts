import { expect, test, type Page } from '@playwright/test';

// USB & sharing (#77) on the demo build: the Photos drive shared over SMB, read only through safe
// apply, eject and mount again, and the minidlna install card, then the media server on.

async function start(page: Page) {
  await page.goto('./#/storage');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('USB & sharing');
}

async function applyAndKeep(page: Page) {
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
}

test('the Photos drive, shared over SMB; read only through safe apply', async ({ page }) => {
  await start(page);
  await expect(page.getByRole('heading', { name: '1 drive connected' })).toBeVisible();
  const drives = page.getByRole('list', { name: 'Connected drives' });
  await expect(drives).toContainText('Photos');
  await expect(drives).toContainText('exFAT');
  await expect(drives).toContainText('41.2 GB free of 64.0 GB');
  await expect(drives).toContainText('/mnt/sda1');

  const photos = page.locator('#smb').getByRole('group', { name: 'Photos' });
  await expect(photos.getByRole('switch', { name: 'Share on the network' })).toBeChecked();
  await expect(photos).toContainText('\\\\orbo-home\\Photos');
  await expect(photos).toContainText('smb://orbo-home.home.lan/Photos');
  const ro = photos.getByRole('switch', { name: 'Read only' });
  await expect(ro).not.toBeChecked();
  await ro.click();
  await applyAndKeep(page);
  await expect(photos.getByRole('switch', { name: 'Read only' })).toBeChecked();
});

test('eject shows the share as not connected; mount drives brings it back', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Eject Photos' }).click();
  await expect(page.getByText('Photos can be unplugged')).toBeVisible();
  await expect(page.getByRole('list', { name: 'Connected drives' })).toContainText('Not mounted');
  const orphans = page.getByRole('list', { name: 'Shares whose drive is not connected' });
  await expect(orphans).toContainText('Drive not connected');
  await expect(orphans.getByRole('button', { name: 'Remove the share Photos' })).toBeVisible();
  await page.getByRole('button', { name: 'Mount drives' }).click();
  await expect(page.getByText('Drives mounted')).toBeVisible();
  await expect(orphans).toBeHidden();
  await expect(page.getByRole('button', { name: 'Eject Photos' })).toBeVisible();
});

test('install minidlna, then turn the media server on', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: /Install minidlna/ }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Install', exact: true }).click();
  const sw = page.getByRole('switch', { name: 'Media server for TVs and consoles' });
  await expect(sw).toBeVisible({ timeout: 15_000 });
  await expect(page.getByText('see it as “orbo-home”')).toBeVisible();
  await sw.click();
  await applyAndKeep(page);
  await expect(sw).toBeChecked();
  const dirs = page.getByRole('group', { name: 'Drives it plays from' });
  await expect(dirs.getByRole('switch', { name: 'Photos' })).toBeChecked();

  // DLNA folders (#171): only the Videos folder.
  await dirs.getByRole('button', { name: 'Choose folders' }).click();
  const folders = dirs.getByRole('group', { name: 'Folders of Photos' });
  await folders.getByRole('checkbox', { name: 'Videos' }).check();
  await folders.getByRole('button', { name: 'Save' }).click();
  await applyAndKeep(page);
  await expect(dirs).toContainText('Folders: Videos');
});

test('an SMB user, and a share that asks for a password (#170)', async ({ page }) => {
  await start(page);
  const smb = page.locator('#smb');
  const ask = smb.getByRole('group', { name: 'Photos' }).getByRole('switch', { name: 'Ask for a password' });
  await expect(ask).toBeDisabled();
  await smb.getByLabel('User name').fill('anna');
  await smb.getByLabel('Password', { exact: true }).fill('short');
  await smb.getByRole('button', { name: 'Save user' }).click();
  await expect(smb.getByText('At least 8 characters.')).toBeVisible();
  await smb.getByLabel('Password', { exact: true }).fill('maple-harbor-7319');
  await smb.getByRole('button', { name: 'Save user' }).click();
  await expect(smb.getByRole('group', { name: 'Users' })).toContainText('anna');
  await ask.click();
  await applyAndKeep(page);
  await expect(ask).toBeChecked();
  await expect(smb.getByRole('button', { name: 'Remove the user anna' })).toBeVisible();
});

test('fits a phone', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'phones only');
  await start(page);
  const box = await page.getByRole('button', { name: 'Eject Photos' }).boundingBox();
  expect(box!.height).toBeGreaterThanOrEqual(44);
  const width = await page.evaluate(() => document.documentElement.scrollWidth);
  expect(width).toBeLessThanOrEqual(page.viewportSize()!.width);
});
