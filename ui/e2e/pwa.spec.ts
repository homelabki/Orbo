import { expect, test } from '@playwright/test';

// Home-screen app (#256): the manifest and icons, under the demo's /demo/ path like at the router's root.
test('links a web app manifest with installable icons', async ({ page, request }) => {
  await page.goto('./');
  const href = await page.locator('link[rel="manifest"]').getAttribute('href');
  expect(href).toBeTruthy();
  const url = new URL(href!, page.url());
  const res = await request.get(url.href);
  expect(res.ok()).toBe(true);
  expect(res.headers()['content-type']).toContain('json');
  const m = (await res.json()) as {
    name: string;
    display: string;
    start_url: string;
    scope: string;
    icons: { src: string; sizes: string; type: string; purpose: string }[];
  };
  expect(m.name).toBe('Orbo');
  expect(m.display).toBe('standalone');
  // Relative to the manifest, so the app opens where it is served (/ on the router, /demo/ here).
  expect(new URL(m.start_url, url).href).toBe(new URL('./', url).href);
  expect(new URL(m.scope, url).pathname).toBe(new URL(page.url()).pathname);
  expect(m.icons.some((i) => i.purpose === 'maskable' && i.sizes === '512x512')).toBe(true);
  expect(m.icons.some((i) => i.purpose === 'any')).toBe(true);
  for (const i of m.icons) {
    const icon = await request.get(new URL(i.src, url).href);
    expect(icon.ok(), i.src).toBe(true);
    expect(icon.headers()['content-type']).toContain(i.type);
  }

  const touch = await page.locator('link[rel="apple-touch-icon"]').getAttribute('href');
  expect((await request.get(new URL(touch!, page.url()).href)).ok()).toBe(true);
  await expect(page.locator('meta[name="theme-color"]')).toHaveCount(2);
});

test('the demo registers no service worker', async ({ page }) => {
  await page.goto('./');
  await expect(page.getByRole('button', { name: 'Sign in' })).toBeVisible();
  expect(await page.evaluate(async () => (await navigator.serviceWorker.getRegistrations()).length)).toBe(0);
});
