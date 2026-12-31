import AxeBuilder from '@axe-core/playwright';
import { expect, test, type Page } from '@playwright/test';

// Switch mode (#401) on the demo build: a managed switch with 28 or 52 ports, no WAN port and no radio.

interface Demo {
  switchScenario(o?: { ports?: number; setUp?: boolean }): void;
  fastForward(seconds: number): void;
}
const demo = (page: Page, fn: (d: Demo) => void) =>
  page.evaluate(`(${fn.toString()})(window.__orboDemo)`) as Promise<void>;
const heading = (page: Page) => page.getByRole('heading', { level: 1 });

async function start(page: Page, scenario: (d: Demo) => void, hash = '') {
  await page.goto(`./${hash}`);
  await expect(page.getByRole('button', { name: 'Sign in' })).toBeVisible();
  await demo(page, scenario);
  await page.reload();
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
}
const fits = async (page: Page) =>
  expect(
    await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
  ).toBeLessThanOrEqual(0);

test('52 ports: the panel, one port, and the screens a switch has', async ({ page, isMobile }) => {
  if (isMobile) await page.setViewportSize({ width: 360, height: 740 });
  await start(page, (d) => d.switchScenario(), '#/lan');
  await expect(page.getByRole('heading', { name: '15 of 52 ports in use' })).toBeVisible();
  const panel = page.getByRole('group', { name: 'Router ports and their roles' });
  await expect(panel.getByRole('button')).toHaveCount(52);
  await fits(page);
  const last = panel.getByRole('button', { name: /^Port 52,/ });
  expect((await last.boundingBox())!.height).toBeGreaterThanOrEqual(44);
  // The panel's ports stay inside it.
  const box = (await panel.boundingBox())!;
  const p11 = (await panel.getByRole('button', { name: /^Port 11,/ }).boundingBox())!;
  expect(p11.x + p11.width).toBeLessThanOrEqual(box.x + box.width + 1);

  const details = page.getByTestId('port-details');
  await expect(details).toContainText('Port 3 · Desk PC');
  await panel.getByRole('button', { name: /^Port 1, Trunk, .*Main router/ }).click();
  await expect(details).toContainText('All networks');
  await panel.getByRole('button', { name: /^Port 12,/ }).click();
  await expect(details).toContainText('Smart home · VLAN 30');
  await expect(details.getByRole('link', { name: 'Garden camera' })).toBeVisible();
  await expect(details).toContainText(/\d Mbps/, { timeout: 15_000 });

  if (isMobile) await page.getByRole('button', { name: 'Open menu' }).click();
  const nav = page.getByRole('navigation').filter({ visible: true }).first();
  await expect(nav.getByRole('link', { name: 'LAN & VLANs' })).toBeVisible();
  for (const name of ['Internet', 'Wi-Fi', 'Firewall', 'DNS'])
    await expect(nav.getByRole('link', { name, exact: true })).toHaveCount(0);
});

// cable health (#393)
test('cable health lists the ports in use, not 52 lines', async ({ page, isMobile }) => {
  if (isMobile) await page.setViewportSize({ width: 360, height: 740 });
  await start(page, (d) => d.switchScenario(), '#/lan');
  const card = page.locator('#cables');
  await expect(card.getByText('Port 6 is slower than usual: 100 Mbps instead of 1 Gbps')).toBeVisible();
  await card.getByText('Usual speed of each port').click();
  await expect(card.getByRole('listitem')).toHaveCount(15);
  await fits(page);
  await card.screenshot({ path: test.info().outputPath('cables.png') });
  await card.getByRole('button', { name: 'This speed is normal' }).click();
  await expect(card.getByText(/No slow link, damaged data or loop found/)).toBeVisible();
});

test('a role change is applied, and undone by itself without Keep', async ({ page, isMobile }) => {
  test.skip(isMobile, 'same flow');
  await start(page, (d) => d.switchScenario(), '#/lan');
  await page.getByRole('button', { name: 'Edit port roles' }).click();
  const panel = page.getByRole('group', { name: 'Router ports, choose one to change its role' });

  // The browser's own port: asks first.
  await panel.getByRole('button', { name: /^Port 3,/ }).click();
  await page.getByRole('radio', { name: /^Guests/ }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Use Guests anyway' }).click();
  await expect(page.getByText('You are connected through port 3.', { exact: true })).toBeVisible();

  await page.getByRole('button', { name: 'Save port roles' }).click();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await expect(page.getByRole('button', { name: 'Keep changes' })).toBeVisible();
  await demo(page, (d) => d.fastForward(70));
  await expect(page.getByText(/rolled back|previous settings/i).first()).toBeVisible({ timeout: 15_000 });
});

test('first run: switch mode is proposed, set up in five steps', async ({ page }) => {
  await start(page, (d) => d.switchScenario({ ports: 28, setUp: false }));
  await expect(heading(page)).toHaveText('Welcome to Orbo');
  await expect(page.getByText('Step 1 of 5').first()).toBeVisible();
  const next = page.getByRole('button', { name: /^Next: / });
  await next.click();
  await page.getByLabel('New password', { exact: true }).fill('correct-horse-9!');
  await page.getByLabel('Type it again', { exact: true }).fill('correct-horse-9!');
  await next.click();
  await expect(heading(page)).toHaveText('What is each port for?');
  await expect(page.getByText('This device is set up as a switch.')).toBeVisible();
  await fits(page);
  await page.getByRole('radio', { name: /^Router/ }).click();
  await next.click();
  await expect(heading(page)).toHaveText('Last details');
  await next.click();
  await expect(heading(page)).toHaveText('Review and apply');
  await expect(page.getByText('27 for home devices, 1 for the router and access points.')).toBeVisible();
  await expect(page.getByText('Local network', { exact: true })).toHaveCount(0);
  await fits(page);
  await page.getByRole('button', { name: 'Apply settings' }).click();
  await expect(page.getByText('Switch mode is on. Reconnect to keep it')).toBeVisible();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await page.getByRole('button', { name: 'Go to the dashboard' }).click();
  await expect(page.getByRole('heading', { name: 'Switch behind 192.168.1.1' })).toBeVisible();
});

for (const theme of ['light', 'dark'] as const)
  test(`accessibility, ${theme}`, async ({ page, isMobile }) => {
    test.skip(isMobile, 'contrast and names do not depend on the viewport');
    await page.emulateMedia({ colorScheme: theme, reducedMotion: 'reduce' });
    await start(page, (d) => d.switchScenario(), '#/lan');
    for (const s of ['lan', 'dashboard', 'internet', 'topology']) {
      await page.goto(`./#/${s}`);
      await page.waitForTimeout(800);
      const r = await new AxeBuilder({ page })
        .withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'])
        .analyze();
      expect(r.violations.map((v) => `${s}: ${v.id} ${v.nodes[0]?.target}`)).toEqual([]);
    }
  });

test('follows the main router from Settings, and stops', async ({ page }) => {
  await start(page, (d) => d.switchScenario(), '#/settings');
  const card = page.locator('#ap-updates');
  const code = await page.evaluate(
    () =>
      'ORBOW1-' +
      btoa(
        JSON.stringify({ v: 1, i: 'a'.repeat(16), k: 'b'.repeat(64), a: '192.168.1.1', p: 8888, q: 8889 }),
      ),
  );
  await card.getByRole('textbox').fill(code);
  await card.getByRole('button').first().click();
  await expect(card.getByRole('switch').or(card.getByRole('checkbox'))).toBeVisible();
  await card.getByRole('button', { name: 'Stop following' }).click();
  await expect(card.getByRole('textbox')).toBeVisible();
});
