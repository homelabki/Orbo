import { expect, test, type Page } from '@playwright/test';

// App shell (#10) on the demo build: session handling, routing, navigation, demo banner.

async function signIn(page: Page) {
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toBeVisible();
}

/** Open a nav item from the sidebar (desktop) or the drawer (phone). */
async function go(page: Page, isMobile: boolean, name: string) {
  if (isMobile) {
    await page.getByRole('button', { name: 'Open menu' }).click();
    await page.getByRole('dialog', { name: 'Main' }).getByRole('link', { name, exact: true }).click();
  } else {
    await page.getByRole('navigation', { name: 'Main' }).getByRole('link', { name, exact: true }).click();
  }
}

const title = (page: Page) => page.getByRole('banner').getByRole('heading', { level: 1 });

test('deep link survives the login and nav items show their placeholder', async ({ page, isMobile }) => {
  await page.goto('./#/wifi');
  await expect(page.getByRole('region', { name: 'Demo' })).toContainText('Demo, no real router.');
  await signIn(page);
  await expect(title(page)).toHaveText('Wi-Fi');
  await expect(page.getByRole('heading', { name: 'Wi-Fi is coming soon' })).toBeVisible();
  await expect(page).toHaveTitle('Wi-Fi · Orbo');

  await go(page, isMobile, 'Firewall');
  await expect(page).toHaveURL(/#\/firewall$/);
  await expect(title(page)).toHaveText('Firewall');
  await expect(title(page)).toBeFocused();
  if (!isMobile) {
    const nav = page.getByRole('navigation', { name: 'Main' });
    await expect(nav.getByRole('link', { name: 'Firewall' })).toHaveAttribute('aria-current', 'page');
    for (const group of ['Overview', 'Clients', 'Network', 'Security', 'Insights', 'System'])
      await expect(nav.getByRole('group', { name: group })).toBeVisible();
  }

  await page.goBack();
  await expect(title(page)).toHaveText('Wi-Fi');
});

test('unknown addresses show a 404 with a way home', async ({ page }) => {
  await page.goto('./#/nowhere');
  await signIn(page);
  await expect(page.getByRole('heading', { name: 'Page not found' }).first()).toBeVisible();
  await page.getByRole('link', { name: 'Go to Dashboard' }).click();
  await expect(title(page)).toHaveText('Dashboard');
});

test('an expired session returns to login, then to the same screen', async ({ page, isMobile }) => {
  await page.goto('./#/clients');
  await signIn(page);
  // The shell reads the apply status on entry and the screen loads its data; expire only after those
  // calls answered, so it is the navigation that finds the session expired (the list polls every 5 s).
  await expect(page.locator('[data-apply-state]')).toHaveAttribute('data-apply-state', 'idle');
  await expect(page.getByRole('heading', { name: /devices connected/ })).toBeVisible();
  await expect(page.getByText(/Port \S+ · \d/).first()).toBeVisible();
  await expect(
    page.getByText('NAS', { exact: true }).locator('xpath=ancestor::*[self::tr or self::a][1]'),
  ).toContainText(/GB/);
  await page.evaluate(() =>
    (window as unknown as { __orboDemo: { expireSession(): void } }).__orboDemo.expireSession(),
  );
  await go(page, isMobile, 'Traffic');
  await expect(page.getByText('Your session expired.')).toBeVisible();
  await expect(page).toHaveURL(/#\/traffic$/);
  await signIn(page);
  await expect(title(page)).toHaveText('Traffic');
});

test('log out from the account menu or the drawer', async ({ page, isMobile }) => {
  await page.goto('./');
  await signIn(page);
  if (isMobile) {
    await page.getByRole('button', { name: 'Open menu' }).click();
    await page.getByRole('dialog', { name: 'Main' }).getByRole('button', { name: 'Log out' }).click();
  } else {
    await page.getByRole('button', { name: /Account and theme/ }).click();
    await page.getByRole('button', { name: 'Log out' }).click();
  }
  await expect(page.getByText('You are signed out.')).toBeVisible();
  await page.reload();
  await expect(page.getByRole('button', { name: 'Sign in' })).toBeVisible();
});

test('theme switch and sidebar collapse are remembered', async ({ page, isMobile }) => {
  test.skip(isMobile, 'desktop account menu and sidebar');
  await page.goto('./');
  await signIn(page);
  await page.getByRole('button', { name: /Account and theme/ }).click();
  await page.getByRole('button', { name: 'Dark' }).click();
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
  await page.keyboard.press('Escape');
  await expect(page.getByRole('button', { name: /Account and theme/ })).toBeFocused();

  await page.getByRole('button', { name: 'Collapse sidebar' }).click();
  await page.reload();
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
  await expect(page.getByRole('button', { name: 'Expand sidebar' })).toBeVisible();
  await expect(
    page.getByRole('navigation', { name: 'Main' }).getByRole('link', { name: 'Clients' }),
  ).toHaveAttribute('title', 'Clients');
});

test('Restart demo signs out and resets the demo', async ({ page }) => {
  await page.goto('./#/vpn');
  await signIn(page);
  await page.getByRole('button', { name: 'Restart demo' }).click();
  await expect(page.getByRole('button', { name: 'Sign in' })).toBeVisible();
  await expect(page).toHaveURL(/#\/$/);
  await signIn(page);
  await expect(title(page)).toHaveText('Dashboard');
});

test('phone: drawer navigation, 360 px without overflow, 44 px targets', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'mobile only');
  await page.setViewportSize({ width: 360, height: 780 });
  await page.goto('./');
  await signIn(page);
  const overflow = () => page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(await overflow()).toBeLessThanOrEqual(0);

  await page.getByRole('button', { name: 'Open menu' }).click();
  const drawer = page.getByRole('dialog', { name: 'Main' });
  await expect(drawer.getByRole('link', { name: 'Parental controls' })).toBeVisible();
  const small = await drawer.locator('a:visible, button:visible').evaluateAll((els) =>
    els
      .map((el) => ({ el, r: el.getBoundingClientRect() }))
      .filter(({ r }) => r.height < 44)
      .map(({ el, r }) => `${el.textContent?.trim()} ${r.width}x${r.height}`),
  );
  expect(small).toEqual([]);
  await page.keyboard.press('Escape');
  await expect(drawer).toBeHidden();
  await expect(page.getByRole('button', { name: 'Open menu' })).toBeFocused();

  for (const name of ['Open menu', 'Search Orbo']) {
    const box = await page.getByRole('button', { name }).boundingBox();
    expect(box!.height).toBeGreaterThanOrEqual(44);
    expect(box!.width).toBeGreaterThanOrEqual(44);
  }
});
