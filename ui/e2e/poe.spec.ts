import AxeBuilder from '@axe-core/playwright';
import { expect, test, type Page } from '@playwright/test';

// PoE per port (#402) on the demo switch: power, restart, off through safe apply, the warnings.

interface Demo {
  switchScenario(o?: { ports?: number; setUp?: boolean }): void;
  fastForward(seconds: number): void;
}
const demo = (page: Page, fn: (d: Demo) => void) =>
  page.evaluate(`(${fn.toString()})(window.__orboDemo)`) as Promise<void>;

async function start(page: Page, onSwitch = true) {
  await page.goto('./#/lan');
  await expect(page.getByRole('button', { name: 'Sign in' })).toBeVisible();
  if (onSwitch) {
    await demo(page, (d) => d.switchScenario({ ports: 28 }));
    await page.reload();
  }
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
}
const pick = (page: Page, n: number) =>
  page
    .getByRole('group', { name: 'Router ports and their roles' })
    .getByRole('button', { name: new RegExp(`^Port ${n},`) })
    .click();

test('power per port and in all; restart a device', async ({ page, isMobile }) => {
  if (isMobile) await page.setViewportSize({ width: 360, height: 740 });
  await start(page);
  await expect(page.getByTestId('poe-total')).toContainText('23.3 W of 370 W used');
  const details = page.getByTestId('port-details');
  await pick(page, 12);
  await expect(details).toContainText('On · 4.6 W');
  await pick(page, 27);
  await expect(details).toContainText('Port 27');
  await expect(details).not.toContainText('PoE');

  await pick(page, 12);
  await details.getByRole('button', { name: 'Restart the device' }).click();
  const dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Garden camera loses its power for about ten seconds');
  await expect(dialog.getByRole('alert')).toHaveCount(0);
  await dialog.getByRole('button', { name: 'Restart now' }).click();
  await expect(details).toContainText('Restarting the device…');
  await expect(details.getByRole('button', { name: 'Turn PoE off' })).toBeDisabled();
  await demo(page, (d) => d.fastForward(20));
  await expect(details).toContainText('On · 4.6 W');
  expect(
    await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
  ).toBeLessThanOrEqual(0);
});

test('off goes through safe apply, and comes back without Keep', async ({ page, isMobile }) => {
  test.skip(isMobile, 'same flow');
  await start(page);
  const details = page.getByTestId('port-details');
  await pick(page, 2);
  await details.getByRole('button', { name: 'Turn PoE off' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Turn off' }).click();
  await expect(details).toContainText('On, off once applied');
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await expect(page.getByRole('dialog')).toContainText('Only the power of these ports changes.');
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await expect(page.getByRole('button', { name: 'Keep changes' })).toBeVisible();
  await expect(details.getByRole('button', { name: 'Turn PoE on' })).toBeVisible();
  await expect(details).not.toContainText('once applied', { timeout: 15_000 });
  await demo(page, (d) => d.fastForward(70));
  // Rolled back: the power is on, the change waits again.
  await expect(details).toContainText('On, off once applied', { timeout: 15_000 });
});

test('the own port and the main router: a clear warning first', async ({ page }) => {
  await start(page);
  const details = page.getByTestId('port-details');
  const dialog = page.getByRole('dialog');
  await pick(page, 1);
  await expect(details).toContainText('On, nothing takes power');
  await expect(details.getByRole('button', { name: 'Restart the device' })).toHaveCount(0);
  await details.getByRole('button', { name: 'Turn PoE off' }).click();
  await expect(dialog).toContainText('The main router is behind this port');
  await expect(dialog.getByRole('button', { name: 'Turn off anyway' })).toBeVisible();
  await dialog.getByRole('button', { name: 'Cancel' }).click();
  await pick(page, 3);
  await details.getByRole('button', { name: 'Turn PoE off' }).click();
  await expect(dialog).toContainText('You are connected through this port');
  const r = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
  expect(r.violations.map((v) => `${v.id} ${v.nodes[0]?.target}`)).toEqual([]);
  await dialog.getByRole('button', { name: 'Turn off anyway' }).click();
  await expect(page.getByRole('button', { name: 'Review and apply' })).toBeVisible();
});

test('nothing about PoE on a device without it', async ({ page, isMobile }) => {
  test.skip(isMobile, 'same page');
  await start(page, false);
  await expect(page.getByRole('heading', { name: 'Ports', exact: true })).toBeVisible();
  await page.waitForTimeout(500);
  await expect(page.locator('main')).not.toContainText('PoE');
});
