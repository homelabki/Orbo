import { expect, test, type Page } from '@playwright/test';

// Setup wizard step 6, Wi-Fi (#32), on the demo build. In its own file so the step PRs do not collide
// in setup.spec.ts.

const heading = (page: Page) => page.getByRole('heading', { level: 1 });
const next = (page: Page) => page.getByRole('button', { name: /^Next: / });

async function openWifi(page: Page) {
  await page.goto('./#/setup');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  for (let i = 0; i < 8 && (await heading(page).textContent()) !== 'Name your Wi-Fi'; i++) {
    await expect(next(page)).toBeEnabled();
    const before = await heading(page).textContent();
    await next(page).click();
    await expect(heading(page)).not.toHaveText(before ?? '');
  }
  await expect(page.getByLabel('Network name', { exact: true })).toHaveValue('Orbo-Home');
}

test('Wi-Fi: password, bands, guest network and QR, kept on reload', async ({ page }) => {
  await openWifi(page);
  const key = page.getByLabel('Password', { exact: true });
  await expect(key).toHaveValue('maple-harbor-7319');
  await expect(page.getByRole('img', { name: 'QR code for Orbo-Home' })).toBeVisible();

  await key.fill('short');
  await key.blur();
  await expect(page.getByText('Use at least 8 characters (5 now).')).toBeVisible();
  await expect(next(page)).toBeDisabled();
  await page.getByRole('button', { name: 'New password' }).first().click();
  await expect(key).not.toHaveValue('short');
  await page.getByRole('button', { name: 'Show password' }).first().click();
  await expect(key).toHaveAttribute('type', 'text');

  const split = page.getByRole('switch', { name: /One name on all bands/ });
  await split.focus();
  await page.keyboard.press('Space');
  await expect(page.getByLabel('Network name on 5 GHz')).toHaveValue('Orbo-Home-5G');

  await expect(page.getByLabel('Guest network name')).toHaveValue('Orbo-Guest');
  await next(page).click();
  await expect(heading(page)).toHaveText('Last details');
  await page.getByRole('button', { name: 'Back' }).click();
  await expect(page.getByLabel('Network name on 5 GHz')).toHaveValue('Orbo-Home-5G');

  await page.reload();
  await expect(page.getByLabel('Network name on 5 GHz')).toHaveValue('Orbo-Home-5G');
});

test('Wi-Fi: no network at all (#196)', async ({ page }) => {
  await openWifi(page);
  await page.getByRole('switch', { name: 'Broadcast a Wi-Fi network' }).click();
  await expect(page.getByText('No Wi-Fi network.')).toBeVisible();
  await expect(page.getByLabel('Network name', { exact: true })).toBeHidden();
  await next(page).click();
  await expect(heading(page)).toHaveText('Last details');
  await page.getByRole('button', { name: 'Back' }).click();
  await page.reload();
  await expect(page.getByRole('switch', { name: 'Broadcast a Wi-Fi network' })).not.toBeChecked();
});

test('Wi-Fi fits 360 px with 44 px targets, light and dark', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'mobile only');
  await page.setViewportSize({ width: 360, height: 780 });
  await openWifi(page);
  for (const scheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme: scheme });
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
    ).toBeLessThanOrEqual(0);
    const small = await page
      .locator('.wizard main')
      .locator(
        'button:visible, summary:visible, input:visible:not([type=checkbox]), select:visible, label:has(input[type=checkbox])',
      )
      .evaluateAll((els) =>
        els
          .map((el) => ({ el, r: el.getBoundingClientRect() }))
          .filter(({ r }) => r.height < 44)
          .map(({ el, r }) => `${el.outerHTML.slice(0, 60)} ${r.width}x${r.height}`),
      );
    expect(small).toEqual([]);
  }
});
