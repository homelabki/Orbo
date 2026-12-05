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

// Quick toggles (#287, #307): the Customize side sheet, drag and drop with the mouse and the keyboard;
// saved on the router, so they survive a reload.
test('customize the quick toggles from the side sheet', async ({ page }) => {
  // a second parental group, so there is something to swap in when the eight slots are full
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
  await expect(sheet.getByText('4 of 8 slots')).toBeVisible();
  const handle = (name: string) => sheet.getByRole('button', { name: new RegExp(`^Move ${name}, position`) });

  // reorder with the keyboard: arrow keys on the handle, focus stays on it, announced
  await handle('VPN server').focus();
  await page.keyboard.press('ArrowUp');
  await expect(tiles.nth(2)).toHaveAccessibleName('VPN server'); // the tiles behind follow live
  await expect(sheet.getByRole('button', { name: 'Move VPN server, position 3 of 4' })).toBeFocused();
  await expect(sheet.getByText('VPN server moved to position 3 of 4')).toBeAttached();
  await page.keyboard.press('ArrowUp');
  await expect(sheet.getByRole('button', { name: 'Move VPN server, position 2 of 4' })).toBeFocused();
  await expect(tiles.nth(1)).toHaveAccessibleName('VPN server');

  // drag and drop with the mouse: Guest Wi-Fi from the top to the bottom, a placeholder on the way
  const from = (await handle('Guest Wi-Fi').boundingBox())!;
  const last = (await sheet.locator('li.slot[data-id="adblock"]').boundingBox())!;
  await page.mouse.move(from.x + from.width / 2, from.y + from.height / 2);
  await page.mouse.down();
  await page.mouse.move(from.x + from.width / 2, last.y + last.height * 0.8, { steps: 12 });
  await expect(sheet.locator('li.slot.placeholder')).toHaveCount(1);
  await expect(sheet.locator('li.slot.placeholder')).toHaveAttribute('data-id', 'guest-wifi');
  await expect(sheet.locator('li.slot').last()).toHaveClass(/ghost/);
  await page.mouse.up();
  await expect(sheet.locator('li.slot.placeholder')).toHaveCount(0);
  for (const [i, name] of ['VPN server', 'Pause Kids', 'Ad blocking', 'Guest Wi-Fi'].entries())
    await expect(tiles.nth(i)).toHaveAccessibleName(name);

  // more kinds (#307): fill the eight slots
  for (const name of ['Main Wi-Fi', 'Office VPN', 'Tailscale', 'UPnP'])
    await sheet.getByRole('button', { name: `Add ${name}` }).click();
  await expect(sheet.getByText('8 of 8 slots')).toBeVisible();
  await expect(tiles).toHaveCount(8);

  // full: swap in the new group instead of adding it
  await expect(sheet.getByRole('button', { name: 'Add Pause Teens' })).toHaveCount(0);
  await sheet.getByRole('button', { name: 'Swap in Pause Teens…' }).click();
  await expect(sheet.getByText('Which tile does Pause Teens replace?')).toBeVisible();
  await expect(sheet.getByRole('button', { name: 'Replace VPN server with Pause Teens' })).toBeFocused();
  await sheet.getByRole('button', { name: 'Replace Ad blocking with Pause Teens' }).click();
  await expect(page.getByRole('switch', { name: 'Pause Teens' })).toBeVisible();
  await expect(page.getByRole('switch', { name: 'Ad blocking' })).toHaveCount(0);

  // remove, then add back into the free slot
  await sheet.getByRole('button', { name: 'Remove UPnP from the dashboard' }).click();
  await expect(sheet.getByText('7 of 8 slots')).toBeVisible();
  await expect(page.getByRole('switch', { name: 'UPnP' })).toHaveCount(0);
  await sheet.getByRole('button', { name: 'Add Ad blocking' }).click();
  await expect(sheet.getByText('8 of 8 slots')).toBeVisible();
  await expect(sheet.getByRole('button', { name: 'Remove Ad blocking from the dashboard' })).toBeFocused(); // saved
  await sheet.getByRole('button', { name: 'Done' }).click();
  await expect(sheet).toHaveCount(0);

  const order = [
    'VPN server',
    'Pause Kids',
    'Pause Teens',
    'Guest Wi-Fi',
    'Main Wi-Fi',
    'Office VPN',
    'Tailscale',
    'Ad blocking',
  ];
  for (const [i, name] of order.entries()) await expect(tiles.nth(i)).toHaveAccessibleName(name);
  await page.reload();
  for (const [i, name] of order.entries()) await expect(tiles.nth(i)).toHaveAccessibleName(name);
});
