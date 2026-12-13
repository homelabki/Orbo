import { expect, test, type Page } from '@playwright/test';

// Setup wizard step 8, review and apply (#34) on the demo build: first run → review → apply → keep →
// finished, a revert back to the review, and errors blocking Apply. The steps before it fill the draft; here
// the draft is seeded in sessionStorage (what the steps save) so the test does not depend on each step's UI.

type Demo = { firstRun(): void; fastForward(seconds: number): void };
const demo = (page: Page, fn: (d: Demo) => unknown) => page.evaluate(`(${fn.toString()})(window.__orboDemo)`);

const PASSWORD = 'correct-horse-battery';
const heading = (page: Page) => page.getByRole('heading', { level: 1 });
const applyButton = (page: Page) => page.getByRole('button', { name: 'Apply settings' });

async function openReview(page: Page, sections: Record<string, unknown>) {
  await page.goto('./#/setup');
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(heading(page)).toHaveText('Welcome to Orbo');
  await demo(page, (d) => d.firstRun());
  await page.evaluate(
    (s) => sessionStorage.setItem('orbo.setup.draft', JSON.stringify({ current: 'review', sections: s })),
    sections,
  );
  await page.reload();
  await expect(heading(page)).toHaveText('Review and apply');
}

const answers = {
  admin: { password: PASSWORD, ssh: { key_only: false, keys: [] } },
  system: { hostname: 'orbo-attic', zonename: 'Europe/Paris', update_check: true, theme: 'system' },
};

test('first run: review → apply → keep → finished', async ({ page }) => {
  await openReview(page, answers);
  await expect(page.getByText('Safe apply.')).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Home network' })).toBeVisible();
  await expect(page.getByText('orbo-attic', { exact: true })).toBeVisible();
  await page.getByText(/Show all changes \(\d+\)/).click();
  await expect(page.getByText(/hostname='orbo-attic'/)).toBeVisible();

  await expect(applyButton(page)).toBeEnabled();
  await applyButton(page).click();
  const keep = page.getByRole('button', { name: 'Keep changes' });
  await expect(keep).toBeVisible();
  await expect(page.getByRole('region', { name: 'Confirm changes' })).toContainText('Changes applied.');
  await expect(applyButton(page)).toBeDisabled();
  await keep.click();

  await expect(page.getByText('Your router is ready.')).toBeVisible();
  await page.getByRole('button', { name: 'Go to the dashboard' }).click();
  await expect(page).toHaveURL(/#\/$/);
  // Set up now: a reload stays on the dashboard instead of opening the wizard.
  await page.reload();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Dashboard');
  await expect(page).toHaveURL(/#\/$/);
});

test('reopening the wizard right after finishing offers Skip (#133)', async ({ page }) => {
  await openReview(page, answers);
  await applyButton(page).click();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Your router is ready.')).toBeVisible();
  const skip = page.getByRole('button', { name: 'Skip, keep current configuration' });
  await expect(skip).toBeVisible();
  // Open #/setup again from the dashboard, without a reload.
  await page.getByRole('button', { name: 'Go to the dashboard' }).click();
  await expect(page.getByRole('banner').getByRole('heading', { level: 1 })).toHaveText('Dashboard');
  await page.evaluate(() => (location.hash = '#/setup'));
  await expect(heading(page)).toHaveText('Welcome to Orbo');
  await expect(skip).toBeVisible();
});

test('a revert goes back to the review with the answers kept', async ({ page }) => {
  await openReview(page, answers);
  await applyButton(page).click();
  await page.getByRole('button', { name: 'Revert now' }).click();
  await expect(page.getByText('Changes reverted.')).toBeVisible();
  await expect(page.getByText('orbo-attic', { exact: true })).toBeVisible();
  await expect(applyButton(page)).toBeEnabled();
});

test('nobody confirms: the router rolls back by itself', async ({ page }) => {
  await openReview(page, answers);
  await applyButton(page).click();
  await expect(page.getByRole('button', { name: 'Keep changes' })).toBeVisible();
  await demo(page, (d) => d.fastForward(61));
  await expect(page.getByText(/nobody confirmed within 60 seconds/)).toBeVisible({ timeout: 8000 });
  await expect(applyButton(page)).toBeEnabled();
});

test('errors block Apply and Edit goes back to the step', async ({ page }) => {
  await openReview(page, { system: answers.system });
  await expect(page.getByText('1 thing to fix before applying.')).toBeVisible();
  await expect(applyButton(page)).toBeDisabled();
  await page.getByRole('button', { name: 'Edit Admin password' }).first().click();
  await expect(heading(page)).toHaveText('Set the admin password');
});

test('the reconnect guide shows the new address and Wi-Fi', async ({ page }) => {
  await openReview(page, {
    ...answers,
    lan: {
      address: '192.168.2.1',
      mask: 24,
      dhcp: { start: '192.168.2.100', end: '192.168.2.249', leasetime: 12 },
      domain: 'home.lan',
      dns: { mode: 'encrypted' },
    },
  });
  await applyButton(page).click();
  await expect(page.getByRole('button', { name: 'Keep changes' })).toBeVisible();
  await expect(page.getByText('This page moves. Reconnect to keep going')).toBeVisible();
  await expect(page.getByRole('link', { name: 'http://192.168.2.1:8888' })).toBeVisible();
  await expect(page.getByText('Press Keep changes')).toBeVisible();
});

test('reconnect token (#237): Keep from the new address before signing in, then the wizard finishes', async ({
  page,
}) => {
  await openReview(page, {
    ...answers,
    lan: {
      address: '192.168.2.1',
      mask: 24,
      dhcp: { start: '192.168.2.100', end: '192.168.2.249', leasetime: 12 },
      domain: 'home.lan',
      dns: { mode: 'encrypted' },
    },
  });
  await applyButton(page).click();
  const link = page.getByRole('link', { name: 'http://192.168.2.1:8888' });
  await expect(link).toHaveAttribute('href', /#orbo-reconnect=[0-9a-f]{32}&to=\/setup$/);
  const hash = new URL((await link.getAttribute('href'))!).hash;

  // The new address is a new origin: no session there, no wizard draft. The demo has one origin, so drop both.
  await page.evaluate(() => {
    const s = JSON.parse(sessionStorage.getItem('orbo.demo')!) as { session: unknown };
    s.session = null;
    sessionStorage.setItem('orbo.demo', JSON.stringify(s));
    sessionStorage.removeItem('orbo.session');
    sessionStorage.removeItem('orbo.setup.draft');
  });
  await page.goto('about:blank');
  await page.goto(`./${hash}`);
  await expect(page).toHaveURL(/#\/setup$/); // the token left the address bar
  await expect(page.getByText('Your changes are waiting')).toBeVisible();
  await expect(page.getByRole('button', { name: 'Sign in' })).toBeVisible();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await expect(page.getByText('Changes kept.')).toBeVisible();

  await page.reload(); // used up: no banner again
  await expect(page.getByRole('button', { name: 'Sign in' })).toBeVisible();
  await expect(page.getByText('Your changes are waiting')).toHaveCount(0);
  await page.getByLabel('Password', { exact: true }).fill('demo');
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page.getByText('Your router is ready.')).toBeVisible();
});

// Guest and Smart home on an access point (#353): the wizard's switch, kept in the review.
test('access point mode: the cable brings Guest and Smart home (#353)', async ({ page }) => {
  await openReview(page, { ...answers, internet: { mode: 'ap', uplinks: [], ap: { side: true } } });
  await page.getByRole('button', { name: 'Edit Internet' }).click();
  const side = page.getByRole('switch', { name: 'The cable brings Guest and Smart home' });
  await expect(side).toBeChecked();
});

// access point mode (#345): behind another router, own Wi-Fi, the satellite reconnect guide; the dashboard
// and the Internet screen then show the role and the upstream router.
test('access point mode: review, reconnect guide, then dashboard and Internet (#345)', async ({ page }) => {
  await openReview(page, { ...answers, internet: { mode: 'ap', uplinks: [] } });
  await expect(page.getByText('Access point', { exact: true }).first()).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Home network' })).toHaveCount(0);
  await applyButton(page).click();
  await expect(page.getByText('Access point mode is on. Reconnect to keep it')).toBeVisible();
  await expect(page.getByText(/in the devices of your router/)).toBeVisible();
  await expect(page.getByRole('link', { name: 'http://192.168.254.1:8888' }).first()).toBeVisible();
  await page.getByRole('button', { name: 'Keep changes' }).click();
  await page.getByRole('button', { name: 'Go to the dashboard' }).click();
  await expect(page.getByRole('heading', { name: 'Access point behind 192.168.1.1' })).toBeVisible();
  await page.goto('./#/internet');
  await expect(page.getByText('Access point behind 192.168.1.1')).toBeVisible();
  await expect(page.getByText(/which gave this one 192\.168\.1\.57/)).toBeVisible();
  await expect(page.locator('#mode').getByRole('button', { name: /^Access point/ })).toHaveAttribute(
    'aria-current',
    'true',
  );
});
