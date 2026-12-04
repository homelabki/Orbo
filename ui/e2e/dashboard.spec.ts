import { expect, test, type Page } from '@playwright/test';

// Dashboard (#36) on the demo build: status, live values without layout shift, a quick toggle through safe apply.

async function start(page: Page) {
  await page.goto('./#/');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('heading', { name: 'Everything is running smoothly' })).toBeVisible();
}

test('status, uplinks, ports and alerts', async ({ page }) => {
  await start(page);
  await expect(
    page.getByText(/Fiber, and Cable is ready as a backup\. 24 devices are online\./),
  ).toBeVisible();
  await expect(page.getByText('Fiber · Port 1')).toBeVisible();
  await expect(page.getByText('Fiber ONT')).toBeVisible();
  await expect(page.getByText('Fiber went down. Switched to the backup connection.')).toBeVisible();
  await page.getByRole('link', { name: /24 devices/ }).click();
  await expect(page).toHaveURL(/#\/clients$/);
});

test('router memory and storage, like LuCI', async ({ page }) => {
  await start(page);
  await expect(page.getByRole('meter', { name: 'Disk (overlay)' })).toBeVisible();
  await expect(page.getByRole('meter', { name: 'Temporary (/tmp)' })).toBeVisible();
  await expect(page.getByRole('meter', { name: 'Cached' })).toBeVisible();
  await expect(page.getByText('512 MB total')).toBeVisible();
});

test('live values refresh without moving the layout', async ({ page }) => {
  await start(page);
  const stat = page.getByText('Download now').locator('..');
  await expect(stat).toContainText('Mbps');
  const quick = page.getByRole('switch', { name: 'Guest Wi-Fi' });
  const before = await quick.boundingBox();
  const first = await stat.textContent();
  await expect.poll(async () => stat.textContent(), { timeout: 8000 }).not.toBe(first);
  expect(await quick.boundingBox()).toEqual(before);
});

test('turn off guest Wi-Fi → review → apply → keep', async ({ page }) => {
  await start(page);
  const sw = page.getByRole('switch', { name: 'Guest Wi-Fi' });
  await expect(sw).toBeChecked();
  await sw.click({ force: true });
  await expect(page.getByText('Not applied yet')).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(sw).not.toBeChecked();
  await expect(page.getByText('Not applied yet')).toBeHidden();
});

// connection quality (#254): the last 24 hours of each uplink under the Internet card.
test('internet card sums up the connection quality of the last 24 hours', async ({ page }) => {
  await start(page);
  const q = page.getByTestId('quality');
  await expect(q).toContainText('Last 24 hours');
  await expect(q).toContainText(
    /Fiber\s*\d+(\.\d)? ms · jitter \d+(\.\d)? ms · \d+(\.\d)? % lost\s*1 outage, 4 min/,
  );
  await expect(q).toContainText(/Cable.*No outage/);
  await q.getByRole('link', { name: 'Connection quality' }).click();
  await expect(page).toHaveURL(/#\/internet$/);
  await expect(page.locator('#quality')).toBeVisible();
});
