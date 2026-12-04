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

// mesh (#250): the demo home has no mesh nodes; the mesh scenario adds two satellites.
test('satellites on the map with the backhaul signal (mesh scenario)', async ({ page }) => {
  await start(page);
  await expect(page.getByRole('region', { name: 'Satellites' })).toHaveCount(0);
  await page.evaluate(() =>
    (window as unknown as { __orboDemo: { meshScenario(): void } }).__orboDemo.meshScenario(),
  );
  await page.reload();
  const map = page.getByRole('group', { name: /Network map of/ });
  const sat = map.locator('[data-node="sat:94:83:C4:2A:10:07"]');
  await expect(sat).toContainText('-61 dBm · 650/867 Mbps');
  await expect(map.locator('[data-node="sat:94:83:C4:2A:3F:51"]')).toContainText('through Satellite 10:07');
  await sat.click();
  await expect(page.getByRole('heading', { name: 'Satellite 10:07' })).toBeVisible();
  await expect(page.getByText('94:83:C4:2A:10:07')).toBeVisible();
  await page.getByRole('button', { name: 'List' }).click();
  await expect(page.getByText('Satellite 3F:51')).toBeVisible();
});
