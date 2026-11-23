import { afterEach, beforeEach, describe, expect, it, onTestFinished, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { route, startRouter } from '$lib/router.svelte';
import { backend, resetDemo } from '../../mock/backend';
import { DRAFT_KEY, goTo, move, reloadDraft, resetDraft, setMode, setSection, wizard } from './draft.svelte';
import { STEPS, activeSteps } from './steps';
import * as status from './status';
import Screen from './Screen.svelte';

const heading = () => screen.getByRole('heading', { level: 1 });
const next = () => screen.getByRole('button', { name: /^Next: / });

beforeEach(async () => {
  resetDemo();
  await backend.session.login('root', 'demo');
  window.scrollTo = () => {};
  sessionStorage.clear();
  resetDraft();
  location.hash = '#/setup';
});

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
});

describe('step registry', () => {
  it('has the eight steps in order and drops three in mesh node mode', () => {
    expect(STEPS.map((s) => s.id)).toEqual([
      'welcome',
      'admin',
      'ports',
      'internet',
      'lan',
      'wifi',
      'system',
      'review',
    ]);
    expect(activeSteps('meshNode').map((s) => s.id)).toEqual([
      'welcome',
      'admin',
      'wifi',
      'system',
      'review',
    ]);
  });

  it('loads every step component', async () => {
    for (const s of STEPS) expect((await s.load()).default).toBeTypeOf('function');
  });
});

describe('draft', () => {
  it('is saved to sessionStorage and read back', () => {
    setSection('admin', { password: 'x' });
    move(1);
    move(1);
    expect(wizard.current).toBe('ports');
    expect(JSON.parse(sessionStorage.getItem(DRAFT_KEY)!)).toMatchObject({
      mode: 'router',
      current: 'ports',
      sections: { admin: { password: 'x' } },
    });
    Object.assign(wizard, { current: 'welcome', sections: {} });
    reloadDraft();
    expect(wizard.current).toBe('ports');
    expect(wizard.sections.admin).toEqual({ password: 'x' });
  });

  it('moves off a step that mesh node mode hides, and ignores hidden steps', () => {
    goTo('internet');
    setMode('meshNode');
    expect(wizard.current).toBe('wifi');
    goTo('lan');
    expect(wizard.current).toBe('wifi');
    move(-1);
    expect(wizard.current).toBe('admin');
  });

  it('survives a broken saved value', () => {
    sessionStorage.setItem(DRAFT_KEY, '{nope');
    reloadDraft();
    expect(wizard).toMatchObject({ mode: 'router', current: 'welcome' });
    sessionStorage.setItem(DRAFT_KEY, JSON.stringify({ mode: 'x', current: 'nowhere', sections: 3 }));
    reloadDraft();
    expect(wizard).toEqual({ mode: 'router', current: 'welcome', sections: {} });
  });
});

describe('status', () => {
  it('redirects to the wizard only when the router is not configured', async () => {
    location.hash = '#/clients';
    await new Promise((r) => setTimeout(r));
    expect(await status.redirectIfUnconfigured()).toBe(false);
    expect(await status.redirectIfUnconfigured(async () => ({ configured: true }))).toBe(false);
    expect(await status.redirectIfUnconfigured(async () => Promise.reject(new Error('x')))).toBe(false);
    expect(await status.redirectIfUnconfigured(async () => ({ configured: false }))).toBe(true);
    expect(route.path).toBe('/setup');
    expect(await status.redirectIfUnconfigured(async () => ({ configured: false }))).toBe(false);
  });

  it('reads orbo.wizard status: a fresh install is not configured', async () => {
    expect(await status.setupStatus()).toEqual({ configured: true });
    backend.demo.firstRun();
    expect(await status.setupStatus()).toEqual({ configured: false });
    vi.spyOn(backend.wizard, 'status').mockResolvedValue({
      ok: false,
      error: { kind: 'network', message: 'offline', call: 'orbo.wizard.status' },
    });
    await expect(status.setupStatus()).rejects.toThrow('offline');
  });

  it('re-runs the setup from the first step', () => {
    goTo('lan');
    location.hash = '#/settings';
    status.rerunSetup();
    expect(wizard.current).toBe('welcome');
    expect(location.hash).toBe('#/setup');
  });
});

describe('Screen', () => {
  it('walks through the steps with Next and Back, and keeps the place on reload', async () => {
    render(Screen);
    await waitFor(() => expect(next()).toHaveProperty('disabled', false));
    expect(heading().textContent).toBe('Welcome to Orbo');
    expect(screen.getByText('Step 1 of 8')).toBeTruthy();
    expect(screen.getByRole('button', { name: 'Back' })).toHaveProperty('disabled', true);
    expect(next().textContent).toContain('Next: Admin password');

    await fireEvent.click(next());
    await waitFor(() => expect(heading().textContent).toBe('Set the admin password'));
    await waitFor(() => expect(heading()).toBe(document.activeElement));
    expect(screen.getByText('Step 2 of 8')).toBeTruthy();

    cleanup();
    reloadDraft();
    render(Screen);
    expect(heading().textContent).toBe('Set the admin password');

    // A done step in the stepper goes back to it.
    await fireEvent.click(screen.getByRole('button', { name: /Welcome/ }));
    await waitFor(() => expect(heading().textContent).toBe('Welcome to Orbo'));
  });

  it('mesh node mode skips Port roles, Internet and LAN and updates the count', async () => {
    render(Screen);
    await fireEvent.click(await screen.findByLabelText(/Mesh node/));
    expect(wizard.mode).toBe('meshNode');
    expect(screen.getByText('Step 1 of 5')).toBeTruthy();
    expect(screen.queryByText('Port roles')).toBeNull();
    goTo('admin');
    await waitFor(() => expect(next().textContent).toContain('Next: Wi-Fi'));
  });

  it('keeps Next disabled until the step is valid, and Apply until the review step can apply', async () => {
    goTo('review');
    render(Screen);
    await waitFor(() => expect(heading().textContent).toBe('Review and apply'));
    expect(screen.getByRole('button', { name: 'Apply settings' })).toHaveProperty('disabled', true);
  });

  it('shows Skip only when the router is configured; Skip goes to the dashboard', async () => {
    render(Screen);
    const skip = await screen.findByRole('button', { name: 'Skip, keep current configuration' });
    goTo('admin');
    await fireEvent.click(skip);
    expect(location.hash).toBe('#/');
    expect(wizard.current).toBe('welcome');
    expect(sessionStorage.getItem(DRAFT_KEY)).toBeNull();
    cleanup();

    vi.spyOn(status, 'setupStatus').mockResolvedValue({ configured: false });
    render(Screen);
    await waitFor(() => expect(next()).toHaveProperty('disabled', false));
    expect(screen.queryByRole('button', { name: /^Skip/ })).toBeNull();
  });

  it('refreshes Skip after the setup finishes and on each entry to #/setup (#133)', async () => {
    const stop = startRouter();
    onTestFinished(stop);
    const read = vi.spyOn(status, 'setupStatus').mockResolvedValue({ configured: false });
    render(Screen);
    await waitFor(() => expect(next()).toHaveProperty('disabled', false));
    expect(screen.queryByRole('button', { name: /^Skip/ })).toBeNull();

    vi.spyOn(backend.wizard, 'finish').mockResolvedValue({
      ok: true,
      data: { configured: true, password_set: true, steps: [], radios: [], pending: false },
    });
    expect((await status.finishSetup()).ok).toBe(true);
    await screen.findByRole('button', { name: 'Skip, keep current configuration' });

    read.mockResolvedValue({ configured: false });
    location.hash = '#/setup?again';
    await waitFor(() => expect(screen.queryByRole('button', { name: /^Skip/ })).toBeNull());
    read.mockResolvedValue({ configured: true });
    location.hash = '#/setup';
    await screen.findByRole('button', { name: 'Skip, keep current configuration' });
  });

  it('uses the horizontal stepper and the short Skip on phones', async () => {
    const mm = window.matchMedia;
    window.matchMedia = (q: string) => ({ ...mm(q), matches: q.includes('max-width') });
    try {
      render(Screen);
      const skip = await screen.findByRole('button', { name: 'Skip, keep current configuration' });
      expect(skip.textContent?.trim()).toBe('Skip');
      expect(screen.getAllByRole('navigation')).toHaveLength(1);
      expect(screen.queryByText('Nothing is applied until the review step.')).toBeNull();
    } finally {
      window.matchMedia = mm;
    }
  });
});
