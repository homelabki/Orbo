import { expect, test } from '@playwright/test';

// Settings › Integrations (#258) on the demo build: install the MQTT client, enter the broker, test the
// connection (a wrong password is refused, then it answers), turn Home Assistant on with commands, and
// remove it again. The ubus alternative is explained beside it.

test('connect Home Assistant over MQTT', async ({ page }) => {
  await page.goto('./#/integrations');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Integrations');
  await expect(page.getByRole('region', { name: /OpenWrt integration/ })).toContainText('platform: ubus');

  const card = page.getByRole('region', { name: 'Home Assistant', exact: true });
  await card.getByRole('button', { name: /Install mosquitto-client-nossl/ }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Install', exact: true }).click();
  await expect(card.getByLabel('MQTT broker')).toBeVisible({ timeout: 15_000 });

  await card.getByRole('switch', { name: /Send to Home Assistant/ }).check();
  await expect(card.getByText("Enter the broker's name or address.")).toBeVisible();
  await card.getByLabel('MQTT broker').fill('homeassistant.lan');
  await card.getByLabel('User name').fill('orbo');
  await card.getByLabel('Password', { exact: true }).fill('wrong');
  await card.getByRole('button', { name: 'Test connection' }).click();
  await expect(card.getByTestId('ha-test')).toContainText('refused the user name or password');
  await card.getByLabel('Password', { exact: true }).fill('maple-harbor-7319');
  await card.getByRole('button', { name: 'Test connection' }).click();
  await expect(card.getByTestId('ha-test')).toHaveText('The broker accepted a test message.');

  await card.getByRole('switch', { name: /Allow control from Home Assistant/ }).check();
  await card.getByRole('button', { name: 'Save' }).click();
  await expect(page.getByText('Saved: Home Assistant gets the router within a minute')).toBeVisible();
  await expect(card.getByText('Connected', { exact: true })).toBeVisible({ timeout: 10_000 });
  await expect(card.getByTestId('ha-state')).toContainText('Listening for Home Assistant');
  await expect(card.getByLabel('Password', { exact: true })).toHaveValue('');
  await expect(card.getByLabel('Password', { exact: true })).toHaveAttribute('placeholder', /Saved/);

  await card.getByRole('button', { name: 'Remove from Home Assistant' }).click();
  await page.getByRole('dialog').getByRole('button', { name: 'Remove from Home Assistant' }).click();
  await expect(page.getByText('Removed from Home Assistant')).toBeVisible();
  await expect(card.getByText('Off', { exact: true })).toBeVisible();
});
