import { expect, test, type Page } from '@playwright/test';

// LAN & VLANs (#43) on the demo build: networks, port roles (the wizard's editor), DHCP, fixed addresses
// and VLANs, every change through safe apply. The browser is on port 3 (Home).

async function start(page: Page) {
  await page.goto('./#/lan');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('LAN & VLANs');
}

async function applyAndKeep(page: Page) {
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
}

test('shows the networks, ports, fixed addresses and VLANs', async ({ page }) => {
  await start(page);
  await expect(page.getByRole('heading', { name: /^3 networks, \d+ devices connected$/ })).toBeVisible();
  await expect(page.getByText('Port 3 is where this browser is connected')).toBeVisible();
  await expect(page.getByText('Port 5: Smart-home hub')).toBeVisible();
  await expect(page.getByText('192.168.40.1/24').filter({ visible: true }).first()).toBeVisible();
  await expect(page.getByText('192.168.1.10', { exact: true })).toBeVisible();
  await page.getByText('Advanced details').click();
  await expect(page.getByText("option vlan '30'")).toBeVisible();
  for (const scheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme: scheme });
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
    ).toBeLessThanOrEqual(0);
  }
});

test('a port for the TV box, once Orange is set up (#425)', async ({ page, isMobile }) => {
  test.skip(isMobile, 'desktop layout');
  await start(page);
  const edit = page.getByRole('button', { name: 'Edit port roles' });
  await edit.click();
  const panel = page.getByRole('list', { name: 'Router ports, choose one to change its role' });
  await panel.getByRole('button', { name: /^Port 4,/ }).click();
  await expect(page.getByRole('radio', { name: /^Guests/ })).toBeVisible();
  await expect(page.getByRole('radio', { name: /^TV box/ })).toHaveCount(0);

  await page.goto('./#/internet');
  await page.getByRole('button', { name: 'Edit Fiber' }).click();
  const dialog = page.getByRole('dialog');
  await dialog.getByLabel('Connection type').selectOption('orange');
  await dialog.getByLabel('Orange login').fill('fti/abc1234');
  await dialog.getByLabel('Orange password', { exact: true }).fill('xyz9876');
  await dialog.getByLabel('MAC address of the Livebox').fill('02-11-22-AA-BB-CC');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await applyAndKeep(page);

  await page.goto('./#/lan');
  await edit.click();
  await panel.getByRole('button', { name: /^Port 4,/ }).click();
  await page.getByRole('radio', { name: /^TV box/ }).click();
  const tv = page.getByRole('region', { name: 'TV box port' });
  await expect(tv).toContainText('Experimental');
  const serial = tv.getByLabel('Serial number of the Livebox (optional)');
  await serial.fill('not ok');
  await page.getByRole('button', { name: 'Save port roles' }).click();
  await expect(tv).toContainText('Letters and digits only, 32 at most.');
  await serial.fill('TEST0001');
  await page.getByRole('button', { name: 'Save port roles' }).click();
  await applyAndKeep(page);
  await edit.click();
  await expect(panel.getByRole('button', { name: /^Port 4, .*TV,/ })).toBeVisible();
  await expect(serial).toHaveValue('TEST0001');
});

test('a port for the TV box with Bouygues Telecom (#425)', async ({ page, isMobile }) => {
  test.skip(isMobile, 'desktop layout');
  await start(page);
  await page.goto('./#/internet');
  await page.getByRole('button', { name: 'Edit Fiber' }).click();
  const dialog = page.getByRole('dialog');
  await dialog.getByLabel('Connection type').selectOption('bouygues');
  await dialog.getByLabel('MAC address of the Bbox').fill('02-11-22-AA-BB-CC');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await applyAndKeep(page);

  await page.goto('./#/lan');
  await page.getByRole('button', { name: 'Edit port roles' }).click();
  const panel = page.getByRole('list', { name: 'Router ports, choose one to change its role' });
  await panel.getByRole('button', { name: /^Port 4,/ }).click();
  await page.getByRole('radio', { name: /^TV box/ }).click();
  const tv = page.getByRole('region', { name: 'TV box port' });
  await expect(tv).toContainText('F3411');
  await expect(tv).not.toContainText(/Orange|Livebox/);
  await expect(tv.getByRole('textbox')).toHaveCount(0);
  await page.getByRole('button', { name: 'Save port roles' }).click();
  await applyAndKeep(page);
  await page.getByRole('button', { name: 'Edit port roles' }).click();
  await expect(panel.getByRole('button', { name: /^Port 4, .*TV,/ })).toBeVisible();
});

test('change the Home lease time → apply → keep', async ({ page }) => {
  await start(page);
  const form = page.getByRole('form', { name: 'Home settings' });
  await form.getByLabel('Lease time').selectOption('24h');
  await form.getByRole('button', { name: 'Save' }).click();
  await applyAndKeep(page);
  await expect(
    page
      .getByText(/DHCP \.100–\.250 · 24 h leases/)
      .filter({ visible: true })
      .first(),
  ).toBeVisible();
});

test('edit port roles: the browser port asks first, then Port 4 joins Guests', async ({ page, isMobile }) => {
  test.skip(isMobile, 'desktop layout of the editor');
  await start(page);
  await page.getByRole('button', { name: 'Edit port roles' }).click();
  const panel = page.getByRole('list', { name: 'Router ports, choose one to change its role' });
  await panel.getByRole('button', { name: /^Port 3,/ }).click();
  await page.getByRole('radio', { name: /^Guests/ }).click();
  const dialog = page.getByRole('dialog', { name: 'You are connected through port 3' });
  await expect(dialog).toBeVisible();
  await dialog.getByRole('button', { name: 'Keep it on Home' }).click();

  await panel.getByRole('button', { name: /^Port 4,/ }).click();
  await page.getByRole('radio', { name: /^Guests/ }).click();
  await expect(page.getByText('Port 4 moves to the guest network.')).toBeVisible();
  await page.getByRole('button', { name: 'Save port roles' }).click();
  await applyAndKeep(page);
  await expect(page.getByText('Port 4: Office switch')).toBeVisible();
  await expect(page.locator('#network-guest')).toContainText('Port 4');
});

test('reorder the ports (#212): arrows and drag, saved through safe apply, same order on the dashboard', async ({
  page,
  isMobile,
}) => {
  await start(page);
  const plugged = page.getByRole('list', { name: 'What is plugged into each port' });
  const firstTwo = async (list: typeof plugged) =>
    (await list.getByRole('listitem').allInnerTexts()).slice(0, 2).map((x) => x.match(/Port (\d)/)?.[1]);
  await expect.poll(() => firstTwo(plugged)).toEqual(['1', '2']);

  await page.getByRole('button', { name: 'Reorder' }).click();
  const order = page.getByRole('list', { name: 'Ports, left to right' });
  await expect(order.getByRole('listitem')).toHaveCount(6);
  await expect(page.getByRole('button', { name: 'Save port order' })).toBeDisabled();
  await expect(page.getByRole('button', { name: 'Move port 1 left' })).toHaveCount(0);

  // Keyboard: the moved port keeps the focus.
  await page.getByRole('button', { name: 'Move port 1 right' }).click();
  await expect(page.getByRole('button', { name: 'Move port 1 right' })).toBeFocused();
  await expect(page.getByText('Port 1 is now at position 2 of 6')).toBeAttached();
  await page.keyboard.press('Enter');
  await expect.poll(() => firstTwo(order)).toEqual(['2', '3']);
  if (!isMobile) {
    // Drag port 3 back to the front.
    await order.getByRole('listitem').nth(1).dragTo(order.getByRole('listitem').nth(0));
    await expect.poll(() => firstTwo(order)).toEqual(['3', '2']);
  }

  await page.getByRole('button', { name: 'Save port order' }).click();
  await applyAndKeep(page);
  const want = isMobile ? ['2', '3'] : ['3', '2'];
  await expect.poll(() => firstTwo(plugged)).toEqual(want);

  await page.goto('./#/');
  // #312: one panel, what is plugged in under each port.
  const panel = page.getByRole('list', { name: 'Router ports' });
  await expect(panel).toBeVisible();
  await expect.poll(async () => (await panel.locator('.num').allInnerTexts()).slice(0, 2)).toEqual(want);
});

test('add a fixed address and a tagged VLAN', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Add static lease' }).click();
  const lease = page.getByRole('dialog', { name: 'Add a fixed address' });
  await lease.getByLabel('Name').fill('printer');
  await lease.getByLabel('MAC address').fill('aa:bb:cc:dd:ee:01');
  await lease.getByLabel('Address', { exact: true }).fill('192.168.1.10');
  await lease.getByRole('button', { name: 'Add' }).click();
  await expect(lease.getByText('Another device already has this address.')).toBeVisible();
  await lease.getByLabel('Address', { exact: true }).fill('192.168.1.30');
  await lease.getByRole('button', { name: 'Add' }).click();
  await expect(lease).toBeHidden();
  await expect(page.getByText('printer', { exact: true })).toBeVisible();

  await page.getByRole('button', { name: 'Add VLAN' }).click();
  const vlan = page.getByRole('dialog', { name: 'Add a network or VLAN' });
  await vlan.getByLabel('Name').fill('Cameras');
  await vlan.getByLabel('Port 4').check();
  await vlan.getByRole('button', { name: 'Add' }).click();
  await expect(vlan).toBeHidden();
  await applyAndKeep(page);
  await expect(page.getByRole('heading', { name: /^4 networks/ })).toBeVisible();
  await expect(
    page
      .getByText(/192\.168\.50\.1\/24/)
      .filter({ visible: true })
      .first(),
  ).toBeVisible();
});

test('share Guest and Smart home with access points (#353)', async ({ page }) => {
  await start(page);
  const share = page.getByRole('switch', { name: 'Share Guest and Smart home with access points' });
  await expect(share).not.toBeChecked();
  await share.click();
  await applyAndKeep(page);
  await expect(share).toBeChecked();
  await expect(page.locator('#vlan-40 td').nth(3)).not.toHaveText('None');
});

// cable health (#393)
test('a slow port says what to do, and its speed can be made the usual one', async ({ page }) => {
  await start(page);
  const card = page.locator('#cables');
  await expect(card.getByText('Port 5 is slower than usual: 100 Mbps instead of 1 Gbps')).toBeVisible();
  await expect(card.getByText(/try another cable/)).toBeVisible();
  await card.getByText('Usual speed of each port').click();
  await expect(card.getByText('usually 1 Gbps').first()).toBeVisible();
  await card.getByRole('button', { name: 'This speed is normal' }).click();
  await expect(card.getByText(/No slow link, damaged data or loop found/)).toBeVisible();
  await expect(card.getByText('usually 100 Mbps')).toBeVisible();
});
