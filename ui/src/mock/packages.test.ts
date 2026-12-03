// packages (#68): the mock `orbo.packages` follows router/ucode/orbo-packages.uc: the Packages board's
// installed list without mesh packages, upgrades, search, one job at a time, removal rules, flash check.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { JOB_MS } from './packages';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'x'));
});

describe('packages (orbo.packages)', () => {
  it('reports the board summary: updates, flash, feeds with Orbo', async () => {
    const s = unwrap(await b.packages.status());
    expect(s.upgradable).toBe(3);
    expect(s.orbo_feed).toBe(true);
    expect(s.feeds.map((f) => f.name)).toEqual(['core', 'base', 'packages', 'luci', 'orbo']);
    expect(s.flash!.total).toBe(32 * 1024 * 1024);
    expect(s.flash!.free).toBeGreaterThan(9 * 1024 * 1024);
    expect(s.job).toBeUndefined();
    const all = unwrap(await b.packages.list({ limit: 200 }));
    expect(all.total).toBe(s.installed);
    expect(all.packages.some((p) => /mesh|usteer/.test(p.name))).toBe(false);
    expect(all.packages.find((p) => p.name === 'orbo')?.blocked).toBe('in-use');
    const up = unwrap(await b.packages.list({ filter: 'upgradable' }));
    expect(up.packages.map((p) => p.name)).toEqual(['dropbear', 'mwan3', 'wpad-basic-mbedtls']);
  });

  it('searches the feeds', async () => {
    const short = await b.packages.list({ filter: 'available', query: 'n' });
    expect(!short.ok && short.error.fields).toEqual({ query: 'required' });
    const r = unwrap(await b.packages.list({ filter: 'available', query: 'nano' }));
    expect(r.packages[0]).toMatchObject({ name: 'nano', installed: false });
  });

  it('installs as a job, one at a time, then lists it', async () => {
    const j = unwrap(await b.packages.add(['nano']));
    expect([j.state, j.action, j.packages]).toEqual(['running', 'add', ['nano']]);
    const busy = await b.packages.remove(['htop']);
    expect(!busy.ok && busy.error.kind).toBe('conflict');
    clock.advance(JOB_MS);
    expect(unwrap(await b.packages.job(j.id)).state).toBe('done');
    const list = unwrap(await b.packages.list({ query: 'nano' }));
    expect(list.packages[0]).toMatchObject({ name: 'nano', user: true });
    expect(unwrap(await b.packages.status()).job?.id).toBe(j.id);
  });

  it('refuses unknown packages, blocked removals and installs that do not fit', async () => {
    const unknown = await b.packages.add(['no-such-thing']);
    expect(!unknown.ok && unknown.error.fields).toEqual({ packages: 'not-found' });
    const orbo = await b.packages.remove(['orbo']);
    expect(!orbo.ok && orbo.error.fields).toEqual({ 'packages.0': 'not-allowed' });
    const bad = await b.packages.add(['bad name']);
    expect(!bad.ok && bad.error.fields).toEqual({ 'packages.0': 'bad-name' });
  });

  it('upgrades everything and removing a feature package turns the feature off', async () => {
    const j = unwrap(await b.packages.upgrade());
    clock.advance(JOB_MS);
    expect(unwrap(await b.packages.job(j.id)).state).toBe('done');
    expect(unwrap(await b.packages.status()).upgradable).toBe(0);

    unwrap(await b.features.install('nlbwmon'));
    clock.advance(10_000);
    expect(unwrap(await b.features.list()).find((f) => f.id === 'nlbwmon')?.installed).toBe(true);
    const r = unwrap(await b.packages.remove(['nlbwmon']));
    clock.advance(JOB_MS);
    unwrap(await b.packages.job(r.id));
    expect(unwrap(await b.features.list()).find((f) => f.id === 'nlbwmon')?.installed).toBe(false);
  });

  // install space (#210)
  it('estimates the space an install takes: python3 fills past 90%, node does not fit', async () => {
    const nano = unwrap(await b.packages.estimate({ packages: ['nano'] }));
    expect(nano).toMatchObject({ install: ['nano'], needed: 220 * 1024, fits: true });
    expect(nano.percent_after).toBeLessThan(90);
    const py = unwrap(await b.packages.estimate({ packages: ['python3'] }));
    expect([py.fits, py.percent_after! >= 90]).toEqual([true, true]);
    const node = unwrap(await b.packages.estimate({ packages: ['node'] }));
    expect(node.fits).toBe(false);
    const add = await b.packages.add(['node']);
    expect(!add.ok && add.error.fields).toEqual({ packages: 'no-space' });
    expect(unwrap(await b.packages.estimate({ feature: 'mwan3' }))).toMatchObject({ install: [], needed: 0 });
    expect(unwrap(await b.packages.estimate({ feature: 'nlbwmon' })).install).toEqual(['nlbwmon']);
    const upnp = unwrap(await b.packages.estimate({ feature: 'upnp' }));
    expect(upnp.needed).toBeGreaterThanOrEqual(0);
    const unknown = await b.packages.estimate({ packages: ['no-such-thing'] });
    expect(!unknown.ok && unknown.error.fields).toEqual({ packages: 'not-found' });
  });
});
