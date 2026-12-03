import { expect, test, type Page } from '@playwright/test';

// Setup wizard step 4, Internet (#26), on the demo build (dual-WAN "Orbo Home": Fiber on port 1, Cable on
// port 2, no 4G modem). In its own file so the step PRs do not collide in setup.spec.ts.

const heading = (page: Page) => page.getByRole('heading', { level: 1 });
const next = (page: Page) => page.getByRole('button', { name: /^Next: / });
const TITLE = 'How does this router reach the internet?';

async function openInternet(page: Page) {
  await page.goto('./#/setup');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  for (let i = 0; i < 8 && (await heading(page).textContent()) !== TITLE; i++) {
    await expect(next(page)).toBeEnabled();
    const before = await heading(page).textContent();
    await next(page).click();
    await expect(heading(page)).not.toHaveText(before ?? '');
  }
  await expect(heading(page)).toHaveText(TITLE);
}

test('Internet: detected DHCP, PPPoE with VLAN, kept on reload', async ({ page }) => {
  await openInternet(page);
  await expect(page.getByRole('radio', { name: 'Two connections' })).toHaveAttribute('aria-checked', 'true');
  await expect(page.getByText('Fiber ONT answered on DHCP:')).toBeVisible({ timeout: 15_000 });
  await expect(page.getByText('84.12.53.201')).toBeVisible();
  await expect(page.getByRole('radio', { name: '4G modem' }).first()).toBeDisabled();

  const single = page.getByRole('radio', { name: 'Single connection' });
  await single.focus();
  await page.keyboard.press('Space');
  await expect(single).toHaveAttribute('aria-checked', 'true');
  await page.getByRole('radio', { name: 'PPPoE' }).click();
  await expect(next(page)).toBeDisabled();
  await page.getByLabel('PPPoE user name').fill('fti/orbo');
  await page.getByLabel('PPPoE password').fill('secret-line');
  await page.getByLabel('VLAN ID (optional)').fill('35');
  await expect(next(page)).toBeEnabled();
  await next(page).click();
  await expect(heading(page)).toHaveText('Set up your home network');

  await page.reload();
  await page.getByRole('button', { name: 'Back' }).click();
  await expect(heading(page)).toHaveText(TITLE);
  await expect(page.getByLabel('PPPoE user name')).toHaveValue('fti/orbo');
  await expect(page.getByLabel('VLAN ID (optional)')).toHaveValue('35');
});

test('Internet fits 360 px with 44 px targets, light and dark', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'mobile only');
  await page.setViewportSize({ width: 360, height: 780 });
  await openInternet(page);
  await page.getByRole('radio', { name: 'Static IP' }).first().click();
  for (const scheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme: scheme });
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
    ).toBeLessThanOrEqual(0);
    const small = await page
      .locator('.wizard main')
      .locator('button:visible, summary:visible, input:visible')
      .evaluateAll((els) =>
        els
          .map((el) => ({ el, r: el.getBoundingClientRect() }))
          .filter(({ r }) => r.height < 44)
          .map(({ el, r }) => `${el.outerHTML.slice(0, 60)} ${r.width}x${r.height}`),
      );
    expect(small).toEqual([]);
  }
});

test('Internet: Wi-Fi as a bridge needs relayd, installed from the step (#232)', async ({ page }) => {
  await openInternet(page);
  await page.getByRole('radio', { name: /Join a Wi-Fi network/ }).click();
  await page.getByText('Neighbour-5G').first().click();
  await page.getByLabel('Password for Neighbour-5G').fill('neighbour-pass');
  await expect(page.getByRole('radio', { name: /Repeater: the router's own network/ })).toBeChecked();
  await page.getByRole('radio', { name: /Bridge: the same network as the box/ }).check();
  await expect(page.getByText(/IPv6 is not relayed/)).toBeVisible();
  await expect(next(page)).toBeDisabled();
  await page.getByRole('button', { name: /Install relayd/ }).click();
  await page
    .getByRole('dialog', { name: 'Install relayd?' })
    .getByRole('button', { name: 'Install', exact: true })
    .click();
  await expect(next(page)).toBeEnabled({ timeout: 15_000 });
  await page.getByText('Advanced details').click();
  await expect(page.getByText(/config interface 'relay'/)).toBeVisible();
});
