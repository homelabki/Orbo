import { expect, test, type Page } from '@playwright/test';

// Login screen (#11) on the demo build: any password works except `wrong`.

const password = (page: Page) => page.getByLabel('Password', { exact: true });
const signInButton = (page: Page) => page.getByRole('button', { name: /^Sign in/ });
const title = (page: Page) => page.getByRole('banner').getByRole('heading', { level: 1 });

test('wrong password waits, then the right one signs in from the keyboard', async ({ page }) => {
  await page.goto('./#/clients');
  await expect(page.getByLabel('User')).toHaveValue('root');
  await expect(password(page)).toBeFocused();

  await password(page).fill('wrong');
  await page.keyboard.press('Enter');
  await expect(page.getByText('Wrong user name or password.')).toBeVisible();
  await expect(page.getByText('Wait 2 seconds before trying again.')).toBeVisible();
  await expect(signInButton(page)).toHaveText(/Sign in \(\d\)/);
  await expect(signInButton(page)).toBeDisabled();

  await password(page).fill('maple-harbor-7319');
  await expect(signInButton(page)).toHaveText('Sign in', { timeout: 5000 });
  await page.keyboard.press('Enter');
  await expect(title(page)).toHaveText('Clients');
});

test('show and hide the password', async ({ page }) => {
  await page.goto('./');
  await password(page).fill('secret');
  const toggle = page.getByRole('button', { name: 'Show password' });
  await toggle.click();
  await expect(password(page)).toHaveAttribute('type', 'text');
  await expect(toggle).toHaveAttribute('aria-pressed', 'true');
  await toggle.click();
  await expect(password(page)).toHaveAttribute('type', 'password');
});

test('log out, then the router is named on the next login', async ({ page, isMobile }) => {
  await page.goto('./');
  await expect(page.getByRole('heading', { name: 'Sign in to your router' })).toBeVisible();
  await password(page).fill('demo');
  await signInButton(page).click();
  await expect(title(page)).toHaveText('Dashboard');

  if (isMobile) {
    await page.getByRole('button', { name: 'Open menu' }).click();
    await page.getByRole('dialog', { name: 'Main' }).getByRole('button', { name: 'Log out' }).click();
  } else {
    await page.getByRole('button', { name: /Account and theme/ }).click();
    await page.getByRole('button', { name: 'Log out' }).click();
  }
  await expect(page.getByText('You are signed out.')).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Sign in to orbo-home' })).toBeVisible();
  await expect(page.getByText('Orbo Demo AX3000', { exact: true })).toBeVisible();
  await expect(page.getByText(/on OpenWrt 25\.12\.0$/)).toBeVisible();
});

test('an expired session comes back to the same screen', async ({ page }) => {
  await page.goto('./#/firewall');
  await password(page).fill('demo');
  await signInButton(page).click();
  await expect(title(page)).toHaveText('Firewall');
  await expect(page.locator('[data-apply-state]')).toHaveAttribute('data-apply-state', 'idle');
  await page.evaluate(() =>
    (window as unknown as { __orboDemo: { expireSession(): void } }).__orboDemo.expireSession(),
  );
  // Coming back to the tab checks the session.
  await page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));
  await expect(page.getByText('Your session expired.')).toBeVisible();
  await expect(page.getByText('Sign in again to continue where you left off.')).toBeVisible();
  await password(page).fill('demo');
  await signInButton(page).click();
  await expect(title(page)).toHaveText('Firewall');
});

test('fits 360 px with 44 px targets, light and dark', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'mobile only');
  await page.setViewportSize({ width: 360, height: 780 });
  for (const scheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme: scheme });
    await page.goto('./');
    await expect(password(page)).toBeVisible();
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
    ).toBeLessThanOrEqual(0);
    const small = await page
      .getByRole('main')
      .locator('a:visible, button:visible, label:has(input[type=checkbox])')
      .evaluateAll((els) =>
        els
          .map((el) => ({ el, r: el.getBoundingClientRect() }))
          .filter(({ r }) => r.height < 44 || r.width < 44)
          .map(({ el, r }) => `${el.textContent?.trim()} ${r.width}x${r.height}`),
      );
    expect(small).toEqual([]);
  }
});
