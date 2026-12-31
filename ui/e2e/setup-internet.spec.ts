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
  await expect(page.getByRole('radio', { name: 'Repeater', exact: true })).toBeChecked();
  await page.getByRole('radio', { name: 'Bridge', exact: true }).check();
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

// mesh (#250): a satellite of another Orbo router skips the Local network and Wi-Fi steps.
test('Internet: satellite of another Orbo router, over a cable (#250)', async ({ page }) => {
  const pair = {
    v: 1,
    id: 'orbo-1a2b3c4d',
    k: 'secret-mesh-key-0123',
    b: '5g',
    c: 44,
    w: 80,
    s: 'Main-Home',
    e: 'sae-mixed',
    p: 'main-password-1',
    l: '192.168.1.1/24',
    h: 'Orbo-Main',
  };
  await openInternet(page);
  await page.getByRole('radio', { name: /Satellite of another Orbo router/ }).click();
  await expect(page.getByText(/All ports become LAN/)).toBeVisible();
  // A Wi-Fi mesh needs the mesh package first.
  await expect(page.getByRole('button', { name: /Install wpad-mesh-mbedtls/ })).toBeVisible();
  await page.getByRole('radio', { name: 'Cable' }).click();
  await page.getByLabel('Pairing code of the main router').fill('nope');
  await page.keyboard.press('Tab');
  await expect(page.getByText(/Not a pairing code/)).toBeVisible();
  await expect(next(page)).toBeDisabled();
  await page
    .getByLabel('Pairing code of the main router')
    .fill('ORBO1-' + Buffer.from(JSON.stringify(pair)).toString('base64url'));
  await expect(next(page)).toHaveText('Next: System');
  await next(page).click();
  await expect(heading(page)).toHaveText('Last details');
  await expect(page.getByRole('list').getByText('LAN', { exact: true })).toHaveCount(0);
});

test('Internet: Orange (France) in the wizard, no probe result shown (#425)', async ({ page, isMobile }) => {
  await openInternet(page);
  const single = page.getByRole('radio', { name: 'Single connection' });
  await single.focus();
  await page.keyboard.press('Space');
  await page.getByRole('radio', { name: 'Orange (France) · experimental' }).click();
  await expect(page.getByText('answered on DHCP')).toHaveCount(0);
  await expect(page.getByText('Keep the Livebox.')).toBeVisible();
  await expect(next(page)).toBeDisabled();
  await page.getByLabel('Orange login').fill('fti/abc1234');
  await page.getByLabel('Orange password', { exact: true }).fill('xyz9876');
  await page.getByLabel('MAC address of the Livebox').fill('021122AABBCC');
  await expect(next(page)).toBeEnabled();

  // TV box port: the ports come before this step, so it offers the way back.
  await page.getByRole('button', { name: 'Choose the port' }).click();
  await expect(heading(page)).toHaveText('What is each port for?');
  if (!isMobile) {
    await page
      .getByRole('list', { name: /^Router ports/ })
      .getByRole('button', { name: /^Port 4,/ })
      .click();
    await page.getByRole('radio', { name: /^TV box/ }).click();
    await expect(page.getByRole('region', { name: 'TV box port' })).toContainText('Experimental');
  }
  await next(page).click();
  if (!isMobile) await expect(page.getByText('TV box on port 4 (experimental).')).toBeVisible();
  await expect(page.getByLabel('Orange login')).toHaveValue('fti/abc1234');
  await expect(next(page)).toBeEnabled();
  await next(page).click();
  await expect(heading(page)).toHaveText('Set up your home network');
});

test('Internet: SFR in the wizard needs nothing typed, Bouygues the MAC address (#425)', async ({ page }) => {
  await openInternet(page);
  const single = page.getByRole('radio', { name: 'Single connection' });
  await single.focus();
  await page.keyboard.press('Space');
  await page.getByRole('radio', { name: 'Bouygues Telecom · experimental' }).click();
  await expect(page.getByText('answered on DHCP')).toHaveCount(0);
  await expect(next(page)).toBeDisabled();
  await page.getByLabel('MAC address of the Bbox').fill('021122AABBCC');
  await expect(next(page)).toBeEnabled();
  // Free: not before its package is there.
  await page.getByRole('radio', { name: 'Free · experimental' }).click();
  await page.getByLabel('MAC address of the Freebox').fill('021122AABBCC');
  await expect(page.getByText('while the router still has internet')).toBeVisible();
  await expect(next(page)).toBeDisabled();
  await page.getByRole('radio', { name: 'SFR / RED · experimental' }).click();
  await expect(page.getByText('Keep the box.')).toBeVisible();
  await expect(page.getByText('answered on DHCP')).toHaveCount(0);
  await expect(next(page)).toBeEnabled();
  await next(page).click();
  await expect(heading(page)).toHaveText('Set up your home network');
});
