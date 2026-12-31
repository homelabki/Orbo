import { expect, test, type Page } from '@playwright/test';

// Internet / WAN (#42) on the demo build: uplinks, dual-WAN policy through safe apply, Wi-Fi uplink, DDNS install.

async function start(page: Page) {
  await page.goto('./#/internet');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Internet');
}

test('shows Fiber and Cable with the failover policy and history', async ({ page }) => {
  await start(page);
  await expect(
    page.getByRole('heading', { name: 'Online on Fiber. Cable is ready as a backup.' }),
  ).toBeVisible();
  const fiber = page.getByRole('article', { name: 'Fiber' });
  await expect(fiber).toContainText('Online');
  await expect(fiber).toContainText('84.12.53.201');
  await expect(page.getByRole('article', { name: 'Cable' })).toContainText('Standby');
  await expect(page.getByText('Fiber went down. Switched to the backup connection.')).toBeVisible();
  await page.getByText('Advanced details').click();
  await expect(page.getByText("config policy 'failover'")).toBeVisible();
});

test('switch to load balancing → review → apply → keep', async ({ page }) => {
  await start(page);
  const failover = page.getByRole('radio', { name: 'Failover' });
  await failover.focus();
  await page.keyboard.press('ArrowRight');
  await expect(page.getByRole('radio', { name: 'Load balancing' })).toHaveAttribute('aria-checked', 'true');
  await page.getByLabel('Fiber share').fill('3');
  await page.getByRole('button', { name: 'Save', exact: true }).click();

  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Online on Fiber and Cable.' })).toBeVisible();
  await expect(page.getByRole('radio', { name: 'Load balancing' })).toHaveAttribute('aria-checked', 'true');
});

test('join a Wi-Fi network as a backup uplink', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Add an uplink' }).first().click();
  await expect(page.getByRole('button', { name: /Join a Wi-Fi network/ })).toBeFocused();
  await page.getByRole('button', { name: /Join a Wi-Fi network/ }).click();
  const dialog = page.getByRole('dialog', { name: 'Join a Wi-Fi network' });
  await dialog.getByText('Neighbour-5G').click();
  await dialog.getByLabel('Password for Neighbour-5G').fill('neighbour-pass');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toBeHidden();
  await expect(page.getByText('Wi-Fi uplink Neighbour-5G')).toBeVisible();
});

test('repeater mode: Wi-Fi only, the Internet ports become LAN ports (#182)', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Add an uplink' }).first().click();
  await page.getByRole('button', { name: /Join a Wi-Fi network/ }).click();
  const dialog = page.getByRole('dialog', { name: 'Join a Wi-Fi network' });
  await dialog.getByText('Neighbour-5G').click();
  await dialog.getByLabel('Password for Neighbour-5G').fill('neighbour-pass');
  await dialog.getByRole('radio', { name: /Repeater: Wi-Fi only/ }).check();
  await expect(dialog.getByText(/two changes in one review/)).toBeVisible();
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toBeHidden();

  await expect(page.getByText(/pending changes?:/)).toBeVisible();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  const review = page.getByRole('dialog');
  await expect(review.getByText('Repeater mode: internet from Neighbour-5G')).toBeVisible();
  await expect(review.getByText('Port roles')).toBeVisible();
  await review.getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();

  await expect(
    page.getByRole('status').filter({ hasText: 'Repeater mode: internet from Neighbour-5G' }),
  ).toBeVisible();
  await expect(page.getByRole('article', { name: 'Fiber' })).toHaveCount(0);
  await expect(page.getByRole('heading', { name: /Online on/ })).toBeVisible();

  // The way back starts on the LAN screen: every port is LAN, and saving without an Internet port is allowed.
  await page.getByRole('link', { name: 'Set an Internet port' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('LAN & VLANs');
  await page.getByRole('button', { name: 'Edit port roles' }).click();
  await expect(page.getByText(/internet over Wi-Fi from Neighbour-5G/)).toBeVisible();
});

test('bridge mode: wired devices on the box network, and back to router mode (#232)', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Add an uplink' }).first().click();
  await page.getByRole('button', { name: /Join a Wi-Fi network/ }).click();
  const join = page.getByRole('dialog', { name: 'Join a Wi-Fi network' });
  await join.getByText('Neighbour-5G').click();
  await join.getByLabel('Password for Neighbour-5G').fill('neighbour-pass');
  await join.getByRole('radio', { name: /Bridge: the box's network/ }).check();
  await join.getByRole('button', { name: 'Save' }).click();

  // The switch: what bridge mode does, its limits, relayd installed through the package flow.
  const dialog = page.getByRole('dialog', { name: 'Switch to bridge mode' });
  await expect(dialog.getByText(/IPv6 is not relayed/)).toBeVisible();
  await expect(dialog.getByRole('button', { name: 'Switch and apply' })).toBeDisabled();
  await dialog.getByRole('button', { name: /Install relayd/ }).click();
  await page
    .getByRole('dialog', { name: 'Install relayd?' })
    .getByRole('button', { name: 'Install', exact: true })
    .click();
  await dialog.getByRole('button', { name: 'Switch and apply' }).click({ timeout: 15_000 });

  // Applied with a long rollback; the guide says where Orbo went.
  await expect(dialog.getByText('Bridge mode is on. Reconnect to keep it')).toBeVisible();
  await expect(dialog.getByText(/Re-plug this computer's cable/)).toBeVisible();
  await expect(dialog.getByText(/in the box's list of devices/)).toBeVisible();
  await expect(dialog.getByRole('link', { name: 'http://192.168.254.1:8888' })).toBeVisible();
  await dialog.getByRole('button', { name: 'Done' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();
  await expect(
    page.getByRole('status').filter({ hasText: 'Bridge mode: on the network of Neighbour-5G' }),
  ).toBeVisible();

  // The way back, from the mode selector (#290).
  const mode = page.locator('#mode');
  await expect(mode.getByRole('button', { name: /^Bridge/ })).toHaveAttribute('aria-current', 'true');
  await mode.getByRole('button', { name: /^Repeater/ }).click();
  const back = page.getByRole('dialog', { name: 'Back to router mode' });
  await back.getByRole('button', { name: 'Switch back and apply' }).click();
  await expect(back.getByText('Router mode is back. Reconnect to keep it')).toBeVisible();
  await back.getByRole('button', { name: 'Done' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(
    page.getByRole('status').filter({ hasText: 'Repeater mode: internet from Neighbour-5G' }),
  ).toBeVisible();
});

// wwan band (#286): Edit opens on the network joined now; the band (radio) is picked, scan is secondary.
test('Wi-Fi uplink: join on 5 GHz, then edit in place and move to 2.4 GHz (#286)', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: 'Add an uplink' }).first().click();
  await page.getByRole('button', { name: /Join a Wi-Fi network/ }).click();
  const join = page.getByRole('dialog', { name: 'Join a Wi-Fi network' });
  await join.getByText('Neighbour-5G').click();
  await join.getByLabel('Password for Neighbour-5G').fill('neighbour-pass');
  await expect(join.getByRole('radio', { name: /^2.4 GHz/ })).toBeChecked();
  await join.getByRole('radio', { name: /^5 GHz/ }).check();
  await join.getByRole('button', { name: 'Save' }).click();
  await expect(join).toBeHidden();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();

  await page.getByRole('button', { name: 'Edit Wi-Fi uplink' }).click();
  const edit = page.getByRole('dialog', { name: 'Wi-Fi uplink' });
  await expect(edit.getByText('Connected to Neighbour-5G')).toBeVisible();
  await expect(edit.getByText('5 GHz · channel 44 · -69 dBm')).toBeVisible();
  await expect(edit.getByLabel('Network name (SSID)')).toHaveValue('Neighbour-5G');
  await expect(edit.getByLabel('Password for Neighbour-5G')).toHaveValue('neighbour-pass');
  await expect(edit.getByRole('radio', { name: /^5 GHz/ })).toBeChecked();

  await edit.getByRole('radio', { name: /^2.4 GHz/ }).check();
  await expect(
    edit.getByText('Neighbour-5G is in range on 2.4 GHz: -61 dBm, channel 6 (Strong).'),
  ).toBeVisible();
  await expect(
    edit.getByText(/Orbo-Home, Orbo-Guest, Orbo-IoT on 2.4 GHz will move to channel 6/),
  ).toBeVisible();
  await edit.getByRole('button', { name: 'Save' }).click();
  await expect(edit).toBeHidden();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();

  await page.getByRole('button', { name: 'Edit Wi-Fi uplink' }).click();
  await expect(edit.getByText('2.4 GHz · channel 6 · -61 dBm')).toBeVisible();
  // The scan is one click away.
  await edit.getByRole('button', { name: 'Choose another network' }).click();
  await expect(
    page.getByRole('dialog', { name: 'Join a Wi-Fi network' }).getByText('CafeLibre'),
  ).toBeVisible();
});

test('install ddns-scripts, then set up Dynamic DNS', async ({ page }) => {
  await start(page);
  await page.getByRole('button', { name: /Install ddns-scripts/ }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Install', exact: true }).click();
  await page.getByRole('button', { name: 'Set up Dynamic DNS' }).click({ timeout: 15_000 });
  const dialog = page.getByRole('dialog', { name: 'Dynamic DNS' });
  await dialog.getByLabel('Host name').fill('orbo-home.duckdns.org');
  await dialog.getByLabel('Token or password').fill('3f9a-token-3f9a');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toBeHidden();
  await expect(page.getByText('orbo-home.duckdns.org')).toBeVisible();
  await expect(page.getByText(/pending changes?:/)).toBeVisible();
});

test('touch targets are at least 44 px on phones', async ({ page, isMobile }) => {
  test.skip(!isMobile, 'phones only');
  await start(page);
  for (const name of ['Failover', 'Load balancing']) {
    const box = await page.getByRole('radio', { name }).boundingBox();
    expect(box!.height).toBeGreaterThanOrEqual(44);
  }
  const edit = await page.getByRole('button', { name: 'Edit Fiber' }).boundingBox();
  expect(edit!.height).toBeGreaterThanOrEqual(44);
});

test('captive portal: checked after joining, signed in, online again (#185)', async ({ page, context }) => {
  await context.route('**/login.cafelibre.example/**', (r) =>
    r.fulfill({ contentType: 'text/html', body: '<title>Welcome</title>' }),
  );
  await start(page);
  await page.getByRole('button', { name: 'Add an uplink' }).first().click();
  await page.getByRole('button', { name: /Join a Wi-Fi network/ }).click();
  const dialog = page.getByRole('dialog', { name: 'Join a Wi-Fi network' });
  await dialog.getByText('CafeLibre').click();
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toBeHidden();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();

  // No click needed: the check runs once for the network that was just joined.
  await expect(page.getByText('CafeLibre needs you to sign in')).toBeVisible({ timeout: 15_000 });
  const popup = context.waitForEvent('page');
  await page.getByRole('button', { name: 'Open the sign-in page' }).click();
  await expect(await popup).toHaveTitle('Welcome');

  await expect(page.getByRole('link', { name: 'Sign-in page' })).toHaveAttribute(
    'href',
    'http://login.cafelibre.example/welcome',
  );
  await page.getByRole('button', { name: 'Check again' }).click();
  await expect(page.getByText('CafeLibre gives internet access')).toBeVisible();
});

// sign-in check (#291): nothing at home; on a hotspot that fails the checks, the sign-in page the router
// found by itself, without a click; the advanced details say what the check sends.
test('sign-in check: nothing while online, the page found by itself on a hotspot (#291)', async ({
  page,
}) => {
  await start(page);
  await expect(page.getByText(/need a sign-in|needs you to sign in/)).toHaveCount(0);
  await page.getByRole('button', { name: 'Add an uplink' }).first().click();
  await page.getByRole('button', { name: /Join a Wi-Fi network/ }).click();
  const dialog = page.getByRole('dialog', { name: 'Join a Wi-Fi network' });
  await dialog.getByText('CafeLibre').click();
  await dialog.getByRole('radio', { name: /Repeater: Wi-Fi only/ }).check();
  await dialog.getByRole('button', { name: 'Save' }).click();
  await page.getByRole('button', { name: 'Review and apply' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Apply with rollback' }).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept')).toBeVisible();

  // A new visit: the check after joining is done; the router's own check found the page.
  await page.reload();
  await expect(page.getByText('CafeLibre needs you to sign in')).toBeVisible({ timeout: 15_000 });
  await expect(page.getByText(/Orbo found a sign-in page on this network at/)).toBeVisible();
  await expect(page.getByRole('button', { name: 'Open the sign-in page' })).toBeVisible();
  await page.getByText('Advanced details').click();
  await expect(
    page.getByText(/sends one HTTP request to http:\/\/cp.cloudflare.com\/generate_204/),
  ).toBeVisible();
});

// connection quality (#254): 24 h of latency, jitter and loss per uplink, the Fiber outage and its failovers.
test('connection quality: graph per uplink, outage and failovers marked', async ({ page }) => {
  await start(page);
  const card = page.locator('#quality');
  await expect(card.getByRole('heading', { name: 'Connection quality' })).toBeVisible();
  await expect(card).toContainText('Last 24 hours');
  await expect(card.getByRole('img', { name: /Latency and jitter of Fiber/ })).toBeVisible();
  await expect(card.getByText(/^Outages$/)).toBeVisible();
  await expect(card.getByText(/No Internet \d\d:\d\d–\d\d:\d\d \(4 min\)/)).toBeVisible();
  await expect(card.getByText(/traffic moved from Fiber to Cable/)).toBeVisible();
  await expect(card.getByText(/traffic moved from Cable to Fiber/)).toBeVisible();
  await expect(card.locator('svg rect')).not.toHaveCount(0);

  await card.getByRole('radio', { name: 'Cable' }).click();
  await expect(card.getByRole('img', { name: /Latency and jitter of Cable/ })).toBeVisible();

  await card.getByRole('radio', { name: '1 h' }).click();
  await expect(card).toContainText('Last hour');
  await expect(card.getByText(/No Internet/)).toHaveCount(0);
  await expect(card).toContainText('pings 1.1.1.1, 9.9.9.9 and its gateway 5 times each');

  // shorter periods and the live view (#308)
  await card.getByRole('radio', { name: '5 min', exact: true }).click();
  await expect(card).toContainText('Last 5 minutes');
  await expect(card.getByRole('img', { name: /Latency and jitter of Cable/ })).toBeVisible();
  await card.getByRole('radio', { name: '15 min' }).click();
  await expect(card).toContainText('Last 15 minutes');
  // a dot on each minute and a tooltip on hover
  await expect(card.locator('.dot')).not.toHaveCount(0);
  const plot = card.getByRole('slider', { name: /Latency and jitter of Cable/ });
  await plot.hover();
  await expect(card.locator('.tip')).toContainText(/\d\d:\d\d/);
  await expect(card.locator('.tip')).toContainText('Latency');
  await card.getByRole('radio', { name: 'Live' }).click();
  await expect(card).toContainText('Last 60 seconds');
  await expect(card.getByRole('img', { name: /Latency and jitter of Cable/ })).toBeVisible();
  await expect(card).toContainText('pings 1.1.1.1, 9.9.9.9 every 2 seconds');
  await card.getByRole('radio', { name: '24 h' }).click();
  await expect(card).toContainText('Last 24 hours');
});

// router mode (#290): the selector shows the mode and starts the flow of another one; LAN links to it.
test('router mode selector: current mode, bridge starts by joining a Wi-Fi (#290)', async ({ page }) => {
  await start(page);
  const mode = page.locator('#mode');
  await expect(mode.getByRole('heading', { name: 'Router mode' })).toBeVisible();
  await expect(mode.getByRole('button', { name: /^Router/ })).toHaveAttribute('aria-current', 'true');
  await expect(mode.getByText(/Needs a Wi-Fi uplink as the only uplink, and relayd/)).toBeVisible();
  await mode.getByRole('button', { name: /^Bridge/ }).click();
  const join = page.getByRole('dialog', { name: 'Join a Wi-Fi network' });
  await join.getByText('Neighbour-5G').click();
  await expect(join.getByRole('radio', { name: /Bridge: the box's network/ })).toBeChecked();
  await join.getByRole('button', { name: 'Cancel' }).click();

  await page.goto('./#/lan');
  await expect(page.getByText('Router mode: Router')).toBeVisible();
  await page.getByRole('link', { name: 'Change the mode' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Internet');
  await expect(page.locator('#mode')).toBeVisible();
});

// mesh (#250): satellite mode goes through the setup wizard's Internet step.
test('make this router a satellite: opens the wizard on the satellite choice (#250)', async ({ page }) => {
  await start(page);
  await page
    .locator('#mode')
    .getByRole('button', { name: /^Satellite/ })
    .click();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText(
    'How does this router reach the internet?',
  );
  await expect(page.getByRole('radio', { name: /Satellite of another Orbo router/ })).toHaveAttribute(
    'aria-checked',
    'true',
  );
  await expect(page.getByLabel('Pairing code of the main router')).toBeVisible();
});

// speed test (#309): the QoS speed test, per line, next to the uplinks.
test('runs a speed test on a line from the Internet page', async ({ page }) => {
  await start(page);
  const card = page.getByRole('region', { name: 'Speed test' });
  await expect(card).toContainText('Fiber');
  await expect(card).toContainText('932 Mbps down · 318 Mbps up');
  await expect(card).toContainText('Grade A under load');
  await card.getByRole('button', { name: 'Run speed test on Cable' }).click();
  await expect(card.getByRole('button', { name: 'Stop test' })).toBeVisible();
  await expect(card.getByRole('button', { name: 'Run speed test on Fiber' })).toBeDisabled();
  await card.getByRole('button', { name: 'Stop test' }).click();
  await expect(card.getByRole('button', { name: 'Run speed test on Cable' })).toBeEnabled();
  await card.getByRole('link', { name: 'History and smart queue' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('QoS / SQM');
});

// access point mode (#345): through the setup wizard's Internet step, which keeps the Wi-Fi step.
test('make this router an access point: opens the wizard on the access point choice (#345)', async ({
  page,
}) => {
  await start(page);
  await page
    .locator('#mode')
    .getByRole('button', { name: /^Access point/ })
    .click();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText(
    'How does this router reach the internet?',
  );
  await expect(page.getByRole('radio', { name: /Access point \(behind another router\)/ })).toHaveAttribute(
    'aria-checked',
    'true',
  );
  await expect(page.getByText(/Guest and Smart home Wi-Fi turn off/)).toBeVisible();
  await expect(page.getByRole('button', { name: /^Next: / })).toHaveText('Next: Wi-Fi');
});

// guided connection check (#357)
test('why isn’t it working: checks step by step, then a sentence; a ping of a chosen host', async ({
  page,
}) => {
  await start(page);
  const card = page.getByRole('region', { name: "Why isn't it working?" });
  await expect(card.getByText('Cable or Wi-Fi link')).toHaveCount(0);
  await card.getByRole('button', { name: 'Check the connection' }).click();
  await expect(card.getByText('The Internet works', { exact: true })).toBeVisible({ timeout: 10_000 });
  await expect(card.getByRole('listitem')).toHaveCount(6);
  await card.getByText('Ping, traceroute and DNS lookup').click();
  await card.getByLabel('Name or address').fill('-f');
  await card.getByRole('button', { name: 'Run' }).click();
  await expect(card.getByText(/Use a name like/)).toBeVisible();
  await card.getByLabel('Name or address').fill('openwrt.org');
  await card.getByRole('button', { name: 'Run' }).click();
  await expect(card.getByText(/0% packet loss/)).toBeVisible({ timeout: 10_000 });
});

// data allowance (#363)
test('data allowance: set a limit already used up with the cut-off, then allow until the reset', async ({
  page,
}) => {
  await start(page);
  const card = page.locator('#allowance');
  await expect(card).toContainText('124 GB of 200 GB used (62 %)');
  await expect(card).toContainText('Your operator may count differently');
  await card.getByRole('button', { name: 'Edit the data allowance of Cable' }).click();
  const dialog = page.getByRole('dialog', { name: 'Data allowance of Cable' });
  await dialog.getByLabel('Monthly allowance').fill('lots');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog.getByText('Type a number of GB')).toBeVisible();
  await dialog.getByLabel('Monthly allowance').fill('100');
  await dialog.getByLabel('Reset day of the month').selectOption('31');
  await expect(dialog.getByText('In shorter months, on the last day.')).toBeVisible();
  await expect(dialog.getByRole('switch', { name: 'Cut off at 100 %' })).not.toBeChecked();
  await dialog.getByText('Cut off at 100 %').click();
  await dialog.getByRole('button', { name: 'Save' }).click();

  await expect(page.getByText('Cable is cut off: its data allowance is used up')).toBeVisible();
  // Not a pending change: nothing to apply or keep.
  await expect(page.getByText(/pending changes?:/)).toBeHidden();
  await card.getByRole('button', { name: 'Allow until the reset' }).click();
  await expect(page.getByText('Cable is cut off: its data allowance is used up')).toBeHidden();
  await expect(card).toContainText('Allowed until the reset');
  await card.getByRole('button', { name: 'Cut off again' }).click();
  await expect(card.getByText('Cut off', { exact: true })).toBeVisible();
});

// scheduled speed tests (#397)
test('scheduled speed test: off by default, set up with the promised speed, metered line left out', async ({
  page,
}) => {
  await start(page);
  const card = page.locator('#speedtest');
  await expect(card).toContainText('Off. Orbo can test your lines at night');
  await card.getByRole('button', { name: 'Set up the scheduled speed test' }).click();
  const dialog = page.getByRole('dialog', { name: 'Scheduled speed test' });
  await expect(dialog).toContainText('speed.cloudflare.com');
  await expect(dialog.getByRole('switch', { name: 'Fiber' })).toBeChecked();
  await expect(dialog.getByRole('switch', { name: 'Cable' })).not.toBeChecked();
  await dialog.getByRole('group', { name: 'Fiber' }).getByLabel('Promised download').fill('quick');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog.getByText('Type a speed in Mbps')).toBeVisible();
  await dialog.getByRole('group', { name: 'Fiber' }).getByLabel('Promised download').fill('1000');
  await dialog.locator('label', { hasText: 'Cable' }).click();
  await expect(dialog.getByText('This line has a data allowance')).toBeVisible();
  await dialog.getByRole('textbox', { name: 'Time' }).fill('03:20');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(card).toContainText('Every day at 03:20');
  // Not a pending change: nothing to apply or keep.
  await expect(page.getByText(/pending changes?:/)).toBeHidden();
});

test('Orange (France): experimental profile on, kept without the password, and back to DHCP (#425)', async ({
  page,
}) => {
  await start(page);
  await page.getByRole('button', { name: 'Edit Fiber' }).click();
  let dialog = page.getByRole('dialog');
  await expect(dialog.getByLabel('VLAN ID (optional)')).toBeVisible();
  await dialog.getByLabel('Connection type').selectOption('orange');
  await expect(dialog).toContainText('Keep the Livebox.');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toContainText('Type the password from Orange’s letter.');
  await expect(dialog.getByLabel('Orange login')).toBeFocused();
  await dialog.getByLabel('Orange login').fill('fti/abc1234');
  await dialog.getByLabel('Orange password', { exact: true }).fill('xyz9876');
  await dialog.getByLabel('MAC address of the Livebox').fill('02-11-22-AA-BB-CC');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toBeHidden();
  await expect(page.locator('body')).not.toContainText('xyz9876');

  await page.getByRole('button', { name: 'Edit Fiber' }).click();
  dialog = page.getByRole('dialog');
  await expect(dialog.getByLabel('MAC address of the Livebox')).toHaveValue('02:11:22:aa:bb:cc');
  await expect(dialog.getByLabel('Orange password', { exact: true })).toHaveValue('');
  await expect(dialog).toContainText('Leave empty to keep the one you gave.');
  await dialog.getByLabel('Connection type').selectOption('dhcp');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toBeHidden();
  await page.getByRole('button', { name: 'Edit Fiber' }).click();
  await expect(page.getByRole('dialog').getByLabel('Connection type')).toHaveValue('dhcp');
});

test('Bouygues, then SFR: experimental profiles, one after the other (#425)', async ({ page }) => {
  await start(page);
  const open = async () => {
    await page.getByRole('button', { name: 'Edit Fiber' }).click();
    return page.getByRole('dialog');
  };
  let dialog = await open();
  await dialog.getByLabel('Connection type').selectOption('bouygues');
  await expect(dialog).toContainText('Keep the Bbox.');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toContainText('Type the MAC address printed on the Bbox.');
  await dialog.getByLabel('MAC address of the Bbox').fill('02-11-22-AA-BB-CC');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toBeHidden();

  dialog = await open();
  await expect(dialog.getByLabel('Connection type')).toHaveValue('bouygues');
  await expect(dialog.getByLabel('MAC address of the Bbox')).toHaveValue('02:11:22:aa:bb:cc');
  await dialog.getByLabel('Connection type').selectOption('sfr');
  await expect(dialog).toContainText('dedicated IPv4 address');
  await expect(dialog.getByLabel('MAC address of the box (optional)')).toHaveValue('');
  await dialog.getByText('Box identifier', { exact: true }).click();
  await dialog.getByLabel('Box identifier (optional)').fill('livebox');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toContainText('It starts with neufbox and has only');
  await dialog.getByLabel('Box identifier (optional)').fill('neufbox_test');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toBeHidden();

  dialog = await open();
  await expect(dialog.getByLabel('Connection type')).toHaveValue('sfr');
  await expect(dialog.getByLabel('Box identifier (optional)')).toHaveValue('neufbox_test');
});

test('Free: what to know first, its package before anything changes, then the shared address (#425)', async ({
  page,
}) => {
  await start(page);
  await page.getByRole('button', { name: 'Edit Fiber' }).click();
  let dialog = page.getByRole('dialog');
  await dialog.getByLabel('Connection type').selectOption('free');
  await expect(dialog).toContainText('need Free’s own optical module');
  await expect(dialog).toContainText('Never have the Freebox and this router on the line at the same time');
  await expect(dialog).toContainText('turn on its bridge mode');
  await dialog.getByLabel('MAC address of the Freebox').fill('02-11-22-AA-BB-CC');
  const save = dialog.getByRole('button', { name: 'Save' });
  await expect(save).toBeDisabled();
  await dialog.getByRole('button', { name: /^Install/ }).click();
  await page
    .getByRole('dialog')
    .last()
    .getByRole('button', { name: /^Install/ })
    .click();
  await expect(save).toBeEnabled({ timeout: 20_000 });
  // A full address needs another package.
  await dialog.getByLabel('Full IPv4 address (optional)').fill('192.168.1.1');
  await expect(save).toBeDisabled();
  await dialog.getByLabel('Full IPv4 address (optional)').fill('');
  await save.click();
  await expect(dialog).toBeHidden();

  await page.getByRole('button', { name: 'Edit Fiber' }).click();
  dialog = page.getByRole('dialog');
  await expect(dialog.getByLabel('Connection type')).toHaveValue('free');
  await expect(dialog.getByLabel('MAC address of the Freebox')).toHaveValue('02:11:22:aa:bb:cc');
  await dialog.getByLabel('Connection type').selectOption('dhcp');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toBeHidden();
});

test('public address: named service, one lookup per line, then kept up to date (#426)', async ({ page }) => {
  await start(page);
  const fiber = page.getByRole('region', { name: 'Public address of Fiber' });
  const cable = page.getByRole('region', { name: 'Public address of Cable' });
  await expect(fiber).toContainText('Your router asks RIPEstat (RIPE NCC)');
  await expect(fiber).not.toContainText('Provider');

  await fiber.getByRole('button', { name: 'Look up the public address of Fiber' }).click();
  await expect(fiber).toContainText('Example Fiber · AS64500');
  await expect(fiber).toContainText('Lyon, France');
  await expect(fiber).toContainText('it is not your home');
  await expect(fiber.getByRole('button', { name: 'Check the public address of Fiber again' })).toBeEnabled();
  await expect(cable).not.toContainText('Provider');

  const auto = page.getByRole('switch', { name: 'Keep public addresses up to date' });
  await expect(auto).toHaveCount(1);
  await expect(auto).not.toBeChecked();
  await auto.click();
  await expect(auto).toBeChecked();
  await expect(cable).toContainText('Example Cable · AS64501');
});
