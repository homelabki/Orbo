import { describe, expect, it } from 'vitest';
import en from '../i18n/en.json';
import { load, resolve, type ScreenModule } from './index';
import { HOME, NAV, NAV_ITEMS } from './nav';

const mod = {} as ScreenModule;
const files = {
  pages: { clients: () => Promise.resolve(mod) },
  screens: { setup: () => Promise.resolve(mod) },
};

describe('resolve', () => {
  it('opens the dashboard at #/', () => {
    expect(resolve({ segments: [] }, files)).toMatchObject({ id: HOME, kind: 'soon' });
  });

  it('loads a Page.svelte with the remaining segments as params', () => {
    const r = resolve({ segments: ['clients', 'aa:bb'] }, files);
    expect(r).toMatchObject({ kind: 'page', id: 'clients', params: ['aa:bb'] });
    expect(r.kind === 'page' && r.nav?.label).toBe('nav.clients');
  });

  it('loads a full-screen Screen.svelte', () => {
    expect(resolve({ segments: ['setup', '2'] }, files)).toMatchObject({ kind: 'screen', params: ['2'] });
  });

  it('shows "coming soon" for nav items without a screen, 404 for anything else', () => {
    expect(resolve({ segments: ['wifi'] }, files)).toMatchObject({ kind: 'soon', id: 'wifi' });
    expect(resolve({ segments: ['wifi', 'extra'] }, files).kind).toBe('not-found');
    expect(resolve({ segments: ['nope'] }, files).kind).toBe('not-found');
  });

  it('caches loaded modules and retries failed ones', async () => {
    let calls = 0;
    const flaky = () => (++calls === 1 ? Promise.reject(new Error('offline')) : Promise.resolve(mod));
    await expect(load(flaky)).rejects.toThrow('offline');
    await expect(load(flaky)).resolves.toBe(mod);
    await load(flaky);
    expect(calls).toBe(2);
  });
});

describe('navigation', () => {
  it('has the six design-system groups in order', () => {
    expect(NAV.map((g) => g.id)).toEqual([
      'overview',
      'clients',
      'network',
      'security',
      'insights',
      'system',
    ]);
  });

  it('has unique ids and a label for every group and item', () => {
    const ids = NAV_ITEMS.map((i) => i.id);
    expect(new Set(ids).size).toBe(ids.length);
    for (const key of [...NAV.map((g) => g.label), ...NAV_ITEMS.map((i) => i.label)])
      expect(en).toHaveProperty([key]);
  });
});
