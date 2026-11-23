import { expect, test, type Page } from '@playwright/test';

// Setup wizard, mesh node mode: Join a mesh (#29, board W4c), on the demo build ("Orbo-Home mesh" in range,
// board code 482 913 always accepted). In its own file so the step PRs do not collide in setup.spec.ts.

const heading = (page: Page) => page.getByRole('heading', { level: 1 });
const next = (page: Page) => page.getByRole('button', { name: /^Next: / });
const TITLE = 'Join an Orbo mesh';

async function openMesh(page: Page) {
  await page.goto('./#/setup');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await page.getByText('Mesh node', { exact: true }).click();
  await expect(page.getByText('Step 1 of 5')).toBeVisible();
  for (let i = 0; i < 4 && (await heading(page).textContent()) !== TITLE; i++) {
    await expect(next(page)).toBeEnabled();
    const before = await heading(page).textContent();
    await next(page).click();
    await expect(heading(page)).not.toHaveText(before ?? '');
  }
  await expect(heading(page)).toHaveText(TITLE);
  await expect(page.getByText('Step 3 of 5')).toBeVisible();
}

test('Mesh node: wrong code, then the board code over cable, then System', async ({ page }) => {
  await openMesh(page);
  await expect(page.getByText('Connect a cable to the main router for the pairing.')).toBeVisible();
  await expect(page.getByRole('radio', { name: /Orbo-Home mesh/ })).toBeChecked();
  await expect(next(page)).toBeDisabled();

  const code = page.getByLabel('Pairing code');
  await code.fill('111111');
  await page.getByRole('button', { name: 'Pair' }).click();
  await expect(page.getByText(/Wrong code\. .*\(4 tries left\)/)).toBeVisible();
  await expect(code).toBeFocused();

  await code.fill('');
  await code.pressSequentially('482913');
  await expect(code).toHaveValue('482 913');
  const wireless = page.getByRole('radio', { name: /Wireless backhaul/ });
  const wired = page.getByRole('radio', { name: /Cable backhaul/ });
  await expect(wireless).toHaveAttribute('aria-checked', 'true');
  await wireless.focus();
  await page.keyboard.press('ArrowRight');
  await expect(wired).toHaveAttribute('aria-checked', 'true');
  await expect(wired).toBeFocused();
  await code.press('Enter');

  await expect(page.getByText('Paired with orbo-home.')).toBeVisible();
  await expect(page.getByText('Wi-Fi copied: Orbo-Home, Orbo-Guest, Orbo-IoT.')).toBeVisible();
  await expect(page.getByText(/Finish the setup within (10:00|9:5\d)/)).toBeVisible();
  await expect(next(page)).toHaveText('Next: System');
  await next(page).click();
  await expect(page.getByText('Step 4 of 5')).toBeVisible();

  // Back keeps the pairing (and its countdown).
  await page.getByRole('button', { name: 'Back' }).click();
  await expect(heading(page)).toHaveText(TITLE);
  await expect(page.getByText('Paired with orbo-home.')).toBeVisible();
  await expect(next(page)).toBeEnabled();
});

test('Mesh node: pasting the code, and back to main router mode', async ({ page }) => {
  await openMesh(page);
  const code = page.getByLabel('Pairing code');
  await code.focus();
  // A synthetic paste event with text around the digits.
  await code.evaluate((el) => {
    const dt = new DataTransfer();
    dt.setData('text/plain', 'Code: 482-913');
    el.dispatchEvent(new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true }));
  });
  await expect(code).toHaveValue('482 913');
  await expect(page.getByRole('button', { name: 'Pair' })).toBeEnabled();

  await page.getByRole('button', { name: 'Set up as a main router instead' }).click();
  await expect(heading(page)).toHaveText('How does this router reach the internet?');
  await expect(page.getByText('Step 4 of 8')).toBeVisible();
});

test('Join a mesh fits 360 px with 44 px targets, light and dark', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'mobile only');
  await page.setViewportSize({ width: 360, height: 780 });
  await openMesh(page);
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
