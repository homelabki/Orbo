import { expect, test, type Page } from '@playwright/test';

// Client list (#38) on the demo build: filters, sorting kept for the session, phone cards, CSV export.

async function start(page: Page) {
  await page.goto('./#/clients');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('heading', { name: /^24 devices connected/ })).toBeVisible();
}

test('filter, sort and keep the view for the session', async ({ page, isMobile }) => {
  await start(page);
  await page.getByRole('button', { name: /^Smart home\s+6$/ }).click();
  const names = isMobile
    ? page.getByRole('main').getByRole('link').filter({ hasText: /./ })
    : page.getByRole('table').getByRole('link');
  await expect(names.filter({ hasText: 'ESP-3F2A' }).first()).toBeVisible();
  await expect(names.filter({ hasText: 'Kids iPad' })).toHaveCount(0);

  await page.getByRole('searchbox', { name: 'Filter by name, IP or MAC' }).fill('24:6f:28');
  await expect(page.getByText('Showing 1 of 25 devices')).toBeVisible();

  await page.reload();
  await expect(page.getByRole('button', { name: /^Smart home/ })).toHaveAttribute('aria-pressed', 'true');
  await expect(page.getByRole('searchbox', { name: 'Filter by name, IP or MAC' })).toHaveValue('24:6f:28');
});

test('desktop table: blocked device flagged, sort by name, export CSV', async ({ page, isMobile }) => {
  test.skip(isMobile, 'the table and the export are on wide screens');
  await start(page);
  const table = page.getByRole('table');
  await expect(table.getByRole('row')).toHaveCount(26);
  await expect(table.getByRole('row', { name: /Old tablet/ })).toContainText('Blocked');
  await table.getByRole('button', { name: 'Name' }).click();
  await expect(table.getByRole('row').nth(1)).toContainText('Apple TV');

  const download = page.waitForEvent('download');
  await page.getByRole('button', { name: 'Export CSV' }).click();
  const file = await download;
  expect(file.suggestedFilename()).toMatch(/^orbo-clients-\d{4}-\d{2}-\d{2}\.csv$/);

  await table.getByRole('link', { name: 'Kids iPad' }).click();
  await expect(page).toHaveURL(/#\/clients\/3C:22:FB:90:11:AE$/);
});

test('phone: cards with 44 px targets', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'phone layout');
  await start(page);
  await expect(page.getByRole('table')).toHaveCount(0);
  const card = page.getByRole('link', { name: /Living-room TV/ });
  await expect(card).toBeVisible();
  const box = (await card.boundingBox())!;
  expect(box.height).toBeGreaterThanOrEqual(44);
  const chip = (await page.getByRole('button', { name: /^Wi-Fi\s+19$/ }).boundingBox())!;
  expect(chip.height).toBeGreaterThanOrEqual(44);
});

// access points (#346): the filter, the card and its interface link.
test('access points: filter and card', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: /^Access points\s+2$/ }).click();
  await expect(page.getByText('Showing 2 of 25 devices')).toBeVisible();
  await page
    .getByRole('link', { name: /Upstairs AP/ })
    .first()
    .click();
  const card = page.locator('#client-ap');
  await expect(card.getByText('Orbo access point')).toBeVisible();
  await expect(card.getByRole('link', { name: /Open its interface/ })).toHaveAttribute(
    'href',
    'http://192.168.1.70:8888/',
  );
  await expect(card.getByText(/No fixed address yet/)).toBeVisible();
});

// device approval (#358): turned on through safe apply, taken back on a device page, approved from the list.
test('approve new devices', async ({ page }) => {
  await start(page);
  await page.getByRole('switch', { name: 'New devices need my approval' }).click();
  await page
    .getByRole('button', { name: /^Review/ })
    .first()
    .click();
  await page
    .getByRole('dialog')
    .getByRole('button', { name: /^Apply/ })
    .click();
  await page.getByRole('button', { name: /^Keep/ }).first().click();
  await expect(page.getByText('25 approved')).toBeVisible();

  await page.goto('./#/clients/3C:22:FB:90:11:AE');
  await page.getByRole('button', { name: 'Remove approval' }).click();
  await expect(page.getByText('Waiting for approval').first()).toBeVisible();

  await page.goto('./#/');
  await expect(page.getByRole('heading', { name: '1 new device waits for your approval' })).toBeVisible();
  await page.goto('./#/clients');
  await page.getByRole('button', { name: 'Approve Kids iPad' }).click();
  await expect(page.getByRole('button', { name: 'Approve Kids iPad' })).toHaveCount(0);
});
