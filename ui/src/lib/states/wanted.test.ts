// router packages (#403): the banner that says what a router still has to install, and the review card.
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { backend, ok, type Backend, type WantedPackages as Wanted, type WizardPlan } from '$api';
import { createMockBackend } from '../../mock/backend';
import RouterPackages from '../../routes/setup/review/RouterPackages.svelte';
import { buildPlan, routerFeatures } from '../../routes/setup/review/plan';
import { features } from './features.svelte';
import WantedPackages from './WantedPackages.svelte';

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  features.list = null;
});

const NONE: Wanted = { features: [], state: 'none' };
function mount(states: Wanted[]) {
  const wanted = vi.fn(async () => ok(states.length > 1 ? states.shift()! : states[0]!));
  const want = vi.fn(async (ids: string[]) =>
    ok<Wanted>(ids.length ? { features: ['mwan3'], state: 'waiting' } : NONE),
  );
  const refresh = vi.fn(async () => {});
  render(WantedPackages, {
    api: { packages: { wanted, want } } as unknown as Pick<Backend, 'packages'>,
    store: { refresh } as never,
    pollMs: 10,
  });
  return { wanted, want, refresh };
}

describe('WantedPackages', () => {
  it('shows nothing when nothing is missing, and asks once', async () => {
    const { wanted } = mount([NONE]);
    await waitFor(() => expect(wanted).toHaveBeenCalledTimes(1));
    await new Promise((r) => setTimeout(r, 40));
    expect(wanted).toHaveBeenCalledTimes(1);
    expect(screen.queryByRole('status')).toBeNull();
  });

  it('says it waits for internet, then installs, then goes away', async () => {
    const { refresh } = mount([
      { features: ['mwan3', 'doh'], state: 'offline', reason: 'setup' },
      { features: ['mwan3', 'doh'], state: 'offline', reason: 'setup' },
      NONE,
    ]);
    await screen.findByText('Router packages are waiting for internet');
    expect(screen.getByRole('status').textContent).toContain('Dual WAN, Encrypted DNS');
    await waitFor(() => expect(screen.queryByRole('status')).toBeNull());
    expect(refresh).toHaveBeenCalled();
  });

  it('gives the reason of a failure, and lets the user retry or give up', async () => {
    const failed: Wanted = {
      features: ['mwan3'],
      state: 'failed',
      error: 'no-space',
      message: 'needs 900 KiB, 100 KiB free',
      retry_at: 1_798_700_000,
    };
    const { want } = mount([failed]);
    await screen.findByText(/not enough free storage/);
    expect(screen.getByText('needs 900 KiB, 100 KiB free')).toBeTruthy();
    await fireEvent.click(screen.getByRole('button', { name: 'Try again' }));
    expect(want).toHaveBeenCalledWith(['mwan3']);
    await fireEvent.click(await screen.findByRole('button', { name: 'Don’t install' }));
    expect(want).toHaveBeenLastCalledWith([]);
  });
});

describe('router packages in the wizard', () => {
  const plan = async (): Promise<WizardPlan> => {
    const b = createMockBackend();
    await b.session.login('root', 'orbo');
    const r = await b.wizard.defaults();
    if (!r.ok) throw new Error('defaults');
    return r.data;
  };

  it('only a router gets them', async () => {
    const p = await plan();
    expect(routerFeatures(p)).toEqual(['mwan3', 'sqm', 'wireguard', 'doh']);
    for (const mode of ['ap', 'satellite'] as const)
      expect(routerFeatures({ ...p, internet: { mode, uplinks: [] } })).toEqual([]);
    const off = buildPlan({ review: { router_packages: false } }, p);
    expect(off.router_packages).toBe(false);
    expect(routerFeatures({ ...off, lan: { ...p.lan!, dns: { mode: 'encrypted' } } })).toContain('doh');
    expect(routerFeatures(off)).not.toContain('sqm');
  });

  it('lists what is missing with its size, and can be turned off', async () => {
    vi.spyOn(backend.features, 'list').mockResolvedValue(
      ok([
        { id: 'mwan3', installed: true, packages: ['mwan3'] },
        { id: 'sqm', installed: false, packages: ['sqm-scripts'] },
      ]),
    );
    vi.spyOn(backend.packages, 'estimate').mockResolvedValue(
      ok({ install: ['sqm-scripts'], needed: 2 * 1024 * 1024, free: 1024 * 1024, fits: false }),
    );
    const onchange = vi.fn();
    render(RouterPackages, { plan: await plan(), onchange });
    await screen.findByText(/Not enough storage: they need 2.0 MB/);
    expect(screen.getByText('sqm-scripts')).toBeTruthy();
    expect(screen.queryByText('mwan3')).toBeNull();
    await fireEvent.click(screen.getByRole('switch', { name: /Install the router packages/ }));
    expect(onchange).toHaveBeenCalledWith(false);
  });
});

describe('mock: the demo follows orbo.packages', () => {
  it('want installs what is missing, then nothing is wanted', async () => {
    let now = 1_798_700_000_000;
    const b = createMockBackend({ clock: { now: () => now } as never });
    await b.session.login('root', 'orbo');
    const none = await b.packages.wanted();
    expect(none.ok && none.data).toEqual(NONE);
    const r = await b.packages.want(['nlbwmon']);
    expect(r.ok && r.data.state).toBe('installing');
    now += 60_000;
    const after = await b.packages.wanted();
    expect(after.ok && after.data).toEqual(NONE);
    const bad = await b.packages.want(['nope' as never]);
    expect(bad.ok).toBe(false);
  });
});
