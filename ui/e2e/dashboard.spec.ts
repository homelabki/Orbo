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
  // #312: what is plugged in shows under its port in the panel.
  await expect(
    page.getByRole('list', { name: 'Router ports' }).getByText('Fiber ONT', { exact: true }),
  ).toBeVisible();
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

// #311: the Throughput chart moves every second in Live, with 1 h and 24 h next to it.
test('throughput: live chart every second, then 1 h and 24 h', async ({ page }) => {
  await start(page);
  const card = page.locator('section', { has: page.getByRole('heading', { name: 'Throughput' }) });
  await expect(card.getByRole('radio')).toHaveText(['Live', '1 h', '24 h']);
  await expect(card.getByRole('radio', { name: 'Live' })).toHaveAttribute('aria-checked', 'true');
  await expect(card.getByText('Last 3 minutes')).toBeVisible();
  const line = card.locator('path.line').first();
  await expect(line).toHaveAttribute('d', /L/, { timeout: 8000 });
  const first = await line.getAttribute('d');
  await expect.poll(async () => line.getAttribute('d'), { timeout: 3000 }).not.toBe(first);

  await card.getByRole('radio', { name: '1 h' }).click();
  await expect(card.getByText('Last hour')).toBeVisible();
  await expect(card.getByRole('img', { name: /in Mbps, last hour/ })).toBeVisible();

  await card.getByRole('radio', { name: '24 h' }).click();
  await expect(card.getByText('Last 24 hours')).toBeVisible();
  await expect(card.getByRole('img', { name: /in Mbps, last 24 hours/ })).toBeVisible();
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

// Quick toggles (#287): the Customize side sheet, keyboard only; saved on the router, so they survive a reload.
test('customize the quick toggles from the side sheet', async ({ page }) => {
  // a second parental group, so there is something to swap in when the four slots are full
  await page.goto('./#/parental');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await page.getByRole('button', { name: 'Create a group' }).click();
  const create = page.getByRole('dialog', { name: 'Create a group' });
  await create.getByRole('textbox', { name: 'Group name' }).fill('Teens');
  await create.getByRole('button', { name: 'Create a group' }).click();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();

  await page.goto('./#/');
  const tiles = page.getByRole('switch');
  await expect(tiles).toHaveCount(4);
  await page.getByRole('button', { name: 'Customize' }).click();
  const sheet = page.getByRole('dialog', { name: 'Quick toggles' });
  await expect(sheet.getByText('4 of 4 slots')).toBeVisible();

  // reorder with the keyboard: focus stays on the moved toggle
  await sheet.getByRole('button', { name: 'Move VPN server up' }).focus();
  await page.keyboard.press('Enter');
  await expect(tiles.nth(2)).toHaveAccessibleName('VPN server'); // the tiles behind follow live
  await expect(sheet.getByRole('button', { name: 'Move VPN server up' })).toBeFocused();
  await page.keyboard.press('Enter');
  await expect(sheet.getByRole('button', { name: 'Move VPN server up' })).toBeFocused();
  await expect(tiles.nth(1)).toHaveAccessibleName('VPN server');

  // full: swap in the new group instead of adding it
  await expect(sheet.getByRole('button', { name: 'Add Pause Teens' })).toHaveCount(0);
  await sheet.getByRole('button', { name: 'Swap in Pause Teens…' }).click();
  await expect(sheet.getByText('Which tile does Pause Teens replace?')).toBeVisible();
  await expect(sheet.getByRole('button', { name: 'Replace Guest Wi-Fi with Pause Teens' })).toBeFocused();
  await sheet.getByRole('button', { name: 'Replace Ad blocking with Pause Teens' }).click();
  await expect(page.getByRole('switch', { name: 'Pause Teens' })).toBeVisible();
  await expect(page.getByRole('switch', { name: 'Ad blocking' })).toHaveCount(0);

  // remove, then add back into the free slot
  await sheet.getByRole('button', { name: 'Remove Guest Wi-Fi from the dashboard' }).click();
  await expect(sheet.getByText('3 of 4 slots')).toBeVisible();
  await expect(page.getByRole('switch', { name: 'Guest Wi-Fi' })).toHaveCount(0);
  await sheet.getByRole('button', { name: 'Add Ad blocking' }).click();
  await expect(sheet.getByText('4 of 4 slots')).toBeVisible();
  await expect(sheet.getByRole('button', { name: 'Remove Ad blocking from the dashboard' })).toBeFocused(); // saved
  await sheet.getByRole('button', { name: 'Done' }).click();
  await expect(sheet).toHaveCount(0);

  const order = ['VPN server', 'Pause Kids', 'Pause Teens', 'Ad blocking'];
  for (const [i, name] of order.entries()) await expect(tiles.nth(i)).toHaveAccessibleName(name);
  await page.reload();
  for (const [i, name] of order.entries()) await expect(tiles.nth(i)).toHaveAccessibleName(name);
});
