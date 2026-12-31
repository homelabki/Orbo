// Wi-Fi passwords (#392): `orbo.wifipass` in the mock.
import { beforeEach, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { WIFI_PASSWORD } from './fixtures/uci';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'anything'));
});

const status = async () => unwrap(await b.wifiPass.status());

async function keep() {
  unwrap(await b.apply.apply());
  clock.advance(6000);
  unwrap(await b.apply.keep());
}

it('adds, shows and revokes; the password is in show only', async () => {
  expect((await status()).networks[0]).toMatchObject({
    ssid: 'Orbo-Home',
    wpa2: false,
    six: true,
    away: false,
  });
  unwrap(await b.wifiPass.add({ section: 'home_2g', name: 'Emma', to: 'guest' }));
  expect((await status()).passwords).toEqual([]);
  await keep();
  const s = await status();
  expect(s.passwords).toMatchObject([{ name: 'Emma', to: 'guest', ssid: 'Orbo-Home', state: 'ok' }]);
  expect(s.networks[0]).toMatchObject({ wpa2: true, passwords: 1, away: true });
  const { password } = unwrap(await b.wifiPass.show(s.passwords[0]!.id));
  expect(password).toMatch(/^[a-z2-9]{4}-[a-z2-9]{4}-[a-z2-9]{4}$/);
  const w = unwrap(await b.uci.get('wireless'));
  expect(JSON.stringify([s, w, unwrap(await b.uci.get('orbo'))])).not.toContain(password);
  expect(w.orbo_vlan_guest).toMatchObject({ network: 'guest', iface: ['home_2g', 'home_5g'] });
  expect(w.home_6g).toMatchObject({ encryption: 'sae' });
  unwrap(await b.wifiPass.revoke(s.passwords[0]!.id));
  await keep();
  expect((await status()).passwords).toEqual([]);
  expect(unwrap(await b.uci.get('wireless')).home_2g!.wpa_psk_file).toBeUndefined();
});

it('says what is wrong, field by field', async () => {
  const fields = async (a: object) => {
    const r = await b.wifiPass.add({ section: 'home_2g', name: 'Emma', to: 'lan', ...a });
    return r.ok ? null : r.error.fields;
  };
  expect(await fields({ section: 'x' })).toEqual({ section: 'not-found' });
  expect(await fields({ name: ' ' })).toEqual({ name: 'required' });
  expect(await fields({ key: 'short' })).toEqual({ key: 'bad-value' });
  expect(await fields({ key: WIFI_PASSWORD })).toEqual({ key: 'exists' });
  expect(await b.wifiPass.revoke('ffffffff')).toMatchObject({ ok: false, error: { kind: 'not-found' } });
});

it('a read-only account sees the names, never a password', async () => {
  unwrap(await b.wifiPass.add({ section: 'home_2g', name: 'Emma', to: 'lan' }));
  await keep();
  unwrap(await b.session.login('viewer', 'harbor-view-7319'));
  const id = (await status()).passwords[0]!.id;
  expect(await b.wifiPass.show(id)).toMatchObject({ ok: false, error: { kind: 'permission-denied' } });
});
