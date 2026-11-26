import { expect, test, type Page } from '@playwright/test';

// Global search (#19) on the demo build: shortcut, navigation, confirm before router actions, mobile sheet.

async function signIn(page: Page) {
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toBeVisible();
}

const title = (page: Page) => page.getByRole('banner').getByRole('heading', { level: 1 });
const palette = (page: Page) => page.getByRole('dialog', { name: 'Search' });
const field = (page: Page) => palette(page).getByRole('combobox', { name: 'Search Orbo' });

async function openSearch(page: Page, isMobile: boolean) {
  if (isMobile) await page.getByRole('banner').getByRole('button', { name: 'Search Orbo' }).click();
  else await page.keyboard.press('ControlOrMeta+k');
  await expect(field(page)).toBeFocused();
}

test('Ctrl K opens search; Enter on a result opens that screen; Esc closes', async ({ page, isMobile }) => {
  await page.goto('./');
  await signIn(page);
  await openSearch(page, isMobile);
  await expect(palette(page).getByRole('group', { name: 'Actions' })).toBeVisible();

  await field(page).fill('fire');
  await expect(palette(page).getByRole('group', { name: 'Settings' })).toBeVisible();
  await expect(palette(page).getByRole('group', { name: 'Firewall rules' })).toBeVisible();
  await page.keyboard.press('Home');
  await expect(palette(page).getByRole('option', { selected: true })).toContainText('Firewall');
  await page.keyboard.press('Enter');
  await expect(palette(page)).toBeHidden();
  await expect(page).toHaveURL(/#\/firewall$/);
  await expect(title(page)).toHaveText('Firewall');

  // The search is remembered.
  await openSearch(page, isMobile);
  await expect(palette(page).getByRole('group', { name: 'Recent searches' })).toContainText('fire');
  await page.keyboard.press('Escape');
  await expect(palette(page)).toBeHidden();
});

test('clients and Wi-Fi networks are searchable; nothing found says so', async ({ page, isMobile }) => {
  await page.goto('./');
  await signIn(page);
  await openSearch(page, isMobile);
  await field(page).fill('ssid');
  await expect(palette(page).getByRole('option', { name: /Wi-Fi name/ })).toBeVisible();
  await field(page).fill('guest');
  await expect(
    palette(page)
      .getByRole('group', { name: 'Wi-Fi networks' })
      .getByRole('option', { name: /Orbo-Guest/ }),
  ).toBeVisible();
  await field(page).fill('192.168.1.42');
  await expect(palette(page).getByRole('group', { name: 'Clients' }).getByRole('option')).toHaveCount(1);
  await field(page).fill('zzqxv');
  await expect(palette(page).getByRole('heading', { name: 'No results for “zzqxv”' })).toBeVisible();
});

test('reboot asks first, then runs', async ({ page, isMobile }) => {
  await page.goto('./');
  await signIn(page);
  await openSearch(page, isMobile);
  await field(page).fill('reboot');
  await expect(palette(page).getByRole('option', { selected: true })).toContainText('Reboot router');
  await page.keyboard.press('Enter');
  const confirm = page.getByRole('dialog', { name: 'Reboot the router?' });
  await expect(confirm).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(confirm).toBeHidden();

  await openSearch(page, isMobile);
  await field(page).fill('restart');
  await page.keyboard.press('Enter');
  await confirm.getByRole('button', { name: 'Reboot now' }).click();
  await expect(page.getByText('The router is restarting')).toBeVisible();
});

test('the phone search is a full-screen sheet with a Cancel button', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'phone layout');
  await page.goto('./');
  await signIn(page);
  await openSearch(page, true);
  const box = await palette(page).boundingBox();
  const viewport = page.viewportSize()!;
  expect(box!.width).toBeGreaterThanOrEqual(viewport.width - 1);
  expect(box!.height).toBeGreaterThanOrEqual(viewport.height - 1);
  const cancel = palette(page).getByRole('button', { name: 'Cancel' });
  expect((await cancel.boundingBox())!.height).toBeGreaterThanOrEqual(44);
  await field(page).fill('wi-fi');
  const option = palette(page).getByRole('option').first();
  expect((await option.boundingBox())!.height).toBeGreaterThanOrEqual(44);
  await cancel.click();
  await expect(palette(page)).toBeHidden();
});

test('"/" opens search on desktop when not typing', async ({ page, isMobile }) => {
  test.skip(isMobile, 'keyboard shortcut');
  await page.goto('./');
  await signIn(page);
  await page.keyboard.press('/');
  await expect(field(page)).toBeFocused();
  await field(page).fill('dark');
  await page.keyboard.press('Enter');
  await expect(page.locator('html')).toHaveAttribute('data-theme', /dark|light/);
});
