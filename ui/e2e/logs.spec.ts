import AxeBuilder from '@axe-core/playwright';
import { expect, test, type Page } from '@playwright/test';

// Logs & events (#62) on the demo build: the event timeline with filters, the live system log with
// filters, pause and download, smooth with a full 10 000-line buffer.

async function start(page: Page) {
  await page.goto('./#/logs');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Logs & events');
}

test('events: day groups and filters', async ({ page }) => {
  await start(page);
  await expect(page.getByRole('heading', { name: /events? today/ })).toBeVisible();
  await expect(page.getByRole('region', { name: /^Today,/ })).toBeVisible();
  await page.getByRole('button', { name: 'Security' }).click();
  const items = page.locator('.events li');
  const n = await items.count();
  for (let i = 0; i < n; i++) await expect(items.nth(i)).toHaveAttribute('data-kind', 'security');
});

// #333: the demo's "today" still holds the board's events just after midnight and just before it.
for (const [h, m] of [
  [0, 2],
  [23, 59],
] as const)
  test(`events: today at ${h}:${String(m).padStart(2, '0')}`, async ({ page }) => {
    await page.clock.setFixedTime(new Date(2026, 11, 6, h, m, 30));
    await start(page);
    await expect(page.getByRole('heading', { name: /^9 events today/ })).toBeVisible();
    await expect(page.getByRole('region', { name: /^Today,/ })).toBeVisible();
    await expect(page.getByRole('region', { name: /^Yesterday,/ })).toBeVisible();
  });

test('system log: filter, pause, download', async ({ page }) => {
  await start(page);
  await page.getByRole('radio', { name: 'System log' }).click();
  const log = page.getByRole('log');
  await expect(log).toHaveAttribute('aria-label', /System log, 1,?862 lines/);
  await page.getByRole('textbox', { name: 'Filter lines' }).fill('DPT=23');
  await expect(log.locator('.line').first()).toContainText('DPT=23');
  await page.getByRole('combobox', { name: 'Level' }).selectOption('err');
  await page.getByRole('textbox', { name: 'Filter lines' }).fill('');
  await expect(log.locator('.line').first()).toContainText('daemon.err');
  await page.getByRole('button', { name: 'Pause live' }).click();
  await expect(page.getByRole('button', { name: 'Resume live' })).toBeVisible();
  const download = page.waitForEvent('download');
  await page.getByRole('button', { name: 'Download log' }).click();
  expect((await download).suggestedFilename()).toMatch(/^system-log-\d{4}-\d{2}-\d{2}\.txt$/);
});

test('stays responsive with 10 000 lines', async ({ page }) => {
  await start(page);
  await page.getByRole('radio', { name: 'System log' }).click();
  await expect(page.getByRole('log')).toBeVisible();
  // Grow the demo log: two days ahead, the poll merges up to the 10 000-line cap.
  for (let i = 0; i < 6; i++) {
    await page.evaluate(() =>
      (window as unknown as { __orboDemo: { fastForward(s: number): void } }).__orboDemo.fastForward(
        1862 * 7,
      ),
    );
    await page.waitForTimeout(3500);
  }
  const log = page.getByRole('log');
  await expect(log).toHaveAttribute('aria-label', /System log, 10,?000 lines/);
  const rows = await log.locator('.line').count();
  expect(rows).toBeLessThan(120);
  const t0 = Date.now();
  await page.getByRole('textbox', { name: 'Filter lines' }).fill('hostapd');
  await expect(log.locator('.line').first()).toContainText('hostapd');
  expect(Date.now() - t0).toBeLessThan(2000);
});

test('dark theme at phone width has no horizontal page scroll', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'dark' });
  await page.setViewportSize({ width: 360, height: 800 });
  await start(page);
  await expect(page.getByRole('heading', { name: /events? today/ })).toBeVisible();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
});

// change history (#399)
test('changes: what changed, undo through safe apply, and the backup from before', async ({ page }) => {
  await start(page);
  await page.getByRole('radio', { name: 'Changes' }).click();
  const list = page.getByRole('list', { name: 'Changes' });
  const entry = (id: number) => list.locator(`[data-entry="${id}"]`);
  await expect(entry(3)).toContainText('Port forwarding');
  await expect(entry(3)).toContainText('by root');
  await entry(3).getByText('What changed').click();
  await expect(entry(3)).toContainText('Firewall · NAS photos · internal port: 5000 → 5001');
  await expect(entry(2)).toContainText('Changed outside Orbo');
  await expect(entry(1)).toContainText('may be a password');
  await expect(entry(1).getByRole('button', { name: /^Undo/ })).toBeHidden();
  const axe = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
  expect(axe.violations.map((v) => v.id)).toEqual([]);

  await page.getByRole('button', { name: 'Undo Port forwarding' }).click();
  const dialog = page.getByRole('dialog', { name: 'Review 1 change' });
  await expect(dialog).toContainText('Undo: Port forwarding');
  await dialog.getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(entry(4)).toContainText('Undo: Port forwarding');
  await expect(entry(3)).toContainText('Undone');

  await entry(3).getByRole('link', { name: 'Compare with the backup from before' }).click();
  await expect(page.getByRole('dialog', { name: /^Copy of/ })).toBeVisible();
});
