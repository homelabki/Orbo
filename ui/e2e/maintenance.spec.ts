import { expect, test, type Page } from '@playwright/test';

// Maintenance (#65) on the demo build: backup download, restore through safe apply, firmware upload
// checked before flashing, the scheduled restart, and the factory reset behind a typed word.

async function start(page: Page) {
  await page.goto('./#/maintenance');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Maintenance');
}

// A tiny gzip stream (an empty .tar.gz is fine for the demo, which only checks the magic bytes).
const gzip = Buffer.from('H4sIAAAAAAAAA+3BAQ0AAADCoPdPbQ8HFAAAAAAAAAAAAAD4GwSb6dEAKAAA', 'base64');

test('download a backup and restore one', async ({ page }) => {
  await start(page);
  const download = page.waitForEvent('download');
  await page.getByRole('button', { name: 'Download backup' }).click();
  expect((await download).suggestedFilename()).toMatch(/^backup-orbo-home-\d{4}-\d{2}-\d{2}\.tar\.gz$/);
  await expect(page.getByText('Backup saved to your computer')).toBeVisible();

  await page
    .locator('input[type=file]')
    .first()
    .setInputFiles({ name: 'backup.tar.gz', mimeType: 'application/gzip', buffer: gzip });
  await expect(page.getByText(/settings files ready to restore/)).toBeVisible();
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
});

test('a file that is not a backup is refused', async ({ page }) => {
  await start(page);
  await page
    .locator('input[type=file]')
    .first()
    .setInputFiles({ name: 'notes.tar.gz', mimeType: 'text/plain', buffer: Buffer.from('hello') });
  await expect(page.getByText('This file is not a backup (.tar.gz from Orbo or LuCI).')).toBeVisible();
});

test('firmware is checked before it can be installed', async ({ page }) => {
  await start(page);
  const install = page.getByRole('button', { name: 'Install', exact: true });
  await expect(install).toBeDisabled();
  // Too small to be an image: the check refuses it.
  await page
    .locator('input[type=file]')
    .nth(1)
    .setInputFiles({ name: 'tiny.bin', mimeType: 'application/octet-stream', buffer: Buffer.alloc(1000, 1) });
  await expect(page.getByText('This image does not fit this router')).toBeVisible();
  await expect(install).toBeDisabled();
  await page
    .locator('input[type=file]')
    .nth(1)
    .setInputFiles({
      name: 'openwrt-sysupgrade.bin',
      mimeType: 'application/octet-stream',
      buffer: Buffer.alloc(1_200_000, 7),
    });
  await expect(page.getByText('Image checked: it fits this router')).toBeVisible();
  await install.click();
  const dialog = page.getByRole('dialog', { name: 'Install the new firmware?' });
  await expect(dialog.getByText(/Your settings are kept/)).toBeVisible();
  await dialog.getByRole('button', { name: 'Install and restart' }).click();
  await expect(page.getByText('Installing the new firmware').first()).toBeVisible();
});

test('scheduled restart and factory reset confirmation', async ({ page }) => {
  await start(page);
  const restart = page.getByRole('region', { name: 'Scheduled restart' });
  await restart.getByRole('combobox', { name: 'Day' }).selectOption('wed');
  await restart.getByRole('button', { name: 'Save' }).click();
  await expect(page.getByText('Restart schedule saved')).toBeVisible();
  await expect(page.getByText(/Next restart: Wed/)).toBeVisible();

  await page.getByRole('button', { name: 'Factory reset' }).click();
  const dialog = page.getByRole('dialog', { name: 'Erase everything?' });
  const erase = dialog.getByRole('button', { name: 'Erase and restart' });
  await expect(erase).toBeDisabled();
  await dialog.getByLabel(/Type "reset" to confirm/).fill('reset');
  await expect(erase).toBeEnabled();
  await page.keyboard.press('Escape');
});

test('dark theme at phone width has no horizontal page scroll', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'dark' });
  await page.setViewportSize({ width: 360, height: 800 });
  await start(page);
  await expect(page.getByRole('heading', { name: /running for/ })).toBeVisible();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
});

// backups (#255): the automatic backups card: history, compare, restore through safe apply, settings.
test('automatic backups: compare and restore a copy', async ({ page }) => {
  await start(page);
  const card = page.getByRole('region', { name: 'Automatic backups' });
  const history = card.getByRole('list', { name: 'History' });
  await expect(history.getByRole('listitem')).toHaveCount(3);
  await expect(history.getByText('Before: Port forwarding')).toBeVisible();

  await history.getByRole('listitem').nth(1).getByRole('button', { name: 'Compare' }).click();
  const dialog = page.getByRole('dialog');
  await expect(dialog.getByText('/etc/config/wireless')).toBeVisible();
  await expect(dialog.getByText('guest_2g.ssid:')).toBeVisible();
  await dialog.getByRole('button', { name: 'Restore' }).click();
  await page.getByRole('button', { name: 'Prepare the restore' }).click();
  await expect(page.getByText(/settings files ready to restore/)).toBeVisible();
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
});

test('automatic backups: back up now and a remote copy with encryption', async ({ page }) => {
  await start(page);
  const card = page.getByRole('region', { name: 'Automatic backups' });
  await card.getByRole('button', { name: 'Back up now' }).click();
  await expect(page.getByText('Backup made')).toBeVisible();
  await expect(card.getByRole('list', { name: 'History' }).getByRole('listitem')).toHaveCount(4);

  await card.getByLabel('Send each regular copy to').selectOption('webdav');
  await card.getByLabel('Address').fill('https://nas.home/backups');
  await card.getByRole('switch', { name: 'Encrypt the copy' }).check();
  await expect(card.getByText('Backup encryption')).toBeVisible();
  await card.getByRole('button', { name: 'Save' }).click();
  await expect(card.getByText('Required')).toBeVisible();
  await card.getByLabel('Passphrase').fill('a long passphrase');
  await card.getByRole('button', { name: 'Save' }).click();
  await expect(page.getByText('Backup settings saved')).toBeVisible();
  await expect(card.getByLabel('Passphrase')).toHaveAttribute(
    'placeholder',
    'Saved (leave empty to keep it)',
  );
});

// firmware (#252): the online upgrade asks the build server (the router does, in the demo the mock),
// shows what the image will hold, builds it, checks it and installs it keeping the settings.
test('online upgrade: check, build, install', async ({ page }) => {
  test.setTimeout(90_000);
  await start(page);
  await page.getByRole('button', { name: 'Check for an upgrade' }).click();
  await expect(page.getByText(/\d+ packages, \d+ added on top of OpenWrt/)).toBeVisible({ timeout: 15_000 });
  await expect(page.getByText('Reinstalled after the restart: orbo, orbo-tailscale')).toBeVisible();
  await page.getByRole('button', { name: 'Build the image' }).click();
  await expect(page.getByText(/In the build queue|Building, 1 to 5 minutes/)).toBeVisible();
  await expect(page.getByText('Built online')).toBeVisible({ timeout: 40_000 });
  // The image is in the upload slot: the Firmware card shows it too.
  await expect(page.getByRole('button', { name: 'Remove the file' })).toHaveCount(2);
  await page.getByRole('button', { name: 'Install and restart' }).click();
  const dialog = page.getByRole('dialog', { name: 'Install the new firmware?' });
  await expect(dialog.getByText(/Your settings are kept/)).toBeVisible();
  await dialog.getByRole('button', { name: 'Install and restart' }).click();
  await expect(page.getByText('Installing the new firmware').first()).toBeVisible();
});

// lights (#400)
test('lights: off always, and blinking to find the router', async ({ page }) => {
  await start(page);
  const lights = page.getByRole('region', { name: 'Lights' });
  await lights.getByRole('radio', { name: 'Always off' }).click();
  await lights.getByRole('button', { name: 'Save' }).click();
  await expect(page.getByText('Lights saved')).toBeVisible();
  await expect(lights.getByText(/The lights are off now/)).toBeVisible();
  await lights.getByRole('button', { name: 'Blink the lights' }).click();
  await expect(lights.getByText(/Blinking for \d+ more seconds/)).toBeVisible();
  await lights.getByRole('button', { name: 'Stop blinking' }).click();
  await expect(lights.getByText(/The lights are off now/)).toBeVisible();
});
