import { expect, test } from '@playwright/test';

// Shared states (#20), exercised in the gallery's States section, which runs on its own mock router.
test.describe('states', () => {
  test('installs a missing package through the install card', async ({ page }) => {
    await page.goto('./?gallery');
    const pane = page.getByRole('group', { name: 'States, light' });
    await expect(pane.getByRole('heading', { name: 'Traffic per device needs nlbwmon' })).toBeVisible();
    await expect(pane.getByRole('link', { name: 'Learn more' })).toHaveAttribute('target', '_blank');

    await pane.getByRole('button', { name: 'Install nlbwmon (184 KB)' }).click();
    const dialog = page.getByRole('dialog', { name: 'Install nlbwmon?' });
    await expect(dialog).toContainText('184 KB of storage');
    await dialog.getByRole('button', { name: 'Install', exact: true }).click();
    await expect(dialog).toBeHidden();

    await expect(pane.getByText('Installing nlbwmon…')).toBeVisible();
    await expect(pane.getByRole('meter', { name: 'Installing nlbwmon…' })).toBeVisible();
    // The mock's apk run takes 6 s; then the feature list refreshes and the gate shows the feature.
    await expect(pane.getByText('Traffic per device is on.')).toBeVisible({ timeout: 15_000 });
    await expect(
      page.getByRole('region', { name: 'Notifications' }).getByText('nlbwmon installed'),
    ).toBeVisible();
    // Both themes share the store: the dark pane updated too.
    await expect(
      page.getByRole('group', { name: 'States, dark' }).getByText('Traffic per device is on.'),
    ).toBeVisible();
  });

  test('a failed install shows the reason and the installer log', async ({ page }) => {
    await page.goto('./?gallery');
    const pane = page.getByRole('group', { name: 'States, light' });
    await pane.getByRole('button', { name: 'Make the next install fail' }).click();
    await pane.getByRole('button', { name: /Install nlbwmon/ }).click();
    await page.getByRole('dialog').getByRole('button', { name: 'Install', exact: true }).click();
    await expect(
      pane.getByRole('alert').filter({ hasText: 'nlbwmon could not be installed.' }),
    ).toBeVisible();
    const card = pane.getByRole('region', { name: 'Traffic per device needs nlbwmon' });
    await card.getByText('Technical details').click();
    await expect(card.getByText(/no such package/)).toBeVisible();
    await pane.getByRole('button', { name: 'Try again' }).click();
    await expect(page.getByRole('dialog', { name: 'Install nlbwmon?' })).toBeVisible();
  });

  test('error banner retries and opens its details from the keyboard', async ({ page }) => {
    await page.goto('./?gallery');
    const pane = page.getByRole('group', { name: 'States, light' });
    await expect(pane.getByText('Orbo could not load the Wi-Fi status.')).toBeVisible();
    const summary = pane.getByText('Technical details').first();
    await summary.focus();
    await page.keyboard.press('Enter');
    await expect(pane.getByText(/Call: iwinfo\.info/)).toBeVisible();

    // A live resource: switch loads to failing, reload, see the error, then recover with Retry.
    await expect(pane.getByText('3 Wi-Fi networks · 19 devices on Wi-Fi')).toBeVisible();
    await pane.getByRole('button', { name: 'Make loads fail' }).click();
    await pane.getByRole('button', { name: 'Reload' }).click();
    await expect(pane.getByText('Something went wrong on the router.')).toBeVisible();
    await pane.getByRole('button', { name: 'Loads fail' }).click();
    await pane.getByRole('button', { name: 'Retry' }).last().click();
    await expect(pane.getByText('3 Wi-Fi networks · 19 devices on Wi-Fi')).toBeVisible();
  });

  test('lost connection banner counts down and clears when the router answers', async ({ page }) => {
    await page.goto('./?gallery');
    const pane = page.getByRole('group', { name: 'States, light' });
    const banner = page.getByText('Connection to the router lost.');
    await expect(banner).toBeHidden();
    await pane.getByRole('button', { name: 'Lose connection' }).click();
    await expect(banner).toBeVisible();
    await expect(page.getByText(/Reconnecting in \d s…/)).toBeVisible();
    await page.getByRole('button', { name: 'Retry now' }).click();
    await expect(banner).toBeVisible();
    await pane.getByRole('button', { name: 'Bring the router back' }).click();
    await page.getByRole('button', { name: 'Retry now' }).click();
    await expect(banner).toBeHidden();
  });

  test('skeletons stop pulsing with reduced motion', async ({ page }) => {
    await page.emulateMedia({ reducedMotion: 'reduce' });
    await page.goto('./?gallery');
    const skel = page.getByRole('group', { name: 'Loading devices' }).first().locator('.skel').first();
    expect(await skel.evaluate((el) => getComputedStyle(el).animationName)).toBe('none');
  });
});
