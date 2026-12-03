import { expect, test, type Page } from '@playwright/test';

// Topology (#37) on the demo build: map with uplinks, ports and Wi-Fi bands, keyboard navigation, detail panel, list view.

async function start(page: Page) {
  await page.goto('./#/topology');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('heading', { name: '2 uplinks, 3 Wi-Fi bands and 24 devices' })).toBeVisible();
}

test('keyboard moves between nodes and the panel follows', async ({ page }) => {
  await start(page);
  const map = page.getByRole('group', { name: /Network map of/ });
  const router = map.getByRole('button', { name: /Orbo Demo AX3000/ });
  await expect(router).toHaveAttribute('aria-pressed', 'true');
  await router.focus();
  await page.keyboard.press('ArrowRight');
  const port = map.locator('[data-node^="port:"]').first();
  await expect(port).toBeFocused();
  await expect(port).toHaveAttribute('aria-pressed', 'true');
  await expect(page.getByRole('heading', { name: /^Port \S+$/ })).toBeVisible();
  await page.keyboard.press('Home');
  await expect(map.getByRole('button', { name: /^Internet/ })).toBeFocused();
});

test('filter Wi-Fi, open a device, list view', async ({ page }) => {
  await start(page);
  const map = page.getByRole('group', { name: /Network map of/ });
  await page.getByRole('button', { name: /^Wi-Fi\s+19$/ }).click();
  await expect(map.getByText('Ethernet', { exact: true })).toHaveCount(0);
  await page.getByRole('button', { name: 'List' }).click();
  await expect(page.getByText('Network list')).toBeVisible();
  await page.getByRole('link', { name: 'Kids iPad' }).click();
  await expect(page).toHaveURL(/#\/clients\/3C:22:FB:90:11:AE$/);
});

test('draws connectors with arrows, no flow animation with reduced motion', async ({ page }) => {
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await start(page);
  const map = page.getByRole('group', { name: /Network map of/ });
  // Internet → 2 uplinks → router, router → 2 groups, 3 ports and 3 bands, and their devices.
  await expect(map.locator('svg.wires path.arrow')).toHaveCount(4 + 2 + 6 + 3 + 19);
  await expect(map.locator('svg.wires path.flow').first()).toBeHidden();
  await page.getByRole('button', { name: /^Wired\s+5$/ }).click();
  await expect(map.locator('svg.wires path.arrow')).toHaveCount(4 + 1 + 3 + 3);
});
