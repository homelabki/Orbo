import { expect, test, type Page } from '@playwright/test';

// Setup wizard step 3, Port roles (#24), on the demo build (6-port dual-WAN "Orbo Home", the browser on
// port 3). In its own file so the step PRs do not collide in setup.spec.ts.

const heading = (page: Page) => page.getByRole('heading', { level: 1 });
const next = (page: Page) => page.getByRole('button', { name: /^Next: / });
const TITLE = 'What is each port for?';

async function openPorts(page: Page) {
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

test('Port roles: pick on the panel, warn, keep on reload', async ({ page, isMobile }) => {
  test.skip(isMobile, 'desktop layout');
  await openPorts(page);
  const panel = page.getByRole('list', { name: 'Router ports, choose one to change its role' });
  await expect(panel.getByRole('button', { name: /^Port 3, .*you are connected here/ })).toBeVisible();
  await expect(page.getByText('You are here')).toBeVisible();

  await panel.getByRole('button', { name: /^Port 4,/ }).click();
  await expect(page.getByRole('heading', { name: /^Port 4 · Office switch, .*1 Gbps$/ })).toBeVisible();
  const guests = page.getByRole('radio', { name: /^Guests/ });
  await guests.focus();
  await page.keyboard.press('Space');
  await expect(guests).toHaveAttribute('aria-checked', 'true');
  await expect(page.getByText('Port 4 moves to the guest network.')).toBeVisible();
  await expect(page.getByText('Ports 4 (new), 6')).toBeVisible();

  // The browser's port: asks first.
  await panel.getByRole('button', { name: /^Port 3,/ }).click();
  await page.getByRole('radio', { name: /^Smart home/ }).click();
  const dialog = page.getByRole('dialog', { name: 'You are connected through port 3' });
  await expect(dialog).toBeVisible();
  await dialog.getByRole('button', { name: 'Keep it on Home' }).click();
  await expect(dialog).toBeHidden();

  await page.getByText('Advanced details').click();
  await expect(page.getByText(/option vlan '40'\s+list ports 'lan3:u\*' 'lan5:u\*'/)).toBeVisible();

  await next(page).click();
  await expect(heading(page)).toHaveText('How does this router reach the internet?');
  await page.getByRole('button', { name: 'Back' }).click();
  await page.reload();
  await expect(heading(page)).toHaveText(TITLE);
  await expect(page.getByText('Ports 4 (new), 6')).toBeVisible();
});

test('Port roles on a phone: one row per port, 360 px, 44 px targets, light and dark', async ({
  page,
  isMobile,
}) => {
  test.skip(!isMobile, 'mobile only');
  await page.setViewportSize({ width: 360, height: 780 });
  await openPorts(page);
  await expect(
    page.getByText('You are on port 3. Keep it on Home so this page stays reachable.'),
  ).toBeVisible();
  await page.getByRole('button', { name: /^Port 4 · Office switch/ }).click();
  await page.getByRole('radio', { name: 'Guests' }).click();
  await expect(page.getByText('Port 4 moves to the guest network.')).toBeVisible();

  for (const scheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme: scheme });
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
    ).toBeLessThanOrEqual(0);
    const small = await page
      .locator('.wizard main')
      .locator('button:visible, summary:visible')
      .evaluateAll((els) =>
        els
          .map((el) => ({ el, r: el.getBoundingClientRect() }))
          .filter(({ r }) => r.height < 44)
          .map(({ el, r }) => `${el.outerHTML.slice(0, 60)} ${r.width}x${r.height}`),
      );
    expect(small).toEqual([]);
  }
});
