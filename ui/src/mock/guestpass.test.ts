// guest access (#359): `orbo.guestpass` in the mock.
import { beforeEach, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { GUEST_PASSWORD } from './fixtures/uci';
import { weekendEnd } from './guestpass';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'anything'));
});

const guest = async () => unwrap(await b.uci.get('wireless')).guest_2g!;
const status = async () => unwrap(await b.guestPass.status());

async function open(hours: number, end: 'password' | 'off') {
  unwrap(await b.guestPass.start({ hours, end }));
  expect((await status()).pass).toBeUndefined();
  unwrap(await b.apply.apply());
  clock.advance(6000);
  unwrap(await b.apply.keep());
}

it('opens with a new password and ends by itself, off with another one', async () => {
  await open(4, 'off');
  const key = (await guest()).key;
  expect(key).toMatch(/^[a-z2-9]{4}-[a-z2-9]{4}-[a-z2-9]{4}$/);
  expect(await status()).toMatchObject({
    ready: true,
    pass: { state: 'active', ssid: 'Orbo-Guest', section: 'guest_2g', end: 'off' },
  });
  clock.advance(4 * 3600_000);
  unwrap(await b.session.login('root', 'anything'));
  expect((await status()).pass).toBeUndefined();
  const after = await guest();
  expect(after.disabled).toBe('1');
  expect([key, GUEST_PASSWORD]).not.toContain(after.key);
});

it('ends now: ending first, then the password has changed', async () => {
  await open(4, 'password');
  const key = (await guest()).key;
  expect(unwrap(await b.guestPass.end()).pass).toMatchObject({ state: 'ending', left: 0 });
  clock.advance(4000);
  expect((await status()).pass).toBeUndefined();
  expect((await guest()).key).not.toBe(key);
  expect((await guest()).disabled).toBeUndefined();
  expect(await b.guestPass.end()).toMatchObject({ ok: false, error: { kind: 'not-found' } });
});

it('refusals, and the weekend in Paris', async () => {
  expect(await b.guestPass.start({ end: 'off' })).toMatchObject({
    ok: false,
    error: { kind: 'invalid', fields: { duration: 'required' } },
  });
  expect(await b.guestPass.start({ hours: 200, end: 'off' })).toMatchObject({
    error: { fields: { duration: 'out-of-range' } },
  });
  expect(weekendEnd(1798196400)).toBe(1798412400);
  expect(weekendEnd(1792836000)).toBe(1792969200);
});
