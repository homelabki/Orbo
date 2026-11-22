import { expect, test } from '@playwright/test';

test('app boots without external requests', async ({ page }) => {
  const external: string[] = [];
  page.on('request', (r) => {
    if (!r.url().startsWith('http://localhost:4173/')) external.push(r.url());
  });
  await page.goto('./');
  await expect(page.getByRole('heading', { name: 'Orbo' })).toBeVisible();
  expect(external).toEqual([]);
});
