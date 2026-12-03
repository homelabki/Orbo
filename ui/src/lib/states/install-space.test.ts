// install space (#210): the shared check before every package install.
import { describe, expect, it } from 'vitest';
import type { Backend, InstallEstimate } from '$api';
import { checkInstallSpace, spaceFigures, spaceLevel, SPACE_WARN_PCT } from './install-space';

const MB = 1024 * 1024;
const est = (o: Partial<InstallEstimate> = {}): InstallEstimate => ({
  install: ['pkg'],
  needed: 1 * MB,
  total: 32 * MB,
  used: 20 * MB,
  free: 12 * MB,
  percent_now: 62,
  percent_after: 65,
  fits: true,
  ...o,
});

describe('spaceLevel', () => {
  it('is ok below 90%, warn from 90%, block when it does not fit', () => {
    expect(SPACE_WARN_PCT).toBe(90);
    expect(spaceLevel(est())).toBe('ok');
    expect(spaceLevel(est({ percent_after: 89 }))).toBe('ok');
    expect(spaceLevel(est({ percent_after: 90 }))).toBe('warn');
    expect(spaceLevel(est({ percent_after: 99, fits: false }))).toBe('block');
  });
  it('is unknown without figures, ok when nothing is added', () => {
    expect(spaceLevel(null)).toBe('unknown');
    expect(spaceLevel(est({ percent_after: undefined, needed: undefined }))).toBe('unknown');
    expect(spaceLevel(est({ needed: 0, percent_now: 95, percent_after: 95 }))).toBe('ok');
  });
});

describe('spaceFigures', () => {
  it('gives used now → after and free left', () => {
    expect(spaceFigures(est({ needed: 2 * MB }))).toEqual({
      usedNow: 20 * MB,
      usedAfter: 22 * MB,
      freeNow: 12 * MB,
      freeAfter: 10 * MB,
      total: 32 * MB,
      pctNow: 62,
      pctAfter: 65,
      needed: 2 * MB,
    });
    expect(spaceFigures(est({ needed: 20 * MB }))?.freeAfter).toBe(0);
    expect(spaceFigures(est({ total: undefined }))).toBeNull();
  });
});

describe('checkInstallSpace', () => {
  const api = (r: Awaited<ReturnType<Backend['packages']['estimate']>>) =>
    ({ packages: { estimate: async () => r } }) as unknown as Pick<Backend, 'packages'>;

  it('asks the router and grades the answer', async () => {
    const e = est({ percent_after: 93 });
    expect(await checkInstallSpace(api({ ok: true, data: e }), { packages: ['x'] })).toEqual({
      level: 'warn',
      estimate: e,
    });
  });
  it('never blocks on its own failure', async () => {
    const error = { kind: 'not-found', message: 'no method', call: 'orbo.packages.estimate' } as const;
    expect((await checkInstallSpace(api({ ok: false, error }), { feature: 'nlbwmon' })).level).toBe(
      'unknown',
    );
    expect((await checkInstallSpace({}, { feature: 'nlbwmon' })).level).toBe('unknown');
    const throwing = { packages: { estimate: () => Promise.reject(new Error('x')) } } as unknown as Pick<
      Backend,
      'packages'
    >;
    expect((await checkInstallSpace(throwing, { feature: 'nlbwmon' })).level).toBe('unknown');
  });
});
