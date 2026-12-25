import { describe, expect, it } from 'vitest';
import type { UplinkAllowance } from '$api';
import { createMockBackend } from '../../mock/backend';
import { period } from '../../mock/allowance';
import { cutUplinks, dataAmount, formOf, inputOf, parseGb, usedPct, usedTone } from './allowance';

const wwan: UplinkAllowance = {
  interface: 'wwan',
  enabled: true,
  limit: 50e9,
  reset_day: 31,
  cutoff: true,
  used: 12.34e9,
};

describe('data allowance (#363)', () => {
  it('shows decimal units and never rounds up to the limit', () => {
    expect([dataAmount(850.9e6), dataAmount(12.49e9), dataAmount(200e9), dataAmount(1.5e12)]).toEqual([
      '850 MB',
      '12.4 GB',
      '200 GB',
      '1.5 TB',
    ]);
    expect(usedPct({ ...wwan, used: 49.99e9 })).toBe(99);
    expect([usedTone(79), usedTone(80), usedTone(100)]).toEqual([undefined, 'warning', 'danger']);
  });

  it('reads amounts typed with a point or a comma', () => {
    expect([parseGb('50'), parseGb(' 2,5 '), parseGb('0.5'), parseGb('0', 0)]).toEqual([50000, 2500, 500, 0]);
    for (const bad of ['', '0', '-1', '1e3', 'ten', '5000000']) expect(parseGb(bad), bad).toBeNull();
  });

  it('sends the usage only when it was edited', () => {
    const was = formOf(wwan);
    expect(was).toEqual({ limit: '50', day: '31', cutoff: true, used: '12.34' });
    expect(inputOf('wwan', { ...was, limit: '60' }, was)).toEqual({
      input: { uplink: 'wwan', enabled: true, limit_mb: 60000, reset_day: 31, cutoff: true },
    });
    expect(inputOf('wwan', { ...was, used: '20' }, was)).toMatchObject({
      input: { correct: true, used_mb: 20000 },
    });
    expect(inputOf('wwan', { ...was, limit: 'x' }, was)).toEqual({ errors: { limit: true, used: false } });
  });

  it('demo: set, cut off, allow until the reset, remove', async () => {
    const b = createMockBackend();
    await b.session.login('root', 'demo');
    const s = await b.allowance.set({
      uplink: 'wan2',
      enabled: true,
      limit_mb: 100,
      reset_day: 31,
      cutoff: true,
      correct: true,
      used_mb: 100,
    });
    expect(s.ok && cutUplinks(s.data).map((u) => u.interface)).toEqual(['wan2']);
    const l = await b.allowance.lift('wan2', true);
    expect(l.ok && l.data.uplinks.find((u) => u.interface === 'wan2')?.state).toBe('lifted');
    const off = await b.allowance.set({ uplink: 'wan2', enabled: false });
    expect(off.ok && off.data.uplinks.find((u) => u.interface === 'wan2')).toEqual({
      interface: 'wan2',
      enabled: false,
    });
    const bad = await b.allowance.set({ uplink: 'wan', enabled: true, limit_mb: 0, reset_day: 1 });
    expect(!bad.ok && bad.error.fields).toEqual({ limit_mb: 'out-of-range' });
  });

  it('demo periods: the last day of a shorter month', () => {
    const p = period(31, new Date(2027, 1, 28, 12).getTime());
    expect([new Date(p.start * 1000).getDate(), new Date(p.end * 1000).getMonth()]).toEqual([28, 2]);
    expect(new Date(period(15, new Date(2027, 0, 3).getTime()).start * 1000).getFullYear()).toBe(2026);
  });
});
