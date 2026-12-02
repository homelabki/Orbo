// TEMPORARY (hosted runner diagnosis): prints what sticks out at 360 px.
import { test } from '@playwright/test';
for (const route of ['apps', 'logs', 'qos', 'settings']) {
  test(`debug overflow ${route}`, async ({ page }) => {
    await page.emulateMedia({ colorScheme: 'dark' });
    await page.setViewportSize({ width: 360, height: 800 });
    await page.goto(`./#/${route}`);
    await page.getByLabel('Password', { exact: true }).fill('demo');
    await page.getByRole('button', { name: 'Sign in' }).click();
    await page.waitForTimeout(1500);
    const out = await page.evaluate(() => {
      const w = document.documentElement.clientWidth;
      const rows: string[] = [
        `clientWidth=${w} inner=${window.innerWidth} scroll=${document.documentElement.scrollWidth} font=${getComputedStyle(document.body).fontFamily}`,
      ];
      for (const el of Array.from(document.querySelectorAll('body *'))) {
        const r = el.getBoundingClientRect();
        if (r.right > w + 0.5 && r.width > 0) {
          rows.push(
            `${el.tagName.toLowerCase()}.${(el.getAttribute('class') || '').replace(/\s+/g, '.')} right=${r.right.toFixed(1)} w=${r.width.toFixed(1)} text=${(el.textContent || '').trim().slice(0, 40)}`,
          );
        }
      }
      return rows.slice(0, 25).join('\n');
    });
    console.log(`=== ${route}\n${out}`);
  });
}
