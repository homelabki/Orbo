import { expect, test, type Page } from '@playwright/test';

// Wi-Fi (#44) on the demo build: networks with QR codes, on/off and edits through safe apply, radios and
// the channel advisor from the router's scan.

async function start(page: Page) {
  await page.goto('./#/wifi');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Wi-Fi');
}

async function applyAndKeep(page: Page) {
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
}

test('shows the networks, a local QR code and the channel advisor', async ({ page }) => {
  const external: string[] = [];
  page.on('request', (r) => {
    if (new URL(r.url()).hostname !== 'localhost') external.push(r.url());
  });
  await start(page);
  await expect(page.getByRole('heading', { name: /^3 Wi-Fi networks are on\./ })).toBeVisible();
  for (const ssid of ['Orbo-Home', 'Orbo-Guest', 'Orbo-IoT'])
    await expect(page.getByRole('article', { name: ssid })).toBeVisible();
  await page.getByRole('button', { name: 'Share Orbo-Guest' }).click();
  const share = page.getByRole('dialog', { name: 'Join Orbo-Guest' });
  await expect(share.getByRole('img', { name: 'QR code to join Orbo-Guest' })).toBeVisible();
  await share.getByRole('button', { name: 'Show' }).click();
  await expect(share.getByText('sunny-guest-2026')).toBeVisible();
  await share.getByRole('button', { name: 'Done' }).click();
  await expect(page.getByText(/Nearby networks per channel/)).toBeVisible({ timeout: 15_000 });
  await page.getByText('Advanced details').click();
  await expect(page.getByText("config wifi-device 'radio1'")).toBeVisible();
  expect(external).toEqual([]);
  for (const scheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme: scheme });
    expect(
      await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
    ).toBeLessThanOrEqual(0);
  }
});

test('turn guest Wi-Fi off → apply → keep', async ({ page }) => {
  await start(page);
  await page.getByRole('switch', { name: 'Orbo-Guest on' }).click();
  await applyAndKeep(page);
  await expect(page.getByRole('switch', { name: 'Orbo-Guest on' })).not.toBeChecked();
  await expect(page.getByRole('heading', { name: /^2 Wi-Fi networks are on\./ })).toBeVisible();
});

test('turning Home off asks first', async ({ page }) => {
  await start(page);
  await page.getByRole('switch', { name: 'Orbo-Home on' }).click();
  const dialog = page.getByRole('dialog', { name: 'Turn Orbo-Home off?' });
  await dialog.getByRole('button', { name: 'Keep it on' }).click();
  await expect(dialog).toBeHidden();
  await expect(page.getByRole('switch', { name: 'Orbo-Home on' })).toBeChecked();
});

test('add a Wi-Fi network and change a channel', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Add Wi-Fi network' }).click();
  const add = page.getByRole('dialog', { name: 'Add a Wi-Fi network' });
  await add.getByLabel('Wi-Fi name').fill('Orbo-Home');
  await add.getByRole('button', { name: 'Add' }).click();
  await expect(add.getByText('Another Wi-Fi network already uses this name.')).toBeVisible();
  await add.getByLabel('Wi-Fi name').fill('Orbo-Visitors');
  await add.getByRole('button', { name: 'Add' }).click();
  await expect(add).toBeHidden();
  await page.getByLabel('Channel, 2.4 GHz').selectOption('1');
  await page.getByRole('button', { name: 'Save radios' }).click();
  await applyAndKeep(page);
  await expect(page.getByRole('article', { name: 'Orbo-Visitors' })).toBeVisible();
  await expect(page.getByText('Channel 1 · 20 MHz · 22 dBm')).toBeVisible();
});

// mesh (#250)
test('turn fast roaming on for Home → apply → keep', async ({ page }) => {
  await start(page);
  const home = page.getByRole('article', { name: 'Orbo-Home' });
  await expect(home.getByText('Fast roaming')).toHaveCount(0);
  await page.getByRole('button', { name: 'Edit Orbo-Home' }).click();
  const edit = page.getByRole('dialog', { name: 'Edit Orbo-Home' });
  const roaming = edit.getByRole('switch', { name: 'Fast roaming' });
  await expect(edit.getByText(/802\.11v .* needs the full or mesh Wi-Fi package/)).toBeVisible();
  await roaming.check();
  await edit.getByRole('button', { name: 'Save' }).click();
  await expect(edit).toBeHidden();
  await applyAndKeep(page);
  await expect(home.getByText('Fast roaming')).toBeVisible();
});

// mesh (#250)
test('host satellites: install the mesh Wi-Fi package, turn mesh on, show the pairing code', async ({
  page,
}) => {
  await start(page);
  const card = page.getByRole('region', { name: 'Satellites (mesh)' });
  await card.getByRole('button', { name: /Install wpad-mesh-mbedtls/ }).click();
  await page
    .getByRole('dialog', { name: 'Install wpad-mesh-mbedtls?' })
    .getByRole('button', { name: 'Install', exact: true })
    .click();
  await expect(card.getByLabel('Radio for the mesh link')).toHaveValue('radio1', { timeout: 15_000 });
  await card.getByRole('button', { name: 'Turn mesh on' }).click();
  await applyAndKeep(page);
  await expect(card.getByText('Mesh link on 5 GHz, channel 44, 80 MHz.')).toBeVisible();
  await card.getByText('Pairing code', { exact: true }).click();
  await expect(card.getByText(/^ORBO1-/)).toBeVisible();

  // Guest and Smart home over the mesh link (#367): off, experimental, its package first.
  const label = 'Guest and Smart home on mesh satellites (experimental)';
  await card.getByText(label).click();
  await card.getByRole('button', { name: /Install vxlan/ }).click();
  await page
    .getByRole('dialog', { name: 'Install vxlan?' })
    .getByRole('button', { name: 'Install', exact: true })
    .click();
  const side = card.getByLabel(label);
  await expect(side).not.toBeChecked({ timeout: 15_000 });
  await side.click();
  await applyAndKeep(page);
  await expect(side).toBeChecked();
});

// wi-fi sync (#354)
test('add an access point that follows this Wi-Fi: its code is shown once, then remove it', async ({
  page,
}) => {
  await start(page);
  const card = page.getByRole('region', { name: 'Access points that follow this Wi-Fi' });
  await card.getByLabel('Name of the access point').fill('Attic');
  await card.getByRole('button', { name: 'Add an access point' }).click();
  const made = page.getByRole('dialog', { name: 'Code for Attic' });
  await expect(made.getByText(/^ORBOW1-/)).toBeVisible();
  await made.getByRole('button', { name: 'Done' }).click();
  await expect(made).toBeHidden();
  await expect(card.getByText('No news yet')).toBeVisible();
  await page.evaluate(() =>
    (window as unknown as { __orboDemo: { fastForward(s: number): void } }).__orboDemo.fastForward(90),
  );
  await expect(card.getByText('Up to date')).toBeVisible({ timeout: 15_000 });
  await card.getByRole('button', { name: 'Remove Attic' }).click();
  await page.getByRole('dialog', { name: 'Remove Attic?' }).getByRole('button', { name: 'Remove' }).click();
  await expect(card.getByText('Attic')).toHaveCount(0);
});

// Wi-Fi quality per device (#355)
test('signal of your devices: the weak ones, with a link to their page', async ({ page }) => {
  await start(page);
  const card = page.getByRole('region', { name: 'Signal of your devices' });
  await card.getByRole('link', { name: 'Guest watch' }).click();
  await expect(page.getByRole('region', { name: 'Wi-Fi quality' })).toBeVisible();
});

// channel plan (#356)
/** Adds the access point "Attic", asks for a plan and waits for its answer. */
async function makePlan(page: Page) {
  await start(page);
  const sync = page.getByRole('region', { name: 'Access points that follow this Wi-Fi' });
  await sync.getByLabel('Name of the access point').fill('Attic');
  await sync.getByRole('button', { name: 'Add an access point' }).click();
  await page.getByRole('dialog', { name: 'Code for Attic' }).getByRole('button', { name: 'Done' }).click();
  const card = page.getByRole('region', { name: 'Channel plan' });
  await card.getByRole('button', { name: 'Make a plan' }).click();
  await expect(card.getByText(/^Waiting for Attic\./)).toBeVisible();
  await forward(page, 20);
  await expect(card.getByText('Suggested: channel 36, 40 MHz')).toBeVisible({ timeout: 15_000 });
  return card;
}

const forward = (page: Page, seconds: number) =>
  page.evaluate(
    (s) => (window as unknown as { __orboDemo: { fastForward(s: number): void } }).__orboDemo.fastForward(s),
    seconds,
  );

test('channel plan: nothing by itself, then applied on an access point', async ({ page }) => {
  const card = await makePlan(page);
  await expect(page.getByText(/pending changes?:/)).toHaveCount(0);
  await card.getByRole('button', { name: 'Apply on Attic' }).click();
  await expect(card.getByText('Sent, applied within a minute or two')).toBeVisible();
  await forward(page, 25);
  await expect(card.getByText('Applied', { exact: true })).toBeVisible({ timeout: 15_000 });
  await expect(card.getByText(/^Channel 36, 40 MHz/)).toBeVisible();
});

test('channel plan: the whole plan at once, this router through safe apply', async ({ page }) => {
  const card = await makePlan(page);
  await card.getByRole('button', { name: 'Apply the whole plan' }).click();
  await applyAndKeep(page);
  await expect(card.getByText(/^Channel 44, 40 MHz/)).toBeVisible();
});

// guest access (#359)
test('temporary guest access: create, apply, QR code and time left, end now', async ({ page }) => {
  await start(page);
  const card = page.getByRole('region', { name: 'Temporary guest access' });
  await card.getByLabel('How long').selectOption({ label: '8 hours' });
  await card.getByLabel('At the end').selectOption({ label: 'Turn the guest Wi-Fi off' });
  await card.getByRole('button', { name: 'Create guest access' }).click();
  await applyAndKeep(page);
  await expect(card.getByText(/^(8 h 0|7 h 5\d) min left$/)).toBeVisible();
  await expect(card.getByRole('img', { name: 'QR code to join Orbo-Guest' })).toBeVisible();
  await card.getByRole('button', { name: 'Show QR code and password' }).click();
  const share = page.getByRole('dialog', { name: 'Join Orbo-Guest' });
  await share.getByRole('button', { name: 'Show' }).click();
  await expect(share.getByText(/^[a-z2-9]{4}-[a-z2-9]{4}-[a-z2-9]{4}$/)).toBeVisible();
  await share.getByRole('button', { name: 'Done' }).click();
  await expect(share).toBeHidden();
  expect(
    await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
  ).toBeLessThanOrEqual(0);
  await card.getByRole('button', { name: 'End now' }).click();
  await page
    .getByRole('dialog', { name: 'End the guest access now?' })
    .getByRole('button', { name: 'End now' })
    .click();
  await expect(card.getByText('Ending', { exact: true })).toBeVisible();
  await expect(card.getByRole('button', { name: 'Create guest access' })).toBeVisible({ timeout: 20_000 });
  await expect(page.getByRole('switch', { name: 'Orbo-Guest on' })).not.toBeChecked();
});

test('temporary guest access ends by itself', async ({ page }) => {
  await start(page);
  const card = page.getByRole('region', { name: 'Temporary guest access' });
  await card.getByRole('button', { name: 'Create guest access' }).click();
  await applyAndKeep(page);
  await expect(card.getByText(/min left$/)).toBeVisible();
  await page.evaluate(() =>
    (window as unknown as { __orboDemo: { fastForward(s: number): void } }).__orboDemo.fastForward(4 * 3600),
  );
  await expect(card.getByRole('button', { name: 'Create guest access' })).toBeVisible({ timeout: 20_000 });
  await expect(page.getByRole('switch', { name: 'Orbo-Guest on' })).toBeChecked();
});

// wi-fi passwords (#392)
test('a password of its own that leads to Guest: said before, shown, revoked', async ({ page }) => {
  await start(page);
  const card = page.getByRole('region', { name: 'Passwords per person or device' });
  await card.getByRole('button', { name: 'Add a password' }).click();
  const add = page.getByRole('dialog', { name: 'Add a Wi-Fi password' });
  await add.getByRole('button', { name: 'Add password' }).click();
  await expect(add.getByText(/^Enter a name/)).toBeVisible();
  await add.getByLabel('Name', { exact: true }).fill('Emma');
  await add.getByLabel('Leads to').selectOption({ label: 'Guests' });
  await expect(add.getByText(/^Orbo-Home becomes WPA2/)).toBeVisible();
  await expect(add.getByText(/^On 6 GHz only/)).toBeVisible();
  await add.getByRole('button', { name: 'Add password' }).click();
  await expect(add).toBeHidden();
  await applyAndKeep(page);

  await expect(card.getByText('Orbo-Home → Guests')).toBeVisible();
  await card.getByRole('button', { name: 'Show the password of Emma' }).click();
  const show = page.getByRole('dialog', { name: 'Password of Emma' });
  await expect(show.getByRole('img', { name: 'QR code to join Orbo-Home' })).toBeVisible();
  await expect(show.getByText(/^[a-z2-9]{4}-[a-z2-9]{4}-[a-z2-9]{4}$/)).toBeVisible();
  await show.getByRole('button', { name: 'Done' }).click();
  expect(
    await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth),
  ).toBeLessThanOrEqual(0);

  // The network's own settings: WPA2 only, no fast roaming.
  await page.getByRole('button', { name: 'Edit Orbo-Home' }).click();
  const edit = page.getByRole('dialog', { name: /Orbo-Home/ });
  await expect(edit.getByLabel('Security')).toHaveValue('psk2');
  await expect(edit.getByText(/^This network has passwords per person or device/)).toBeVisible();
  await edit.getByRole('button', { name: 'Cancel' }).click();

  await card.getByRole('button', { name: 'Revoke the password of Emma' }).click();
  await page
    .getByRole('dialog', { name: 'Revoke the password of Emma?' })
    .getByRole('button', { name: 'Revoke' })
    .click();
  await applyAndKeep(page);
  await expect(card.getByText('Orbo-Home → Guests')).toBeHidden();
});

// wi-fi schedules (#360)
test('schedule a network: warning, off by schedule, on until tomorrow', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Add a schedule' }).click();
  const add = page.getByRole('dialog', { name: 'Add a Wi-Fi schedule' });
  await add.getByLabel('Wi-Fi network').selectOption({ label: 'Orbo-Home' });
  await expect(add.getByText('No Home Wi-Fi at those times')).toBeVisible();
  await add.getByLabel('Wi-Fi network').selectOption({ label: 'Orbo-Guest' });
  await expect(add.getByText('No Home Wi-Fi at those times')).toBeHidden();
  // The same time twice: all day, so the test does not depend on the hour.
  await add.getByLabel('Wi-Fi off from').fill('00:00');
  await add.getByLabel('Back on at').fill('00:00');
  await add.getByRole('button', { name: 'Add schedule' }).click();
  await expect(add).toBeHidden();
  await applyAndKeep(page);

  const guest = page.getByRole('switch', { name: 'Orbo-Guest on' });
  await expect(page.getByText('Off by schedule, all week')).toBeVisible({ timeout: 15_000 });
  await expect(guest).not.toBeChecked();
  await page.getByRole('button', { name: 'Keep Orbo-Guest on until tomorrow' }).click();
  await expect(page.getByText(/^Kept on, the schedule is back tomorrow/)).toBeVisible();
  await expect(guest).toBeChecked();
  await page.getByRole('button', { name: 'Follow the schedule again' }).click();
  await expect(guest).not.toBeChecked();
});
