import { expect, test, type Page } from '@playwright/test';

// Parental controls (#57) on the demo build: the Kids group, its weekly schedule, pause through safe
// apply, a new schedule, a device pause. The clock is fixed at Sun 22 Nov 2026, 14:02 Paris time.

const NOW = Date.UTC(2026, 10, 22, 13, 2);

async function start(page: Page) {
  await page.clock.setFixedTime(NOW);
  await page.goto('./#/parental');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Parental controls');
}

async function applyAndKeep(page: Page) {
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
}

test('shows the Kids group, its schedule and the devices', async ({ page }) => {
  await start(page);
  await expect(
    page.getByRole('heading', { name: 'Kids are online. Next pause tonight at 21:00.' }),
  ).toBeVisible();
  const members = page.getByRole('list', { name: 'Devices in Kids' });
  await expect(members.getByRole('listitem')).toHaveCount(2);
  await expect(members).toContainText('192.168.1.57');
  await expect(page.getByRole('switch', { name: 'Block adult content for this group' })).toBeChecked();
  await expect(page.getByRole('img', { name: /Weekly schedule: offline Monday 00:00–07:00/ })).toBeVisible();
  await expect(page.getByText('Now 14:02')).toBeVisible();
  const schedules = page.getByRole('list', { name: 'Schedules of Kids' });
  await expect(schedules).toContainText('Sun–Thu · 21:00–07:00');
  await expect(schedules).toContainText('Fri–Sat · 23:00–08:00');
  const old = page.getByRole('row', { name: /Old tablet/ });
  await expect(old).toContainText('Paused');
  await expect(old.getByRole('button', { name: 'Resume Old tablet' })).toBeVisible();
  await expect(page.getByText("option name 'School nights'")).toBeVisible();
});

test('pause Kids for 1 hour → apply → keep, then resume', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Pause for 1 hour' }).click();
  await expect(page.getByRole('dialog', { name: /Review \d+ changes?/ })).toContainText('Pause Kids');
  await applyAndKeep(page);
  await expect(page.getByRole('heading', { name: 'Kids are paused until today at 15:02.' })).toBeVisible();
  await page.getByRole('button', { name: 'Resume', exact: true }).click();
  await applyAndKeep(page);
  await expect(page.getByRole('heading', { name: /Kids are online/ })).toBeVisible();
});

test('add a schedule with the keyboard and stage it', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Add a schedule' }).click();
  const dialog = page.getByRole('dialog', { name: 'Add a schedule for Kids' });
  await dialog.getByLabel('Name').fill('Homework');
  // Weekdays only: drop Sunday, add Friday.
  await dialog.getByRole('checkbox', { name: 'Sunday' }).focus();
  await page.keyboard.press('Space');
  await dialog.getByRole('checkbox', { name: 'Friday' }).focus();
  await page.keyboard.press('Space');
  await dialog.getByLabel('Internet off from').fill('16:00');
  await dialog.getByLabel('Back on at').fill('18:00');
  await expect(dialog.getByText('Back on the same day.')).toBeVisible();
  await dialog.getByRole('button', { name: 'Add schedule' }).click();
  await expect(dialog).toBeHidden();
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await expect(page.getByRole('list', { name: 'Schedules of Kids' })).toContainText('Mon–Fri · 16:00–18:00');
});

test('pause one device from the table', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: /Show all devices/ }).click();
  await page.getByRole('button', { name: 'Pause Sams-iPhone' }).click();
  await expect(page.getByRole('dialog', { name: /Review \d+ changes?/ })).toContainText('A8:5C:2C:71:0B:9E');
  await applyAndKeep(page);
  await expect(page.getByRole('row', { name: /Sams-iPhone/ })).toContainText('Paused');
});
