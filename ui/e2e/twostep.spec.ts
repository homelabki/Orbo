import { expect, test } from '@playwright/test';

// Two-step sign-in (#395) on the demo build: turned on in Settings with the QR code, then asked after the
// password. The demo takes any 6 digits but 000000 and the last code used.
test('turn on two-step sign-in, sign out, sign in with a code', async ({ page, isMobile }) => {
  await page.goto('./#/settings');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  const card = page.getByRole('region', { name: 'Two-step sign-in' });
  await expect(card.getByText(/LuCI and SSH still open with the password alone/)).toBeVisible();
  await card.getByRole('button', { name: 'Turn on' }).click();
  const dialog = page.getByRole('dialog', { name: 'Turn on two-step sign-in' });
  await expect(dialog.getByRole('img', { name: 'QR code for your authenticator app' })).toBeVisible();
  await dialog.getByLabel('6-digit code').fill('123456');
  await dialog.getByRole('button', { name: 'Turn on' }).click();
  await expect(page.getByRole('list', { name: 'Your recovery codes' }).getByRole('listitem')).toHaveCount(10);
  await page.getByRole('button', { name: 'I saved them' }).click();
  await expect(card.getByText('On', { exact: true })).toBeVisible();

  if (isMobile) {
    await page.getByRole('button', { name: 'Open menu' }).click();
    await page.getByRole('dialog', { name: 'Main' }).getByRole('button', { name: 'Log out' }).click();
  } else {
    await page.getByRole('button', { name: /Account and theme/ }).click();
    await page.getByRole('button', { name: 'Log out' }).click();
  }
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await page.getByLabel('6-digit code').fill('123456');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByText(/already used/)).toBeVisible();
  // A reload does not get around it.
  await page.reload();
  await page.getByLabel('6-digit code').fill('654321');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Settings');
});
