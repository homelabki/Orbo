import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { backend, ok, type WizardSystem } from '$api';
import System from '../steps/System.svelte';
import * as zones from './zones';
import { clockIn, searchZones, zoneLabel } from './zones';

const ZONES = [
  { name: 'America/New_York', tz: 'EST5EDT,M3.2.0,M11.1.0' },
  { name: 'America/Sao_Paulo', tz: '<-03>3' },
  { name: 'Europe/Paris', tz: 'CET-1CEST,M3.5.0,M10.5.0/3' },
  { name: 'Europe/Zurich', tz: 'CET-1CEST,M3.5.0,M10.5.0/3' },
  { name: 'UTC', tz: 'UTC0' },
];

describe('zones', () => {
  it('searches by any word, ignoring case, accents, underscores and slashes', () => {
    expect(searchZones(ZONES, 'new york').map((z) => z.name)).toEqual(['America/New_York']);
    expect(searchZones(ZONES, 'São').map((z) => z.name)).toEqual(['America/Sao_Paulo']);
    expect(searchZones(ZONES, 'europe/').map((z) => z.name)).toEqual(['Europe/Paris', 'Europe/Zurich']);
    expect(searchZones(ZONES, 'u').length).toBeGreaterThan(1);
    expect(searchZones(ZONES, 'utc')[0]!.name).toBe('UTC');
    expect(searchZones(ZONES, '')).toHaveLength(5);
    expect(searchZones(ZONES, 'atlantis')).toEqual([]);
  });

  it('shows names and the clock in a zone', () => {
    expect(zoneLabel('America/New_York')).toBe('America/New York');
    const at = Date.UTC(2026, 10, 22, 13, 2);
    expect(clockIn('Europe/Paris', at)).toBe('14:02, Sunday 22 November');
    expect(clockIn('Nowhere/Land', at)).toBe('13:02, Sunday 22 November');
  });
});

describe('System step', () => {
  let draft: WizardSystem | undefined;
  let valid = false;
  let next: (() => boolean | Promise<boolean>) | null = null;

  function mount(start?: WizardSystem, browser = 'Europe/Zurich') {
    draft = start;
    vi.spyOn(zones, 'browserZone').mockReturnValue(browser);
    vi.spyOn(backend.wizard, 'timezones').mockResolvedValue(ok(ZONES));
    render(System, {
      draft: start,
      mode: 'router',
      onChange: (v: WizardSystem) => (draft = v),
      onValid: (v: boolean) => (valid = v),
      setMode: () => {},
      goTo: () => {},
      registerNext: (h: (() => boolean | Promise<boolean>) | null) => (next = h),
    });
  }
  const zone = () => screen.getByRole('combobox', { name: 'Time zone' });
  const host = () => screen.getByLabelText('Router name');

  beforeEach(async () => {
    sessionStorage.clear();
    valid = false;
    next = null;
    await backend.session.login('root', 'demo');
  });
  afterEach(async () => {
    cleanup();
    vi.restoreAllMocks();
    delete document.documentElement.dataset.theme;
    await backend.session.logout();
  });

  it('starts from the router with the browser’s time zone and the update check off', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    expect(draft).toEqual({
      hostname: 'orbo-home',
      zonename: 'Europe/Zurich',
      update_check: false,
      theme: 'system',
    });
    expect((zone() as HTMLInputElement).value).toBe('Europe/Zurich');
    expect(screen.getByText('Detected from your browser')).toBeTruthy();
    expect(
      (screen.getByRole('switch', { name: 'Check for updates automatically' }) as HTMLInputElement).checked,
    ).toBe(false);
    expect(screen.getByText('Orbo never sends telemetry.')).toBeTruthy();
  });

  it('keeps the router’s zone when the browser’s is not in the list', async () => {
    mount(undefined, 'Asia/Tokyo');
    await waitFor(() => expect(valid).toBe(true));
    expect(draft?.zonename).toBe('Europe/Paris');
    expect(screen.queryByText('Detected from your browser')).toBeNull();
  });

  it('picks a zone from the keyboard', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    await fireEvent.focus(zone());
    await fireEvent.input(zone(), { target: { value: 'york' } });
    expect(zone().getAttribute('aria-expanded')).toBe('true');
    expect(screen.getAllByRole('option').map((o) => o.textContent?.trim())).toEqual(['America/New York']);
    await fireEvent.keyDown(zone(), { key: 'Enter' });
    expect(draft?.zonename).toBe('America/New_York');
    expect(zone().getAttribute('aria-expanded')).toBe('false');
    expect((zone() as HTMLInputElement).value).toBe('America/New York');

    await fireEvent.input(zone(), { target: { value: 'zzz' } });
    expect(screen.getByText(/No time zone matches/)).toBeTruthy();
    await fireEvent.keyDown(zone(), { key: 'Escape' });
    expect((zone() as HTMLInputElement).value).toBe('America/New York');

    await fireEvent.keyDown(zone(), { key: 'ArrowDown' });
    await fireEvent.keyDown(zone(), { key: 'ArrowDown' });
    await fireEvent.keyDown(zone(), { key: 'Enter' });
    expect(draft?.zonename).toBe('America/Sao_Paulo');
  });

  it('checks the router name', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    await fireEvent.input(host(), { target: { value: 'my_router' } });
    expect(screen.getByText(/Use letters, digits and hyphens only/)).toBeTruthy();
    expect(valid).toBe(false);
    await fireEvent.input(host(), { target: { value: '' } });
    expect(screen.getByText('Give the router a name.')).toBeTruthy();
    await fireEvent.input(host(), { target: { value: 'attic-ap' } });
    expect(valid).toBe(true);
    expect(draft?.hostname).toBe('attic-ap');
  });

  it('turns the update check on and previews the theme, arrows included', async () => {
    mount({ hostname: 'orbo-home', zonename: 'Europe/Paris', update_check: false, theme: 'system' });
    await waitFor(() => expect(valid).toBe(true));
    await fireEvent.click(screen.getByRole('switch', { name: 'Check for updates automatically' }));
    expect(draft?.update_check).toBe(true);
    await fireEvent.click(screen.getByRole('radio', { name: 'Dark' }));
    expect(draft?.theme).toBe('dark');
    expect(document.documentElement.dataset.theme).toBe('dark');
    await fireEvent.keyDown(screen.getByRole('radio', { name: 'Dark' }), { key: 'ArrowRight' });
    expect(draft?.theme).toBe('system');
    expect(document.documentElement.dataset.theme).toBeUndefined();
    expect(screen.getByRole('radio', { name: 'System' }).getAttribute('tabindex')).toBe('0');
    cleanup();
    expect(document.documentElement.dataset.theme).toBeUndefined();
  });

  it('maps the router’s issues for this step to the fields and stays', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    const validate = vi.spyOn(backend.wizard, 'validate').mockResolvedValue(
      ok({
        valid: false,
        errors: [
          { step: 'system', field: 'system.zonename', code: 'not-found' },
          { step: 'admin', field: 'admin.password', code: 'required' },
        ],
        warnings: [],
        changes: [],
      }),
    );
    expect(await next!()).toBe(false);
    expect(validate.mock.calls[0]![0].system.zonename).toBe('Europe/Zurich');
    expect(screen.getByText('Pick a time zone from the list.')).toBeTruthy();
    expect(document.activeElement).toBe(zone());
    validate.mockResolvedValue(ok({ valid: true, errors: [], warnings: [], changes: [] }));
    expect(await next!()).toBe(true);
  });
});
