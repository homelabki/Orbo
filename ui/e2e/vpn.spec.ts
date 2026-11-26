import { expect, test, type Page } from '@playwright/test';

// VPN on the demo build: the home WireGuard server, adding a device with a QR code (#52), VPN clients
// with a per-device kill switch and the OpenVPN install card (#53), all through safe apply.

async function start(page: Page) {
  await page.goto('./#/vpn');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('VPN');
}

test('shows the server and its devices', async ({ page }) => {
  await start(page);
  await expect(
    page.getByRole('heading', { name: "Sam's phone is connected to home. Office VPN is off." }),
  ).toBeVisible();
  await expect(page.getByRole('switch', { name: 'Home VPN server' })).toBeChecked();
  await expect(page.getByText('orbo-home.duckdns.org:51820')).toBeVisible();
  const rows = page.getByRole('list', { name: 'Devices that can connect' }).getByRole('listitem');
  await expect(rows).toHaveCount(2);
  await expect(rows.first()).toContainText('Connected');
  await expect(rows.nth(1)).toContainText('3 days ago');
  await page.getByText('Advanced details').click();
  await expect(page.getByText("option private_key '(hidden)'")).toBeVisible();
});

test('add a device → QR code → apply → keep', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Add a device', exact: true }).click();
  const name = page.getByRole('textbox', { name: 'Device name' });
  await expect(name).toBeFocused();
  await name.fill("Sam's tablet");
  await page.getByRole('button', { name: 'Make QR code' }).click();
  await expect(page.getByRole('heading', { name: "New device: Sam's tablet" })).toBeVisible();
  await expect(page.getByRole('img', { name: "QR code for Sam's tablet" })).toBeVisible();
  await expect(page.getByRole('region', { name: /Config preview/ })).toContainText('Address = 10.8.0.4/32');
  await expect(page.getByRole('region', { name: /Config preview/ })).not.toContainText(
    /PrivateKey = [A-Za-z0-9+/]/,
  );

  const download = page.waitForEvent('download');
  await page.getByRole('button', { name: 'Download config' }).click();
  expect((await download).suggestedFilename()).toBe('Sams-tablet.conf');

  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await page.getByRole('button', { name: 'Done' }).click();
  await expect(page.getByRole('img', { name: "QR code for Sam's tablet" })).toBeHidden();
  await expect(
    page.getByRole('list', { name: 'Devices that can connect' }).getByRole('listitem'),
  ).toHaveCount(3);
});

test('switch a device to home network only with the keyboard', async ({ page }) => {
  await start(page);
  const full = page.getByRole('radiogroup', { name: "Allowed access for Sam's phone" }).getByRole('radio', {
    name: /Full tunnel/,
  });
  await full.focus();
  await page.keyboard.press('ArrowRight');
  await expect(
    page.getByRole('radiogroup', { name: "Allowed access for Sam's phone" }).getByRole('radio', {
      name: 'Home network only',
    }),
  ).toHaveAttribute('aria-checked', 'true');
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
});

test('more menu works with the keyboard', async ({ page }) => {
  await start(page);
  const more = page.getByRole('button', { name: 'More options for Travel laptop' });
  await more.focus();
  await page.keyboard.press('Enter');
  await expect(page.getByRole('menuitem', { name: 'Rename' })).toBeFocused();
  await page.keyboard.press('ArrowDown');
  await expect(page.getByRole('menuitem', { name: 'Turn off' })).toBeFocused();
  await page.keyboard.press('Escape');
  await expect(more).toBeFocused();
  await expect(page.getByRole('menu')).toBeHidden();
});

test('touch targets are at least 44 px on phones', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'phones only');
  await start(page);
  const boxes = [
    page.getByRole('radio', { name: 'Home network only' }).first(),
    page.getByRole('button', { name: "More options for Sam's phone" }),
    page.getByRole('button', { name: "New QR code for Sam's phone" }),
    page.getByRole('button', { name: 'Make QR code' }),
    page.getByRole('switch', { name: 'Office VPN' }).locator('..'),
    page.getByRole('button', { name: 'Remove Work-MacBook-Pro from Office VPN' }),
  ];
  for (const b of boxes) expect((await b.boundingBox())!.height).toBeGreaterThanOrEqual(44);
  const width = await page.evaluate(() => document.documentElement.scrollWidth);
  expect(width).toBeLessThanOrEqual(page.viewportSize()!.width);
});

// vpn clients (#53)
test('turn Office VPN on → apply → keep: the work laptop goes through it', async ({ page }) => {
  await start(page);
  const clients = page.getByRole('region', { name: 'VPN client', exact: true });
  await clients.getByRole('switch', { name: 'Office VPN' }).click();
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(page.getByRole('heading', { name: /Office VPN is connected\./ })).toBeVisible();
  await expect(clients.getByText('Connected')).toBeVisible();
});

test('kill switch and devices with the keyboard', async ({ page }) => {
  await start(page);
  const clients = page.getByRole('region', { name: 'VPN client', exact: true });
  const kill = clients.getByRole('switch', { name: /Kill switch/ });
  await kill.focus();
  await page.keyboard.press('Space');
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await expect(kill).not.toBeChecked();
  await clients.getByRole('button', { name: 'Add a device to Office VPN' }).click();
  const dialog = page.getByRole('dialog', { name: 'Add a device to Office VPN' });
  await dialog.getByRole('radio', { name: /Pixel-8/ }).check();
  await dialog.getByRole('button', { name: 'Add' }).click();
  await expect(dialog).toBeHidden();
  await expect(clients.getByText('Pixel-8')).toBeVisible();
});

test('import a WireGuard client and install the OpenVPN client', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Import config' }).click();
  const dialog = page.getByRole('dialog', { name: 'Import a WireGuard client' });
  await dialog.getByLabel('Name').fill('Provider');
  await dialog
    .getByLabel('WireGuard config')
    .fill(
      [
        '[Interface]',
        'PrivateKey = yAnz5TF+lXXJte14tji3zlMNq+hd2rYUIgJBgB3fBmk=',
        'Address = 10.70.0.2/32',
        '',
        '[Peer]',
        'PublicKey = xTIBA5rboUvnH4htodjb6e697QjLERt1NAB4mZqp8Dg=',
        'AllowedIPs = 0.0.0.0/0',
        'Endpoint = vpn.provider.example:51820',
      ].join('\n'),
    );
  await dialog.getByRole('button', { name: 'Import' }).click();
  await expect(dialog).toBeHidden();
  await expect(
    page.getByRole('region', { name: 'VPN client', exact: true }).getByText('Provider', { exact: true }),
  ).toBeVisible();

  await page.getByRole('button', { name: /Install openvpn-mbedtls/ }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Install', exact: true }).click();
  await expect(page.getByText('OpenVPN is installed')).toBeVisible({ timeout: 15_000 });
});
