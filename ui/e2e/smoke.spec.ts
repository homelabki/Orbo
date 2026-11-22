import { expect, test } from '@playwright/test';

test('app boots to the login screen without external requests', async ({ page }) => {
  const external: string[] = [];
  page.on('request', (r) => {
    if (new URL(r.url()).hostname !== 'localhost') external.push(r.url());
  });
  await page.goto('./');
  await expect(page.getByRole('button', { name: 'Sign in' })).toBeVisible();
  expect(external).toEqual([]);
});
