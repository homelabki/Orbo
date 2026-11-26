import { expect, test, type Page } from '@playwright/test';

// Search content (#47) on the demo build: settings, networks, zones and actions of the LAN, Wi-Fi, Internet
// and Firewall screens, with synonyms (Search board: "gue").

async function signIn(page: Page) {
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toBeVisible();
}

const palette = (page: Page) => page.getByRole('dialog', { name: 'Search' });
const field = (page: Page) => palette(page).getByRole('combobox', { name: 'Search Orbo' });

async function openSearch(page: Page, isMobile: boolean) {
  if (isMobile) await page.getByRole('banner').getByRole('button', { name: 'Search Orbo' }).click();
  else await page.keyboard.press('ControlOrMeta+k');
  await expect(field(page)).toBeFocused();
}

test('"gue" finds the guest actions, settings, networks and zone; the QR code opens', async ({
  page,
  isMobile,
}) => {
  await page.goto('./');
  await signIn(page);
  await openSearch(page, isMobile);
  await field(page).fill('gue');
  const p = palette(page);
  await expect(p.getByRole('option', { name: /Turn guest Wi-Fi off/ })).toBeVisible();
  await expect(p.getByRole('option', { name: /Guest Wi-Fi/ }).first()).toBeVisible();
  await expect(p.getByRole('option', { name: /Guests network/ })).toBeVisible();
  await expect(p.getByRole('option', { name: /Orbo-Guest/ }).first()).toBeVisible();
  await expect(p.getByRole('option', { name: /Guests zone/ })).toBeVisible();
  for (const scheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme: scheme });
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
    ).toBeLessThanOrEqual(0);
  }
  await p.getByRole('option', { name: /Show guest Wi-Fi QR code/ }).click();
  await expect(page.getByRole('dialog', { name: 'Join Orbo-Guest' })).toBeVisible();
  await expect(page.getByRole('img', { name: 'QR code to join Orbo-Guest' }).last()).toBeVisible();
});

test('turning guest Wi-Fi off from search asks first, then stages it', async ({ page, isMobile }) => {
  await page.goto('./');
  await signIn(page);
  await openSearch(page, isMobile);
  await field(page).fill('guest wifi off');
  await palette(page)
    .getByRole('option', { name: /Turn guest Wi-Fi off/ })
    .click();
  const confirm = page.getByRole('dialog', { name: 'Turn Orbo-Guest off?' });
  await confirm.getByRole('button', { name: 'Turn off' }).click();
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
});

test('"dhcp reservation" opens the fixed addresses on LAN', async ({ page, isMobile }) => {
  await page.goto('./');
  await signIn(page);
  await openSearch(page, isMobile);
  await field(page).fill('dhcp reservation');
  await palette(page)
    .getByRole('option', { name: /Fixed addresses/ })
    .click();
  await expect(page).toHaveURL(/#\/lan/);
  await expect(page.getByRole('button', { name: 'Add static lease' })).toBeFocused();
});

test('"wifi password" opens the Home Wi-Fi editor', async ({ page, isMobile }) => {
  await page.goto('./');
  await signIn(page);
  await openSearch(page, isMobile);
  await field(page).fill('wifi password');
  await palette(page)
    .getByRole('option', { name: /^Wi-Fi password/ })
    .click();
  await expect(page.getByRole('dialog', { name: 'Edit Orbo-Home' })).toBeVisible();
  await expect(page).toHaveURL(/#\/wifi$/);
});
