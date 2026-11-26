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
