import { expect, test } from '@playwright/test';

// The component gallery (#9) ships in the demo build only, at ?gallery.
test.describe('component gallery', () => {
  test('renders every component in both themes without external requests', async ({ page, baseURL }) => {
    const origin = new URL(baseURL!).origin;
    const external: string[] = [];
    page.on('request', (r) => {
      if (new URL(r.url()).origin !== origin) external.push(r.url());
    });
    await page.goto('./?gallery');
    for (const theme of ['light', 'dark']) {
      const pane = page.getByRole('region', { name: `${theme} theme` });
      await expect(pane.getByRole('switch', { name: 'Guest network' })).toBeVisible();
      await expect(pane.getByRole('table', { name: 'Clients' })).toBeVisible();
      await expect(
        pane.getByRole('button', { name: /Port 3, LAN, 2.5 Gbps, you are connected here/ }),
      ).toBeVisible();
    }
    // The dark pane really uses the dark tokens.
    const bg = await page
      .getByRole('region', { name: 'dark theme' })
      .evaluate((el) => getComputedStyle(el).backgroundColor);
    expect(bg).toBe('rgb(14, 19, 27)');
    expect(external).toEqual([]);
  });

  test('theme switch forces light or dark', async ({ page }) => {
    await page.goto('./?gallery');
    const html = page.locator('html');
    await page.getByLabel('Page theme').selectOption('dark');
    await expect(html).toHaveAttribute('data-theme', 'dark');
    await page.reload();
    await expect(html).toHaveAttribute('data-theme', 'dark');
    await page.getByLabel('Page theme').selectOption('system');
    await expect(html).not.toHaveAttribute('data-theme', /.*/);
  });

  test('modal traps focus, closes on Esc and returns focus', async ({ page }) => {
    await page.goto('./?gallery');
    const trigger = page.getByRole('button', { name: 'Reboot router…' });
    await trigger.click();
    const dialog = page.getByRole('dialog', { name: 'Reboot the router?' });
    await expect(dialog).toBeVisible();
    await expect(page.getByRole('button', { name: 'Close' })).toBeFocused();
    for (let i = 0; i < 4; i++) await page.keyboard.press('Tab');
    await expect(dialog.locator(':focus')).toHaveCount(1);
    await page.keyboard.press('Escape');
    await expect(dialog).toBeHidden();
    await expect(trigger).toBeFocused();
  });

  test('toggles work from the keyboard', async ({ page }) => {
    await page.goto('./?gallery');
    const sw = page.getByRole('region', { name: 'light theme' }).getByRole('switch', { name: 'Pause kids' });
    await sw.focus();
    await expect(sw).not.toBeChecked();
    await page.keyboard.press('Space');
    await expect(sw).toBeChecked();
  });

  test('fits a 360 px phone with 44 px touch targets', async ({ page, isMobile }) => {
    test.skip(!isMobile, 'mobile only');
    await page.setViewportSize({ width: 360, height: 780 });
    await page.goto('./?gallery');
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
    expect(overflow).toBeLessThanOrEqual(0);
    const small = await page
      .getByRole('region', { name: 'light theme' })
      .locator('button:visible, select:visible, input:not([type=checkbox]):visible')
      .evaluateAll((els) =>
        els
          .map((el) => ({ el, r: el.getBoundingClientRect() }))
          .filter(({ el, r }) => !el.closest('table') && (r.height < 44 || r.width < 44))
          .map(
            ({ el, r }) =>
              `${el.tagName} ${el.textContent?.trim() || el.getAttribute('aria-label')} ${r.width}x${r.height}`,
          ),
      );
    expect(small).toEqual([]);
  });
});
