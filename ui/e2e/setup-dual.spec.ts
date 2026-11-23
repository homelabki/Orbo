import { expect, test, type Page } from '@playwright/test';

// Setup wizard, Internet › Dual WAN details (#27, board W4b), on the demo build (Fiber on port 1, Cable on
// port 2, mwan3 installed, "Neighbour-5G" in range). In its own file so the step PRs do not collide.

const heading = (page: Page) => page.getByRole('heading', { level: 1 });
const next = (page: Page) => page.getByRole('button', { name: /^Next: / });
const INTERNET = 'How does this router reach the internet?';
const DUAL = 'How should the two connections work together?';

async function openDual(page: Page) {
  await page.goto('./#/setup');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  for (let i = 0; i < 8 && (await heading(page).textContent()) !== INTERNET; i++) {
    await expect(next(page)).toBeEnabled();
    const before = await heading(page).textContent();
    await next(page).click();
    await expect(heading(page)).not.toHaveText(before ?? '');
  }
  await expect(heading(page)).toHaveText(INTERNET);
  await expect(page.getByRole('radio', { name: 'Two connections' })).toHaveAttribute('aria-checked', 'true');
  await expect(next(page)).toHaveText('Next: Dual WAN details');
  await next(page).click();
  await expect(heading(page)).toHaveText(DUAL);
  await expect(heading(page)).toBeFocused();
}

test('Dual WAN: order, checks and a Wi-Fi backup, then LAN', async ({ page }) => {
  await openDual(page);
  await expect(page.getByText('Uses mwan3, installed')).toBeVisible();
  await expect(next(page)).toHaveText('Next: LAN');

  await page.getByRole('button', { name: 'Move Fiber down' }).click();
  await expect(page.getByText('Use Cable; switch to Fiber only if Cable stops working.')).toBeVisible();
  await expect(page.getByRole('button', { name: 'Move Fiber up' })).toBeFocused();

  await page.getByRole('button', { name: 'Add target' }).click();
  await page.getByLabel('Address to ping').fill('8.8.8.8');
  await page.keyboard.press('Enter');
  await expect(page.getByText('Google')).toBeVisible();
  await page.getByLabel('Check every').fill('10');
  await expect(page.getByText('a dead line is noticed in about 30 seconds')).toBeVisible();

  await page.getByRole('radio', { name: /Neighbour-5G/ }).check();
  await expect(next(page)).toBeDisabled();
  await page.getByLabel('Password for Neighbour-5G').fill('garden-gate-1984');
  await expect(page.getByLabel('Use as third backup')).toBeChecked();
  await page.getByText('Advanced details').click();
  await expect(page.getByText(/use_member 'wan2_m1_w3' 'wan_m2_w3' 'wwan_m3_w1'/)).toBeVisible();

  // Back stays in the step: the connections page, then forward again.
  await page.getByRole('button', { name: 'Back' }).click();
  await expect(heading(page)).toHaveText(INTERNET);
  await next(page).click();
  await expect(heading(page)).toHaveText(DUAL);
  await expect(page.getByLabel('Check every')).toHaveValue('10');

  await next(page).click();
  await expect(heading(page)).toHaveText('Set up your home network');
});

test('Dual WAN: a hidden network as the backup', async ({ page }) => {
  await openDual(page);
  await page.getByRole('radio', { name: /Other network/ }).check();
  await page.getByLabel('Network name').fill('Attic');
  await page.getByLabel('Password', { exact: true }).fill('attic-pass-42');
  await expect(page.getByText('Joins Attic only when Fiber and Cable are both down.')).toBeVisible();
  await page.getByRole('button', { name: 'Scan again' }).click();
  await expect(page.getByRole('radio', { name: /CafeLibre/ })).toBeVisible();
  await expect(page.getByLabel('Network name')).toHaveValue('Attic');
  await expect(next(page)).toBeEnabled();
});

test('Dual WAN fits 360 px with 44 px targets, light and dark', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'mobile only');
  await page.setViewportSize({ width: 360, height: 780 });
  await openDual(page);
  await page.getByRole('radio', { name: 'Load balancing' }).click();
  await expect(page.getByLabel('Share for Fiber')).toBeVisible();
  for (const scheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme: scheme });
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
    ).toBeLessThanOrEqual(0);
    const small = await page
      .locator('.wizard main')
      .locator(
        'button:visible, summary:visible, input:not([type=radio]):visible, label:has(input[type=radio]):visible',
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
