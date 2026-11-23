import { expect, test, type Page } from '@playwright/test';

// Setup wizard step 1, welcome and restore from backup (#22) on the demo build. The mock accepts any gzip
// data as a backup and stages the demo identity (docs/api.md › Mock backend).

const demo = (page: Page, fn: (d: { firstRun(): void }) => unknown) =>
  page.evaluate(`(${fn.toString()})(window.__orboDemo)`);
const heading = (page: Page) => page.getByRole('heading', { level: 1 });

const gzip = (n: number) => {
  const b = Buffer.alloc(n);
  b[0] = 0x1f;
  b[1] = 0x8b;
  return b;
};

async function start(page: Page, firstRun = false) {
  await page.goto('./#/setup');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(heading(page)).toHaveText('Welcome to Orbo');
  if (firstRun) {
    await demo(page, (d) => d.firstRun());
    await page.reload();
    await expect(heading(page)).toHaveText('Welcome to Orbo');
  }
}

test('shows what Orbo found and what the wizard does', async ({ page }) => {
  await start(page);
  await expect(page.getByText('Orbo Demo AX3000')).toBeVisible();
  await expect(page.getByText('6 ports detected')).toBeVisible();
  await expect(page.getByText('3 radios detected')).toBeVisible();
  await expect(page.getByRole('heading', { name: 'What the wizard does' })).toBeVisible();
  await expect(page.getByText('This router is already set up.')).toBeVisible();
  await page.getByText('Mesh node', { exact: true }).click();
  await expect(page.getByText('Step 1 of 5')).toBeVisible();
});

test('first run: restore a backup, keep it, and the router is set up', async ({ page }) => {
  await start(page, true);
  await expect(page.getByText('This router is already set up.')).toHaveCount(0);
  const chooser = page.waitForEvent('filechooser');
  await page.getByRole('button', { name: 'Restore from backup' }).click();
  await (
    await chooser
  ).setFiles({ name: 'backup-orbo-home.tar.gz', mimeType: 'application/gzip', buffer: gzip(6000) });
  const keep = page.getByRole('button', { name: 'Keep changes' });
  await expect(keep).toBeVisible();
  await expect(page.getByText(/Restoring: dhcp, firewall/)).toBeVisible();
  await keep.click();
  await expect(page.getByText('Backup restored.')).toBeVisible();
  await page.getByRole('button', { name: 'Go to the dashboard' }).click();
  await expect(page).toHaveURL(/#\/$/);
});

test('a backup too large for the browser upload is explained', async ({ page }) => {
  await start(page);
  await page.getByLabel('Backup file (.tar.gz)').setInputFiles({
    name: 'full.tar.gz',
    mimeType: 'application/gzip',
    buffer: gzip(60_000),
  });
  await expect(page.getByText('full.tar.gz cannot be restored.')).toBeVisible();
  await expect(page.getByText(/can be up to 36 KB/)).toBeVisible();
});
