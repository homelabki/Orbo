import { expect, test } from '@playwright/test';

// e2e runs the demo build: it must be on the mock backend with its controls exposed.
test('demo build runs on the mock backend', async ({ page }) => {
  await page.goto('./');
  await expect(page.locator('html')).toHaveAttribute('data-demo', 'true');
  const t = await page.evaluate(() =>
    (window as unknown as { __orboDemo: { now(): number } }).__orboDemo.now(),
  );
  expect(t).toBeGreaterThan(0);
});

// #74: the banner links to the install section of the landing page and to the source code.
test('demo banner links to install and source', async ({ page }) => {
  await page.goto('./');
  const banner = page.getByRole('region', { name: 'Demo' });
  await expect(banner.getByRole('button', { name: 'Restart demo' })).toBeVisible();
  await expect(banner.getByRole('link', { name: 'Install Orbo' })).toHaveAttribute('href', '../#install');
  // Hidden on phones (the landing page links to it), still in the page.
  const source = banner.getByRole('link', { name: 'Source code', includeHidden: true });
  await expect(source).toHaveAttribute('href', 'https://github.com/homelabki/Orbo');
  await expect(source).toHaveAttribute('rel', /noopener/);
});
