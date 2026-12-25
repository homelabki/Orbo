import { expect, test, type Page } from '@playwright/test';

// DNS & filtering (#55) on the demo build: counters, providers, blocklists, lookups, allowlist, and a change
// going through safe apply (stage → review → apply with rollback → keep).

async function start(page: Page) {
  await page.goto('./#/dns');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('DNS & filtering');
}

test('shows filtering, providers, lists, lookups and the allowlist', async ({ page }) => {
  await start(page);
  await expect(
    page.getByRole('heading', { name: 'Ads and trackers are being filtered for every device.' }),
  ).toBeVisible();
  await expect(
    page.getByText('Lookups go to Quad9 and Cloudflare over encrypted DNS-over-HTTPS.'),
  ).toBeVisible();
  await expect(page.getByText('185,636')).toBeVisible();
  const providers = page.getByRole('list', { name: 'DNS-over-HTTPS providers' });
  await expect(providers).toContainText('Quad9');
  await expect(providers).toContainText('Cloudflare');
  await expect(page.getByRole('list', { name: 'Blocklists' })).toContainText('182,431 domains');
  await expect(page.getByRole('button', { name: 'Allow ads.tracker-cdn.net' })).toBeVisible();
  await expect(page.getByRole('table', { name: /latest lookups/ })).toBeVisible();
  await expect(page.getByRole('list', { name: 'Allowlist' })).toContainText('cdn.shop-checkout.net');
  await page.getByText('Advanced details').click();
  await expect(page.getByText("list server '127.0.0.1#5053'")).toBeVisible();
});

test('switch a blocklist off → review → apply → keep', async ({ page }) => {
  await start(page);
  const sw = page.getByRole('switch', { name: 'Use Smart TV trackers' });
  await sw.focus();
  await page.keyboard.press('Space');
  await expect(sw).not.toBeChecked();
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(page.getByRole('list', { name: 'Blocklists' })).toContainText('Off');
  await expect(page.getByText('182,428')).toBeVisible();
});

test('allow a domain from the keyboard', async ({ page }) => {
  await start(page);
  const field = page.getByLabel('Allow a domain');
  await field.fill('news.example.org');
  await field.press('Enter');
  await expect(page.getByRole('list', { name: 'Allowlist' })).toContainText('news.example.org');
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
});

test('dark theme', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'dark' });
  await start(page);
  await expect(page.getByRole('heading', { name: 'Upstream DNS' })).toBeVisible();
  const bg = await page.evaluate(() => getComputedStyle(document.body).backgroundColor);
  expect(bg).not.toBe('rgb(255, 255, 255)');
});

test('touch targets are at least 44 px on phones, no sideways scroll at 360 px', async ({
  page,
  isMobile,
}) => {
  test.skip(!isMobile, 'phones only');
  await page.setViewportSize({ width: 360, height: 780 });
  await start(page);
  for (const name of [
    'Remove cdn.shop-checkout.net',
    'Update now',
    'Allow ads.tracker-cdn.net',
    'Remove OISD basic',
  ]) {
    const box = await page.getByRole('button', { name }).boundingBox();
    expect(box!.height, name).toBeGreaterThanOrEqual(44);
  }
  const box = await page.getByRole('switch', { name: 'Use OISD basic' }).boundingBox();
  expect(box!.height).toBeGreaterThanOrEqual(24);
  const width = await page.evaluate(() => document.documentElement.scrollWidth);
  expect(width).toBeLessThanOrEqual(360);
});

test('statistics (#294): top lists, 7 days, a device opens its own figures, Allow from there', async ({
  page,
}) => {
  await start(page);
  await expect(page.getByRole('region', { name: 'Most looked-up' })).toContainText(
    'connectivity-check.example.net',
  );
  await expect(page.getByRole('img', { name: /lookups, busiest at/ })).toBeVisible();
  await page.getByRole('radio', { name: '7 days' }).click();
  await expect(page.getByText('Last 7 days')).toBeVisible();
  const busiest = page.getByRole('region', { name: 'Busiest devices' });
  await busiest.getByRole('button').first().click();
  const dialog = page.getByRole('dialog');
  await expect(dialog.getByText('Lookups per hour')).toBeVisible();
  await dialog.getByRole('button', { name: 'Allow ads.tracker-cdn.net' }).click();
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
});

test('local names (#361): add from a suggestion → review → apply → keep, names from DHCP are shown', async ({
  page,
}) => {
  await start(page);
  await page.getByRole('button', { name: 'Name Smart-home hub smart-home-hub' }).click();
  const form = page.getByRole('form', { name: 'Add a name' });
  await expect(form.getByLabel('Name')).toBeFocused();
  await expect(form.getByText('Answers as smart-home-hub.home.lan')).toBeVisible();
  await form.getByLabel('Name').fill('hue');
  await form.getByRole('button', { name: 'Add name' }).click();
  const names = page.getByRole('list', { name: 'Names you gave' });
  await expect(names).toContainText('hue.home.lan');
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(names).toContainText('hue.home.lan');
  await page.getByText(/^Names your network already gives/).click();
  await expect(page.getByRole('table', { name: /From DHCP/ })).toContainText('nas.home.lan');
  const width = await page.evaluate(() => document.documentElement.scrollWidth);
  expect(width).toBeLessThanOrEqual(page.viewportSize()!.width);
});
