import { expect, test, type Page } from '@playwright/test';

// Settings (#64) on the demo build: password change, hostname through safe apply, Force HTTPS staged
// on Orbo's own instance, theme, About (quick toggles live on the dashboard, #287).

async function start(page: Page) {
  await page.goto('./#/settings');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Settings');
}

test('change the root password', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Change password' }).click();
  const dialog = page.getByRole('dialog', { name: 'Change the root password' });
  await dialog.getByLabel('New password').fill('copper-lantern-river-42');
  await dialog.getByLabel('Type it again').fill('copper-lantern-river-4');
  await expect(dialog.getByText('The two passwords are different')).toBeVisible();
  await dialog.getByLabel('Type it again').fill('copper-lantern-river-42');
  await dialog.getByRole('button', { name: 'Change password' }).click();
  await expect(page.getByText('Password changed')).toBeVisible();
});

test('rename the router → apply → keep', async ({ page }) => {
  await start(page);
  await page.getByRole('textbox', { name: 'Hostname' }).fill('gateway');
  // mdns (#317): the hint shows the mDNS name, lowercase.
  await expect(page.getByText('Reachable as gateway.local', { exact: true })).toBeVisible();
  await page.getByRole('textbox', { name: 'Hostname' }).fill('Gateway');
  await expect(
    page.getByText('Reachable as gateway.local (case does not matter; lowercase is suggested)'),
  ).toBeVisible();
  await page.getByRole('textbox', { name: 'Hostname' }).fill('gateway');
  await page.getByRole('button', { name: 'Save' }).first().click();
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(page.getByRole('textbox', { name: 'Hostname' })).toHaveValue('gateway');
});

test('Force HTTPS is staged, theme, no quick toggles', async ({ page }) => {
  await start(page);
  await page.getByRole('switch', { name: /Force HTTPS/ }).click();
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('radio', { name: 'Dark' }).click();
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
  // Quick toggles are chosen on the dashboard only (#287).
  await expect(page.getByText('No telemetry, no external calls.', { exact: false })).toBeVisible();
  await expect(page.getByText('Quick toggles')).toHaveCount(0);
  await expect(page.getByRole('checkbox', { name: 'VPN server' })).toHaveCount(0);
});

test('dark theme at phone width has no horizontal page scroll', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'dark' });
  await page.setViewportSize({ width: 360, height: 800 });
  await start(page);
  await expect(page.getByRole('heading', { name: /Sign-in, the router/ })).toBeVisible();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  expect(overflow).toBeLessThanOrEqual(0);
});

// self-update (#225): Settings › About checks the Orbo feed and updates Orbo through an apk job.
test('About: check the key, update Orbo to the next release', async ({ page }) => {
  await start(page);
  const about = page.getByTestId('orbo-update');
  await expect(about.getByText(/Orbo \d+\.\d+\.\d+ is available/)).toBeVisible();
  await expect(about.getByRole('link', { name: /Release notes/ })).toHaveAttribute(
    'href',
    /^https:\/\/github\.com\/homelabki\/Orbo\/releases\/tag\/v\d+\.\d+\.\d+$/,
  );
  await expect(about.getByText('f876b083…5710')).toBeVisible();
  const next = (await about.getByText(/is available/).textContent())!.match(/\d+\.\d+\.\d+/)![0];
  await about.getByRole('button', { name: 'Update Orbo' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Update Orbo' }).click();
  await expect(about.getByText(/Updating Orbo… \d+%|Waiting for Orbo to restart/)).toBeVisible();
  await expect(page.getByText(`Orbo updated to ${next}`)).toBeVisible({ timeout: 20_000 });
  await expect(about.getByText(`Orbo ${next}`, { exact: true })).toBeVisible();
  await about.getByRole('button', { name: 'Check for updates' }).click();
  await expect(page.getByText('Orbo is up to date')).toBeVisible({ timeout: 20_000 });
});
