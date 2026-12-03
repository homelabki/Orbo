// Apps (#78): the screen's helpers and the page on the mock backend.
import { render, screen, fireEvent } from '@testing-library/svelte';
import { describe, expect, it } from 'vitest';
import { unwrap, type AppUsage } from '$api';
import { backend, resetDemo } from '../../mock/backend';
import { status as mockStatus } from '../../mock/apps';
import { appRows, dayTotals, deviceRows, headline, weekTotals } from './model';

describe('apps model', () => {
  it('bars are shares of the busiest app', () => {
    const rows = appRows([
      { id: 'a', name: 'A', rx: 80, tx: 20 },
      { id: 'b', name: 'B', rx: 25, tx: 25 },
    ]);
    expect(rows.map((r) => [r.rxBar, r.txBar])).toEqual([
      [80, 20],
      [25, 25],
    ]);
    expect(appRows([])).toEqual([]);
  });

  it('sums the week per app, busiest first', () => {
    const days = [
      { day: '2026-11-21', apps: [{ id: 'x', name: 'X', rx: 10, tx: 0 }] },
      {
        day: '2026-11-22',
        apps: [
          { id: 'y', name: 'Y', rx: 15, tx: 0 },
          { id: 'x', name: 'X', rx: 1, tx: 1 },
        ],
      },
    ];
    expect(weekTotals(days)).toEqual([
      { id: 'y', name: 'Y', rx: 15, tx: 0 },
      { id: 'x', name: 'X', rx: 11, tx: 1 },
    ]);
    expect(weekTotals(days, 1)).toHaveLength(1);
    expect(dayTotals(days)).toEqual([10, 17]);
  });

  it('names devices from the client list, the MAC otherwise', () => {
    const app: AppUsage = {
      id: 'netify.zoom',
      name: 'Zoom',
      rx: 30,
      tx: 10,
      devices: [
        { mac: 'AA:00:00:00:00:01', rx: 20, tx: 10 },
        { mac: 'AA:00:00:00:00:02', rx: 10, tx: 0 },
      ],
    };
    const rows = deviceRows(app, [{ mac: 'aa:00:00:00:00:01', name: 'Laptop' } as never]);
    expect(rows.map((r) => [r.name, r.share])).toEqual([
      ['Laptop', 75],
      ['AA:00:00:00:00:02', 25],
    ]);
  });

  it('headline skips unknown traffic', () => {
    const base = { installed: true, enabled: true, running: true, local_only: true, days: [] };
    expect(
      headline({
        ...base,
        apps: [
          { id: 'unknown', name: 'Unknown', rx: 9e9, tx: 0, devices: [] },
          { id: 'netify.youtube', name: 'YouTube', rx: 2e9, tx: 1e8, devices: [] },
        ],
      }),
    ).toBe('YouTube used the most today: 2.1 GB');
    expect(headline({ ...base, apps: [] })).toBe('Which apps use your internet');
  });
});

describe('apps mock', () => {
  it('counts today from midnight, even in the first minute', () => {
    const t = new Date(2026, 11, 3, 0, 0, 30).getTime();
    const s = mockStatus({}, true, t, 1);
    expect(s.apps.length).toBeGreaterThan(0);
    expect(headline(s)).toMatch(/used the most today/);
  });
});

describe('apps page', () => {
  it('lists apps, opens one to show its devices, says it stays on the router', async () => {
    resetDemo();
    unwrap(await backend.session.login('root', 'demo'));
    const { default: Page } = await import('./Page.svelte');
    render(Page);
    expect(await screen.findByRole('heading', { name: /Netflix used the most today/ })).toBeTruthy();
    expect(screen.getByText('Stays on your router.')).toBeTruthy();
    expect(screen.getByRole('switch', { name: 'Recognise apps' })).toBeTruthy();
    const netflix = screen.getByRole('button', { name: /^Netflix/ });
    await fireEvent.click(netflix);
    expect(netflix.getAttribute('aria-expanded')).toBe('true');
    expect(await screen.findByText('Living-room TV')).toBeTruthy();
    expect(screen.getByText('Last 7 days')).toBeTruthy();
  });
});
