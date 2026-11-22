import { expect, test, type Page } from '@playwright/test';

// Safe apply (#13) on the demo build: pending banner, review, countdown, keep, revert, failure and rollback.
// "Try safe apply" in the demo strip stages two labelled Wi-Fi changes (5 GHz channel and width).

type Demo = {
  failNextApply(check: string): void;
  fastForward(seconds: number): void;
  applyFromOtherSession(changes?: number): boolean;
};
const demo = (page: Page, fn: (d: Demo) => unknown) => page.evaluate(`(${fn.toString()})(window.__orboDemo)`);

async function start(page: Page) {
  await page.goto('./#/wifi');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Wi-Fi');
}

async function stageAndApply(page: Page) {
  await page.getByRole('button', { name: 'Try safe apply' }).click();
  await expect(page.getByText('2 pending changes:')).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page
    .getByRole('dialog', { name: 'Review 2 changes' })
    .getByRole('button', { name: 'Apply with rollback' })
    .click();
  // Wait until the router answered (not just "Applying…"), so fastForward moves the countdown.
  await expect(page.getByRole('button', { name: 'Keep changes' })).toBeVisible();
}

const banner = (page: Page) => page.getByRole('region', { name: 'Confirm changes' });
const pill = (page: Page) => page.locator('[data-apply-pill]');

test('stage → review → apply → keep', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Try safe apply' }).click();
  await expect(page.getByText('2 pending changes:')).toBeVisible();
  await expect(page.getByText('5 GHz channel, 5 GHz channel width')).toBeVisible();
  await expect(pill(page)).toHaveText('2 pending');

  await page.getByRole('button', { name: 'Review and apply' }).click();
  const dialog = page.getByRole('dialog', { name: 'Review 2 changes' });
  await expect(dialog).toContainText('Wi-Fi restarts for about 10 seconds');
  await expect(dialog.getByRole('rowheader', { name: '5 GHz channel', exact: true })).toBeVisible();
  await dialog.getByText('Advanced details').click();
  await expect(dialog).toContainText("wireless.radio1.channel='36'");
  await dialog.getByRole('button', { name: 'Apply with rollback' }).click();

  await expect(banner(page)).toContainText('Changes applied.');
  await expect(page.getByRole('button', { name: 'Keep changes' })).toBeFocused();
  await expect(pill(page)).toHaveText(/Confirm · \d+ s/);
  await expect(banner(page).getByRole('listitem')).toHaveText([
    /Internet/,
    /Home network/,
    /This page/,
    /DNS/,
  ]);
  await expect(banner(page)).toContainText('✓ DNS', { timeout: 8000 });
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(banner(page)).toBeHidden();
  await expect(pill(page)).toBeHidden();
});

test('apply → revert → changes are pending again → discard', async ({ page }) => {
  await start(page);
  await stageAndApply(page);
  await page.getByRole('button', { name: 'Revert now' }).click();
  await expect(page.getByText('Changes reverted.')).toBeVisible();
  await expect(page.getByText('Your changes are still pending')).toBeVisible();
  await expect(pill(page)).toHaveText('2 pending');
  await page.getByRole('button', { name: 'Discard' }).click();
  await expect(page.getByText('Changes discarded')).toBeVisible();
  await expect(pill(page)).toBeHidden();
});

test('a failed health check rolls back, then Try again and keep', async ({ page }) => {
  await start(page);
  await demo(page, (d) => d.failNextApply('wan'));
  await stageAndApply(page);
  // The WAN check fails after its 30 s grace period.
  await demo(page, (d) => d.fastForward(30));
  await expect(banner(page)).toContainText('Health check failed:');
  await expect(banner(page)).toContainText('Internet stopped working');
  await expect(page.getByText(/Internet stopped working, so the router went back/)).toBeVisible({
    timeout: 8000,
  });
  await page.getByRole('button', { name: 'Try again' }).click();
  await expect(banner(page)).toContainText('Changes applied.');
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
});

test('nobody confirms: the router rolls back when the timer ends', async ({ page }) => {
  await start(page);
  await stageAndApply(page);
  await demo(page, (d) => d.fastForward(60));
  await expect(page.getByText(/because nobody confirmed within 60 seconds/)).toBeVisible();
  await expect(page.getByRole('button', { name: 'Try again' })).toBeVisible();
});

test('a reload during the countdown restores it from the router', async ({ page }) => {
  await start(page);
  await stageAndApply(page);
  await demo(page, (d) => d.fastForward(20));
  await page.reload();
  await expect(banner(page)).toBeVisible();
  const left = Number(await banner(page).locator('.dial').textContent());
  expect(left).toBeGreaterThan(30);
  expect(left).toBeLessThanOrEqual(40);
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
});

test('an apply from another session blocks ours', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Try safe apply' }).click();
  await expect(pill(page)).toHaveText('2 pending');
  await demo(page, (d) => d.applyFromOtherSession(1));
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('button', { name: 'Apply with rollback' }).click();
  await expect(banner(page)).toContainText('Changes from another session are waiting.');
  await expect(page.getByRole('button', { name: 'Keep changes' })).toBeHidden();
});
