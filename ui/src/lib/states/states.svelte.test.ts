import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { createRawSnippet, flushSync } from 'svelte';
import type { ApiError, Backend, InstallEstimate, PackageJob, Result } from '$api';
import en from '$i18n/en.json';
import { createMockBackend, INSTALL_MS } from '../../mock/backend';
import { manualClock } from '../../mock/clock';
import { createConnection } from './connection.svelte';
import { describeError, errorDetails, formatSize, isConnectionError } from './describe';
import { createFeatureStore } from './features.svelte';
import ErrorBanner from './ErrorBanner.svelte';
import FeatureGate from './FeatureGate.svelte';
import LoadingSkeleton from './LoadingSkeleton.svelte';
import LostConnection from './LostConnection.svelte';
import { Resource, resource } from './resource.svelte';

const html = (markup: string) => createRawSnippet(() => ({ render: () => markup }));
const fail = (kind: ApiError['kind'], extra: Partial<ApiError> = {}): Result<never> => ({
  ok: false,
  error: { kind, message: `${kind} happened`, ...extra },
});
const tick = () => new Promise((r) => setTimeout(r, 0));

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
  vi.useRealTimers();
});

describe('describeError', () => {
  it('has a reason and a fix for every error kind', () => {
    const kinds: ApiError['kind'][] = [
      'session-expired',
      'permission-denied',
      'not-found',
      'invalid',
      'conflict',
      'timeout',
      'network',
      'unknown',
    ];
    for (const kind of kinds) {
      expect(en).toHaveProperty(`error.${kind}`);
      expect(en).toHaveProperty(`error.${kind}.fix`);
    }
    const d = describeError({ kind: 'timeout', message: 'x' }, 'the Wi-Fi status');
    expect(d.title).toBe('Orbo could not load the Wi-Fi status.');
    expect(d.reason).toBe('The router did not answer in time.');
  });

  // #310: nothing to highlight when the router named no field.
  it('asks to check the highlighted values only when there are some', () => {
    expect(describeError({ kind: 'invalid', message: '', fields: { host: 'bad-value' } }).fix).toBe(
      'Check the highlighted values and try again.',
    );
    expect(describeError({ kind: 'invalid', message: 'ubus status 2' }).fix).toMatch(
      /may not match this page/,
    );
  });

  it('tells a lost connection from a slow ubus call', () => {
    expect(isConnectionError({ kind: 'network', message: '' })).toBe(true);
    expect(isConnectionError({ kind: 'timeout', message: '' })).toBe(true);
    expect(isConnectionError({ kind: 'timeout', message: '', code: 7 })).toBe(false);
    expect(isConnectionError({ kind: 'permission-denied', message: '' })).toBe(false);
  });

  it('lists call, code and message in the details', () => {
    expect(
      errorDetails({ kind: 'timeout', call: 'iwinfo.info', code: 7, message: 'Request timed out' }),
    ).toBe('Call: iwinfo.info\nCode: 7\nMessage: Request timed out');
  });

  it('formats package sizes', () => {
    expect(formatSize(900)).toBe('900 B');
    expect(formatSize(188_416)).toBe('184 KB');
    expect(formatSize(1_468_006)).toBe('1.4 MB');
  });
});

describe('Connection', () => {
  beforeEach(() => vi.useFakeTimers());

  it('is lost on network errors only, counts down, probes and restores', async () => {
    let up = false;
    const probe = vi.fn(async () => (up ? { ok: true as const, data: {} } : fail('network')));
    const c = createConnection({ probe, delays: [3, 5] });
    const restored = vi.fn();
    c.onRestored(restored);

    c.report(fail('permission-denied'));
    expect(c.lost).toBe(false);
    c.report(fail('network'));
    expect(c.lost).toBe(true);
    expect(c.nextIn).toBe(3);

    await vi.advanceTimersByTimeAsync(3000);
    expect(probe).toHaveBeenCalledTimes(1);
    expect(c.lost).toBe(true);
    expect(c.nextIn).toBe(5);

    up = true;
    await c.retryNow();
    expect(c.lost).toBe(false);
    expect(restored).toHaveBeenCalledTimes(1);
    await vi.advanceTimersByTimeAsync(10_000);
    expect(probe).toHaveBeenCalledTimes(2);
  });

  it('clears as soon as any call gets an answer', () => {
    const c = createConnection();
    c.report(fail('timeout'));
    expect(c.lost).toBe(true);
    c.report(fail('not-found'));
    expect(c.lost).toBe(false);
    c.reset();
  });
});

describe('resource', () => {
  it('loads, fails with the error kept, reloads, and polls', async () => {
    vi.useFakeTimers();
    const results: Result<number>[] = [{ ok: true, data: 1 }, fail('unknown'), { ok: true, data: 3 }];
    const load = vi.fn(async () => results.shift() ?? { ok: true as const, data: 4 });
    const conn = createConnection();
    const r = new Resource(load, { poll: 1000, connection: conn });
    expect(r.status).toBe('loading');
    const stop = r.start();
    await vi.advanceTimersByTimeAsync(0);
    expect(r.status).toBe('ok');
    expect(r.data).toBe(1);

    await vi.advanceTimersByTimeAsync(1000);
    expect(r.status).toBe('error');
    expect(r.error?.kind).toBe('unknown');
    expect(r.data).toBe(1); // last good data is kept
    expect(r.failedAt).toBeInstanceOf(Date);

    await vi.advanceTimersByTimeAsync(1000);
    expect(r.status).toBe('ok');
    expect(r.data).toBe(3);
    expect(r.error).toBeNull();

    stop();
    await vi.advanceTimersByTimeAsync(5000);
    expect(load).toHaveBeenCalledTimes(3);
  });

  it('pauses polling while the tab is hidden and catches up when shown (#72)', async () => {
    vi.useFakeTimers();
    const load = vi.fn(async () => ({ ok: true as const, data: 1 }));
    const r = new Resource(load, { poll: 1000, connection: null });
    const stop = r.start();
    await vi.advanceTimersByTimeAsync(0);
    expect(load).toHaveBeenCalledTimes(1);
    const hidden = vi.spyOn(document, 'hidden', 'get').mockReturnValue(true);
    await vi.advanceTimersByTimeAsync(5000);
    expect(load).toHaveBeenCalledTimes(1);
    hidden.mockReturnValue(false);
    document.dispatchEvent(new Event('visibilitychange'));
    await vi.advanceTimersByTimeAsync(0);
    expect(load).toHaveBeenCalledTimes(2);
    await vi.advanceTimersByTimeAsync(1000);
    expect(load).toHaveBeenCalledTimes(3);
    stop();
    hidden.mockRestore();
    vi.useRealTimers();
  });

  it('changes its polling interval on the fly (#311)', async () => {
    vi.useFakeTimers();
    const load = vi.fn(async () => ({ ok: true as const, data: 1 }));
    const r = new Resource(load, { poll: 2000, connection: null });
    const stop = r.start();
    await vi.advanceTimersByTimeAsync(0);
    expect(load).toHaveBeenCalledTimes(1);
    r.setPoll(1000); // the 2 s wait restarts as 1 s
    await vi.advanceTimersByTimeAsync(1000);
    expect(load).toHaveBeenCalledTimes(2);
    await vi.advanceTimersByTimeAsync(3000);
    expect(load).toHaveBeenCalledTimes(5);
    r.setPoll(2000);
    await vi.advanceTimersByTimeAsync(1000);
    expect(load).toHaveBeenCalledTimes(5);
    await vi.advanceTimersByTimeAsync(1000);
    expect(load).toHaveBeenCalledTimes(6);
    stop();
    vi.useRealTimers();
  });

  it('reports to the connection and reloads when it comes back', async () => {
    let up = false;
    const conn = createConnection();
    const load = vi.fn(async (): Promise<Result<string>> =>
      up ? { ok: true, data: 'ok' } : fail('network'),
    );
    let r!: Resource<string>;
    const destroy = $effect.root(() => {
      r = resource(load, { connection: conn });
    });
    flushSync();
    await tick();
    expect(r.status).toBe('error');
    expect(conn.lost).toBe(true);

    up = true;
    conn.report({ ok: true, data: null });
    await tick();
    expect(r.status).toBe('ok');
    expect(load).toHaveBeenCalledTimes(2);
    destroy();
    conn.reset();
  });

  it('ignores a result overtaken by a newer reload', async () => {
    const pending: ((r: Result<number>) => void)[] = [];
    const r = new Resource<number>(() => new Promise((done) => pending.push(done)), { connection: null });
    const first = r.reload();
    const second = r.reload();
    pending[1]!({ ok: true, data: 2 });
    await second;
    pending[0]!({ ok: true, data: 1 });
    await first;
    expect(r.data).toBe(2);
  });
});

describe('ErrorBanner', () => {
  it('says what failed and how to fix it, with Retry and details', async () => {
    const onRetry = vi.fn();
    render(ErrorBanner, {
      error: { kind: 'network', call: 'system.board', message: 'Failed to fetch' },
      what: 'the dashboard',
      onRetry,
    });
    const alert = screen.getByRole('alert');
    expect(alert.textContent).toContain('Orbo could not load the dashboard.');
    expect(alert.textContent).toContain('Orbo cannot reach the router.');
    expect(alert.textContent).toContain('Check the cable or Wi-Fi');
    await fireEvent.click(screen.getByRole('button', { name: 'Retry' }));
    expect(onRetry).toHaveBeenCalledTimes(1);
    const summary = screen.getByText('Technical details');
    expect(summary.closest('details')?.textContent).toContain('Call: system.board');
  });
});

describe('LoadingSkeleton', () => {
  it.each(['list', 'table', 'card', 'grid', 'stats'] as const)('%s is busy and announced once', (shape) => {
    render(LoadingSkeleton, { shape, what: 'devices' });
    const group = screen.getByRole('group', { name: 'Loading devices' });
    expect(group.getAttribute('aria-busy')).toBe('true');
    expect(screen.getAllByRole('status')).toHaveLength(1);
    expect(group.querySelectorAll('.skel').length).toBeGreaterThan(2);
  });
});

describe('LostConnection', () => {
  it('shows while lost and offers Retry now', async () => {
    vi.useFakeTimers();
    const probe = vi.fn(async (): Promise<Result<unknown>> => ({ ok: true, data: {} }));
    const conn = createConnection({ probe });
    render(LostConnection, { connection: conn });
    expect(screen.queryByText('Connection to the router lost.')).toBeNull();
    conn.report(fail('network'));
    flushSync();
    expect(screen.getByText('Connection to the router lost.')).toBeTruthy();
    expect(screen.getByText('Reconnecting in 3 s…')).toBeTruthy();
    await fireEvent.click(screen.getByRole('button', { name: 'Retry now' }));
    await vi.advanceTimersByTimeAsync(0);
    flushSync();
    expect(probe).toHaveBeenCalled();
    expect(screen.queryByText('Connection to the router lost.')).toBeNull();
  });
});

describe('FeatureGate', () => {
  async function signedIn() {
    const clock = manualClock(1_800_000_000_000);
    const mock = createMockBackend({ clock });
    await mock.session.login('root', 'pw');
    return { mock, clock };
  }

  it('renders the feature when its package is installed', async () => {
    const { mock } = await signedIn();
    const store = createFeatureStore(mock, { connection: null });
    render(FeatureGate, { feature: 'mwan3', store, children: html('<p>Dual WAN settings</p>') });
    expect(screen.getByRole('group', { name: 'Loading Dual WAN' })).toBeTruthy();
    expect(await screen.findByText('Dual WAN settings')).toBeTruthy();
  });

  it('never blocks the screen when the feature list cannot be read', async () => {
    const api: Pick<Backend, 'features'> = {
      features: {
        list: async () => fail('not-found', { call: 'orbo.packages.features' }),
        install: async () => fail('not-found'),
        job: async () => fail('not-found'),
      },
    };
    const store = createFeatureStore(api, { connection: null });
    render(FeatureGate, { feature: 'nlbwmon', store, children: html('<p>Traffic table</p>') });
    expect(await screen.findByText('Traffic table')).toBeTruthy();
  });

  it('installs a missing package through the card and then shows the feature', async () => {
    const { mock, clock } = await signedIn();
    const store = createFeatureStore(mock, { connection: null, pollMs: 10 });
    render(FeatureGate, { feature: 'nlbwmon', store, children: html('<p>Traffic table</p>') });
    const install = await screen.findByRole('button', { name: 'Install nlbwmon (184 KB)' });
    expect(screen.getByRole('heading', { name: 'Traffic per device needs nlbwmon' })).toBeTruthy();
    await fireEvent.click(install);
    const dialog = screen.getByRole('dialog', { name: 'Install nlbwmon?' });
    expect(dialog.textContent).toContain('184 KB of storage');
    await fireEvent.click(screen.getByRole('button', { name: 'Install' }));
    expect(await screen.findByText('Installing nlbwmon…')).toBeTruthy();
    expect(screen.getByRole('meter', { name: 'Installing nlbwmon…' })).toBeTruthy();
    clock.advance(INSTALL_MS);
    expect(await screen.findByText('Traffic table')).toBeTruthy();
    expect(store.get('nlbwmon')?.installed).toBe(true);
  });

  // install space (#210)
  describe('space check before the install', () => {
    const MB = 1024 * 1024;
    function spaceApi(estimate: Partial<InstallEstimate>) {
      const install = vi.fn(async () => ({
        ok: true as const,
        data: { id: 'j1', state: 'running' as const, log: [] },
      }));
      const api = {
        features: {
          list: async () => ({
            ok: true as const,
            data: [
              { id: 'nlbwmon' as const, installed: false, packages: ['nlbwmon'], installed_size: 188_416 },
            ],
          }),
          install,
          job: async () => ({ ok: true as const, data: { id: 'j1', state: 'running' as const, log: [] } }),
        },
        packages: {
          estimate: async () => ({
            ok: true as const,
            data: {
              install: ['nlbwmon'],
              total: 32 * MB,
              used: 28 * MB,
              free: 4 * MB,
              percent_now: 87,
              fits: true,
              ...estimate,
            },
          }),
        },
      } as unknown as Pick<Backend, 'features' | 'packages'>;
      return { api, install };
    }

    it('warns with the numbers when the flash would be 90% full, then installs anyway', async () => {
      const { api, install } = spaceApi({ needed: 1 * MB, percent_after: 90 });
      const store = createFeatureStore(api, { connection: null, pollMs: 1000 });
      render(FeatureGate, { feature: 'nlbwmon', store, children: html('<p>Traffic table</p>') });
      await fireEvent.click(await screen.findByRole('button', { name: /Install nlbwmon/ }));
      const dialog = screen.getByRole('dialog', { name: 'Install nlbwmon?' });
      await waitFor(() => expect(dialog.textContent).toContain('Storage will be 90% full'));
      expect(dialog.textContent).toContain('28 MB (87%) → 29 MB (90%)');
      expect(dialog.textContent).toContain('3.0 MB of 32 MB');
      await fireEvent.click(screen.getByRole('button', { name: 'Install anyway' }));
      expect(install).toHaveBeenCalledWith('nlbwmon');
    });

    it('blocks an install that does not fit', async () => {
      const { api, install } = spaceApi({ needed: 5 * MB, percent_after: 103, fits: false });
      const store = createFeatureStore(api, { connection: null });
      render(FeatureGate, { feature: 'nlbwmon', store, children: html('<p>Traffic table</p>') });
      await fireEvent.click(await screen.findByRole('button', { name: /Install nlbwmon/ }));
      await waitFor(() => expect(screen.getByText('Not enough free storage')).toBeTruthy());
      expect(screen.queryByRole('button', { name: 'Install' })).toBeNull();
      await fireEvent.click(screen.getByRole('button', { name: 'Got it' }));
      expect(install).not.toHaveBeenCalled();
    });
  });

  // #221: a refusal says why and Technical details carry apk's own message.
  it('explains an install apk refuses and shows its message', async () => {
    const message =
      'ERROR: unable to select packages:\n  netifyd (no such package):\n    required by: world[netifyd]';
    const api: Pick<Backend, 'features'> = {
      features: {
        list: async () => ({ ok: true, data: [{ id: 'netifyd', installed: false, packages: ['netifyd'] }] }),
        install: async () =>
          fail('invalid', {
            message,
            call: 'orbo.packages.install',
            code: 2,
            fields: { feature: 'not-found' },
          }),
        job: async () => fail('not-found'),
      },
    };
    const store = createFeatureStore(api, { connection: null });
    render(FeatureGate, { feature: 'netifyd', store, children: html('<p>Apps</p>') });
    await fireEvent.click(await screen.findByRole('button', { name: /Install netifyd/ }));
    await fireEvent.click(await screen.findByRole('button', { name: 'Install' }));
    await waitFor(() =>
      expect(screen.getByRole('alert').textContent).toContain('package feeds do not offer it'),
    );
    expect(screen.getByRole('alert').textContent).not.toContain('highlighted');
    const details = screen.getByText('Technical details').closest('details')!;
    expect(details.textContent).toContain('netifyd (no such package)');
  });

  it('shows the reason and the installer log when the install fails', async () => {
    const failed: PackageJob = {
      id: 'j1',
      state: 'failed',
      log: ['ERROR: unable to select packages:', '  nlbwmon (no such package):'],
      error: 'apk add exited with status 1',
    };
    const api: Pick<Backend, 'features'> = {
      features: {
        list: async () => ({
          ok: true,
          data: [{ id: 'nlbwmon', installed: false, packages: ['nlbwmon'], installed_size: 188_416 }],
        }),
        install: async () => ({ ok: true, data: { id: 'j1', state: 'running', log: [] } }),
        job: async () => ({ ok: true, data: failed }),
      },
    };
    const store = createFeatureStore(api, { connection: null, pollMs: 1 });
    render(FeatureGate, { feature: 'nlbwmon', store, children: html('<p>Traffic table</p>') });
    await fireEvent.click(await screen.findByRole('button', { name: /Install nlbwmon/ }));
    await fireEvent.click(screen.getByRole('button', { name: 'Install' }));
    await waitFor(() =>
      expect(screen.getByRole('alert').textContent).toContain('nlbwmon could not be installed.'),
    );
    const details = screen.getByText('Technical details').closest('details')!;
    expect(details.textContent).toContain('apk add exited with status 1');
    expect(details.textContent).toContain('nlbwmon (no such package)');
    expect(screen.getByRole('button', { name: 'Try again' })).toBeTruthy();
    expect(screen.queryByText('Traffic table')).toBeNull();
  });
});
