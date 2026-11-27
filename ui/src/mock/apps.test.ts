// apps (#78): the demo's per-app traffic: devices from the fixtures, today growing with the clock,
// 7 days, on/off, reset, and netifyd installed off.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, INSTALL_MS } from './backend';
import { manualClock } from './clock';
import { CLIENTS } from './fixtures/clients';

const clock = manualClock();
let b = createMockBackend({ clock });

beforeEach(async () => {
  clock.set(Date.UTC(2026, 10, 22, 13, 2, 0));
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'x'));
});

const total = (a: { rx: number; tx: number }) => a.rx + a.tx;

describe('apps (orbo.apps)', () => {
  it('is on in the demo, apps busiest first, devices from the fixtures', async () => {
    const s = unwrap(await b.apps.status());
    expect([s.installed, s.enabled, s.running, s.local_only]).toEqual([true, true, true, true]);
    expect(s.apps.length).toBeGreaterThan(8);
    expect(s.apps[0]!.name).toBe('Netflix');
    for (let i = 1; i < s.apps.length; i++)
      expect(total(s.apps[i - 1]!)).toBeGreaterThanOrEqual(total(s.apps[i]!));
    const macs = new Set(CLIENTS.map((c) => c.mac));
    for (const a of s.apps) {
      for (const d of a.devices) expect(macs.has(d.mac)).toBe(true);
      expect(a.devices.reduce((x, d) => x + d.rx, 0)).toBe(a.rx);
    }
    expect(s.days).toHaveLength(7);
    expect(s.days.at(-1)!.apps.map((a) => a.id)).toEqual(s.apps.map((a) => a.id));
    expect(s.updated).toBeDefined();
  });

  it('today grows with the clock', async () => {
    const before = total(unwrap(await b.apps.status()).apps[0]!);
    clock.advance(1200_000);
    expect(total(unwrap(await b.apps.status()).apps[0]!)).toBeGreaterThan(before);
  });

  it('off freezes today; on again counts from then, data a minute later', async () => {
    let s = unwrap(await b.apps.setEnabled(false));
    expect([s.enabled, s.running]).toEqual([false, false]);
    const frozen = total(s.apps[0]!);
    clock.advance(1200_000);
    expect(total(unwrap(await b.apps.status()).apps[0]!)).toBe(frozen);
    s = unwrap(await b.apps.setEnabled(true));
    expect(s.apps).toEqual([]);
    expect(s.updated).toBeUndefined();
    clock.advance(120_000);
    expect(unwrap(await b.apps.status()).apps.length).toBeGreaterThan(0);
  });

  it('reset clears today and the history', async () => {
    const s = unwrap(await b.apps.reset());
    expect(s.apps).toEqual([]);
    expect(s.days).toHaveLength(1);
  });

  it('without netifyd: installed false, setEnabled not-found; a fresh install is off', async () => {
    unwrap(await b.packages.remove(['netifyd']));
    clock.advance(INSTALL_MS + 1000);
    await b.packages.status();
    let s = unwrap(await b.apps.status());
    expect([s.installed, s.apps]).toEqual([false, []]);
    const r = await b.apps.setEnabled(true);
    expect(!r.ok && r.error.kind).toBe('not-found');
    const j = unwrap(await b.features.install('netifyd'));
    clock.advance(INSTALL_MS + 1000);
    await b.features.job(j.id);
    s = unwrap(await b.apps.status());
    expect([s.installed, s.enabled, s.apps.length]).toEqual([true, false, 0]);
  });
});
