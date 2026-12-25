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

// port forwarding (#50)
test('add a port forward from a preset → apply → keep', async ({ page }) => {
  await start(page);
  const card = page.locator('#port-forwards');
  await expect(card).toContainText('2 of 3 on');
  await card.getByRole('button', { name: 'Add port forward' }).click();
  const dialog = page.getByRole('dialog', { name: 'Add port forward' });
  await dialog.getByLabel('Start from').selectOption('minecraft');
  await expect(dialog.getByText(/already goes to “Minecraft server”/)).toBeVisible();
  await dialog.getByLabel('Port from the internet').fill('25566');
  await expect(dialog.getByText(/already goes to/)).toBeHidden();
  await dialog.getByLabel('Name').fill('Second world');
  await dialog.getByLabel('Goes to device').selectOption('192.168.1.38');
  await dialog.getByLabel('Port on the device').fill('25565');
  await dialog.getByRole('button', { name: 'Add port forward' }).click();
  await expect(dialog).toBeHidden();

  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  const row = card.getByRole('row', { name: /Second world/ });
  await expect(row).toContainText('Port 25566');
  await expect(row).toContainText('192.168.1.38:25565');
  await expect(card).toContainText('3 of 4 on');
});

test('turn a port forward on with the keyboard', async ({ page }) => {
  await start(page);
  const sw = page.getByRole('switch', { name: 'Old camera on' });
  await sw.focus();
  await page.keyboard.press('Space');
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await expect(sw).toBeChecked();
});

test('port forwarding fits a phone', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'phones only');
  await start(page);
  for (const name of ['Add port forward', 'Edit Minecraft server']) {
    const box = await page.getByRole('button', { name }).boundingBox();
    expect(box!.height).toBeGreaterThanOrEqual(44);
  }
  const hit = await page.getByRole('switch', { name: 'Old camera on' }).locator('..').boundingBox();
  expect(hit!.height).toBeGreaterThanOrEqual(44);
  const width = await page.evaluate(() => document.documentElement.scrollWidth);
  expect(width).toBeLessThanOrEqual(page.viewportSize()!.width);
});

// upnp (#51)
test('UPnP: see and clear the mappings, turn it off through safe apply', async ({ page }) => {
  await start(page);
  const card = page.locator('#upnp');
  await expect(card).toContainText('2 active mappings');
  await expect(card.getByRole('list', { name: 'Ports opened by devices' })).toContainText(
    '192.168.1.38:3074',
  );
  await card.getByRole('button', { name: 'Clear mappings' }).click();
  await expect(page.getByText('Mappings cleared')).toBeVisible();
  await expect(card).toContainText('No device has opened a port right now.');
  const sw = card.getByRole('switch', { name: 'Let devices open ports by themselves' });
  await sw.focus();
  await page.keyboard.press('Space');
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(card.getByText('Off', { exact: true })).toBeVisible();
});

test('DMZ: pick the game console → apply → keep', async ({ page }) => {
  await start(page);
  const card = page.locator('#dmz');
  const select = card.getByRole('combobox', { name: 'Device' });
  await expect(select).toBeDisabled();
  await expect(card).toContainText('Use only for a game console that needs it.');
  await card.getByRole('switch', { name: 'Send unrequested traffic to one device' }).click();
  await expect(select).toBeEnabled();
  await select.selectOption('192.168.1.38');
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(card).toContainText('On · Xbox');
});

test('UPnP and DMZ fit a phone', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'phones only');
  await start(page);
  for (const name of ['Clear mappings']) {
    const box = await page.getByRole('button', { name }).boundingBox();
    expect(box!.height).toBeGreaterThanOrEqual(44);
  }
  const sw = await page.locator('#dmz label').first().boundingBox();
  expect(sw!.height).toBeGreaterThanOrEqual(44);
  const width = await page.evaluate(() => document.documentElement.scrollWidth);
  expect(width).toBeLessThanOrEqual(page.viewportSize()!.width);
});

// casting and printers (#362)
test('casting and printers: install, choose the networks, on and off through safe apply', async ({
  page,
}) => {
  await start(page);
  const card = page.locator('#casting');
  await card.getByRole('button', { name: /^Install avahi-nodbus-daemon/ }).click();
  await page
    .getByRole('dialog')
    .getByRole('button', { name: /Install/ })
    .click();
  const sw = card.getByRole('switch', { name: 'Find them across networks' });
  await expect(sw).not.toBeChecked({ timeout: 20_000 });
  await expect(card.getByRole('checkbox', { name: 'Smart home' })).toBeChecked();
  await expect(card.getByRole('checkbox', { name: 'Guest' })).not.toBeChecked();
  await expect(card).toContainText('Home can already connect to: Smart home.');

  await card.getByRole('checkbox', { name: 'Guest' }).check();
  await expect(card).toContainText('Guests can then see the names');
  await expect(card.getByRole('switch', { name: 'Let Home connect to them' })).toBeChecked();
  await card.getByRole('checkbox', { name: 'Guest' }).uncheck();

  await sw.focus();
  await page.keyboard.press('Space');
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(card).toContainText('On · Smart home');
  // The last network cannot be unchecked: the switch turns it off.
  await expect(card.getByRole('checkbox', { name: 'Smart home' })).toBeDisabled();
  await expect(page.getByRole('list', { name: 'Traffic rules' })).toContainText('Allow-iot-mDNS');
  const width = await page.evaluate(() => document.documentElement.scrollWidth);
  expect(width).toBeLessThanOrEqual(page.viewportSize()!.width);
});

// banip (#364)
test('known malicious addresses: install, turn on, allow an address, turn off', async ({ page }) => {
  await start(page);
  const card = page.locator('#banip');
  await card.getByRole('button', { name: /^Install/ }).click();
  await page
    .getByRole('dialog')
    .getByRole('button', { name: /^Install/ })
    .click();
  const sw = card.getByRole('switch', { name: 'Block known malicious addresses' });
  await expect(sw).toBeVisible({ timeout: 20_000 });
  await expect(sw).not.toBeChecked();
  await expect(card.getByRole('checkbox', { name: /Spamhaus DROP/ })).toBeChecked();
  await sw.click();
  await expect(card.getByText(/Loading the lists/)).toBeVisible();
  await expect(card.getByText('1,881')).toBeVisible({ timeout: 15_000 });
  await card.getByLabel('Address or network').fill('203.0.113.7');
  await card.getByRole('button', { name: 'Allow', exact: true }).click();
  await expect(card.getByRole('list', { name: 'Always allowed' })).toContainText('203.0.113.7');
  const width = await page.evaluate(() => document.documentElement.scrollWidth);
  expect(width).toBeLessThanOrEqual(page.viewportSize()!.width);
  await sw.click();
  await expect(sw).not.toBeChecked();
  await expect(card.getByText('1,881')).toBeHidden();
});
