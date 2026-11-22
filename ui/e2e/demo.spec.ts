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
