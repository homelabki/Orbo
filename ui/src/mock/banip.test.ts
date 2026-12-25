// banip (#364): the demo's banIP: absent, installed off, loading then active, allow list, errors.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap, type Result } from '../api/errors';
import { createMockBackend, INSTALL_MS } from './backend';
import { LOAD_MS } from './banip';
import { manualClock } from './clock';

const clock = manualClock();
let b = createMockBackend({ clock });
const refused = (r: Result<unknown>) => (r.ok ? null : [r.error.kind, r.error.fields]);

beforeEach(async () => {
  clock.set(Date.UTC(2026, 11, 25, 13, 0, 0));
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'x'));
});

async function install() {
  const j = unwrap(await b.features.install('banip'));
  clock.advance(INSTALL_MS + 1000);
  await b.features.job(j.id);
}

describe('banip (orbo.banip)', () => {
  it('is not installed in the demo; a fresh install is off', async () => {
    expect(unwrap(await b.banip.status())).toMatchObject({ installed: false, state: 'off', lists: [] });
    expect(refused(await b.banip.setEnabled(true, ['spamhaus']))).toEqual([
      'not-found',
      { package: 'not-found' },
    ]);
    await install();
    const s = unwrap(await b.banip.status());
    expect([s.installed, s.enabled, s.state]).toEqual([true, false, 'off']);
    expect(s.lists.filter((l) => l.recommended).map((l) => l.id)).toEqual(['spamhaus', 'dshield']);
  });

  it('loads the lists, then blocks and counts; off stops', async () => {
    await install();
    expect(refused(await b.banip.setEnabled(true))).toEqual(['invalid', { lists: 'required' }]);
    expect(refused(await b.banip.update())?.[0]).toBe('conflict');
    expect(unwrap(await b.banip.setEnabled(true, ['spamhaus', 'dshield'])).state).toBe('loading');
    clock.advance(LOAD_MS);
    expect(unwrap(await b.banip.status())).toMatchObject({ state: 'active', entries: 1881, blocked: 0 });
    clock.advance(3_600_000);
    unwrap(await b.session.login('root', 'x')); // the session expired meanwhile
    expect(unwrap(await b.banip.status()).blocked).toBe(159);
    expect(refused(await b.banip.setLists(['nope']))).toEqual(['invalid', { lists: 'not-found' }]);
    expect(unwrap(await b.banip.setLists(['debl'])).state).toBe('loading');
    expect(unwrap(await b.banip.setEnabled(false)).state).toBe('off');
  });

  it('checks the allow list like the router', async () => {
    await install();
    for (const [a, code] of [
      ['', 'required'],
      ['example', 'bad-address'],
      ['300.1.1.1', 'bad-address'],
      ['0.0.0.0/0', 'too-wide'],
    ])
      expect(refused(await b.banip.addAllow(a!))).toEqual(['invalid', { address: code }]);
    const s = unwrap(await b.banip.addAllow('203.0.113.7', ' Work '));
    expect(s.allow).toEqual([{ address: '203.0.113.7', kind: 'ip', name: 'Work' }]);
    expect(refused(await b.banip.addAllow('203.0.113.7'))).toEqual(['invalid', { address: 'exists' }]);
    expect(unwrap(await b.banip.removeAllow('203.0.113.7')).allow).toEqual([]);
  });
});
