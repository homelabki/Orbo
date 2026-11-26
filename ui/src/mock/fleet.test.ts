// fleet (#79): the demo's router list (same rules as orbo.fleet) and the two simulated routers.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { CABIN, GARAGE } from './fleet';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'x'));
});

describe('fleet list', () => {
  it('starts with Garage and Cabin', async () => {
    const l = unwrap(await b.fleet.list());
    expect(l.map((r) => [r.id, r.name, r.address])).toEqual([
      ['r1', 'Garage', GARAGE],
      ['r2', 'Cabin', CABIN],
    ]);
  });

  it('adds, refuses duplicates and bad addresses, renames and removes', async () => {
    const r = unwrap(await b.fleet.add({ address: 'Office.LAN', name: ' Office ' }));
    expect(r).toMatchObject({ id: 'r3', name: 'Office', address: 'office.lan' });
    const dup = await b.fleet.add({ address: GARAGE });
    expect(!dup.ok && dup.error).toMatchObject({ kind: 'invalid', fields: { address: 'exists' } });
    const bad = await b.fleet.add({ address: 'http://x' });
    expect(!bad.ok && bad.error.fields).toEqual({ address: 'bad-value' });

    expect(unwrap(await b.fleet.rename('r3', 'Study')).name).toBe('Study');
    const missing = await b.fleet.rename('r9', 'x');
    expect(!missing.ok && missing.error.kind).toBe('not-found');

    expect(unwrap(await b.fleet.remove('r3')).address).toBe('office.lan');
    expect(unwrap(await b.fleet.add({ address: '10.0.0.5' })).id).toBe('r4');
  });

  it('caps the list at 32 routers', async () => {
    for (let i = 3; i <= 32; i++) unwrap(await b.fleet.add({ address: `10.1.0.${i}` }));
    const r = await b.fleet.add({ address: '10.1.1.1' });
    expect(!r.ok && r.error.fields).toEqual({ address: 'too-many' });
  });

  it('needs a session on this router', async () => {
    unwrap(await b.session.logout());
    expect((await b.fleet.list()).ok).toBe(false);
  });
});

describe('simulated routers', () => {
  it('Garage signs in with any password but "wrong" and shows its overview', async () => {
    const wrong = await b.fleet.login(GARAGE, 'root', 'wrong');
    expect(!wrong.ok && wrong.error.kind).toBe('permission-denied');
    const s = unwrap(await b.fleet.login(GARAGE, 'root', 'garage-pw'));
    expect(s.session).toMatch(/^[0-9a-f]{32}$/);
    const ov = unwrap(await b.fleet.overview(GARAGE, s.session));
    expect(ov).toMatchObject({ hostname: 'garage', version: '25.12.0', clients: 3, internet: true });
    expect(ov.memory.available).toBeLessThan(ov.memory.total);
  });

  it('without a session Garage answers "sign in first", Cabin never answers', async () => {
    const r = await b.fleet.overview(GARAGE, '');
    expect(!r.ok && r.error.kind).toBe('session-expired');
    const c = await b.fleet.overview(CABIN, '');
    expect(!c.ok && c.error.kind).toBe('network');
    const l = await b.fleet.login(CABIN, 'root', 'pw');
    expect(!l.ok && l.error.kind).toBe('network');
  });

  it('a Garage session expires after 30 idle minutes, without touching this router', async () => {
    let expired = false;
    b.session.onExpired(() => (expired = true));
    const s = unwrap(await b.fleet.login(GARAGE, 'root', 'pw'));
    clock.advance(29 * 60_000);
    unwrap(await b.fleet.overview(GARAGE, s.session));
    unwrap(await b.system.board());
    clock.advance(29 * 60_000);
    unwrap(await b.fleet.overview(GARAGE, s.session));
    unwrap(await b.system.board());
    clock.advance(31 * 60_000);
    const r = await b.fleet.overview(GARAGE, s.session);
    expect(!r.ok && r.error.kind).toBe('session-expired');
    expect(expired).toBe(false);
  });

  it('logout ends the Garage session', async () => {
    const s = unwrap(await b.fleet.login(GARAGE, 'root', 'pw'));
    unwrap(await b.fleet.logout(GARAGE, s.session));
    const r = await b.fleet.overview(GARAGE, s.session);
    expect(!r.ok && r.error.kind).toBe('session-expired');
  });
});
