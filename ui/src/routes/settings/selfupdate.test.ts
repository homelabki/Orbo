// self-update (#225): the check and update flow of Settings › About against the mock
// `orbo.packages` (self, update, upgrade orbo), a job that cannot be read while rpcd reloads, the
// wait for the new version, the component, and the demo's key fingerprint against keys/orbo.pem.
import { createHash, createPublicKey } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { err, unwrap, type PackageJob } from '$api';
import { VERSION } from '$lib/version';
import { backend, createMockBackend, resetDemo, type MockBackend } from '../../mock/backend';
import { manualClock, type ManualClock } from '../../mock/clock';
import { ORBO_KEY_FINGERPRINT, orboVersions } from '../../mock/packages';
import {
  checkForUpdate,
  followJob,
  plainVersion,
  releaseUrl,
  shortFingerprint,
  waitForVersion,
  type Timing,
} from './selfupdate';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../../../..');

/** Polls advance the mock clock instead of waiting. */
const fast = (clock: { advance(ms: number): void; now(): number }, timeout = 60_000): Timing => ({
  interval: 1500,
  timeout,
  sleep: (ms) => Promise.resolve(clock.advance(ms)),
  now: () => clock.now(),
});

describe('self-update helpers', () => {
  it('versions, release notes link, short fingerprint', () => {
    expect(plainVersion('1.0.2-r1')).toBe('1.0.2');
    expect(plainVersion('1.0.2')).toBe('1.0.2');
    expect(releaseUrl('1.0.2-r1')).toBe('https://github.com/homelabki/Orbo/releases/tag/v1.0.2');
    expect(shortFingerprint(ORBO_KEY_FINGERPRINT)).toBe('f876b083…5710');
    expect(orboVersions('1.0.1')).toEqual({ installed: '1.0.1-r1', next: '1.0.2-r1' });
  });

  it('the fingerprint shown is the one of keys/orbo.pem (the key the package installs)', () => {
    const der = createPublicKey(readFileSync(resolve(root, 'keys/orbo.pem'), 'utf8')).export({
      type: 'spki',
      format: 'der',
    });
    expect(createHash('sha256').update(der).digest('hex')).toBe(ORBO_KEY_FINGERPRINT);
  });

  it('the package installs the feed of docs/install.md', () => {
    const list = readFileSync(resolve(root, 'router/apk/orbo.list'), 'utf8');
    const lines = list.split('\n').filter((l) => l && !l.startsWith('#'));
    expect(lines).toEqual(['https://homelabki.github.io/Orbo/feed/packages.adb']);
    expect(readFileSync(resolve(root, 'docs/install.md'), 'utf8')).toContain(lines[0]);
    const mk = readFileSync(resolve(root, 'package/orbo/Makefile'), 'utf8');
    expect(mk).toContain('/etc/apk/keys/orbo.pem\n/etc/apk/repositories.d/orbo.list\n');
    expect(mk).toContain(`orbo_feed=${lines[0]}`);
  });
});

describe('self-update flow (mock orbo.packages)', () => {
  let clock: ManualClock;
  let b: MockBackend;
  beforeEach(async () => {
    clock = manualClock();
    b = createMockBackend({ clock });
    unwrap(await b.session.login('root', 'x'));
  });

  it('self: this build, the next release in the feed, the key', async () => {
    const s = unwrap(await b.packages.self());
    const v = orboVersions();
    expect(s).toMatchObject({ installed: v.installed, available: v.next, feed: true, key: true });
    expect(s.fingerprint).toBe(ORBO_KEY_FINGERPRINT);
  });

  it('check for updates runs apk update, then reads self', async () => {
    const jobs: PackageJob[] = [];
    const res = await checkForUpdate(b, (j) => jobs.push(j), fast(clock));
    if (!res.ok) throw new Error('check failed');
    const r = res.data;
    expect(r.available).toBe(orboVersions().next);
    expect(jobs[0]?.action).toBe('update');
    expect(jobs.at(-1)?.state).toBe('done');
    expect(r.lists_at).toBe(Math.floor(clock.now() / 1000));
  });

  it('a busy router refuses the check', async () => {
    unwrap(await b.packages.add(['nano']));
    const r = await checkForUpdate(b, () => {}, fast(clock));
    expect(!r.ok && 'error' in r && r.error.kind).toBe('conflict');
  });

  it('update: upgrade orbo as a job, through failed calls, until the new version answers', async () => {
    const before = unwrap(await b.packages.self());
    const start = unwrap(await b.packages.upgrade(['orbo']));
    expect([start.action, start.packages]).toEqual(['upgrade', ['orbo']]);
    // rpcd reloads: the first job polls fail.
    const real = b.packages.job.bind(b.packages);
    let n = 0;
    const api = {
      packages: {
        ...b.packages,
        job: (id: string) => (n++ < 2 ? Promise.resolve(err('network', 'down')) : real(id)),
      },
    };
    const end = await followJob(api, start, () => {}, fast(clock));
    expect(end?.state).toBe('done');
    expect(n).toBeGreaterThan(2);
    expect(await waitForVersion(b, before.installed, before.available!, fast(clock))).toBe(true);
    const after = unwrap(await b.packages.self());
    expect([after.installed, after.available]).toEqual([before.available, undefined]);
    const listed = unwrap(await b.packages.list({ query: 'orbo' })).packages.find((p) => p.name === 'orbo');
    expect(listed?.version).toBe(before.available);
  });

  it('gives up waiting when the version never changes', async () => {
    const s = unwrap(await b.packages.self());
    expect(await waitForVersion(b, s.installed, s.available!, fast(clock, 10_000))).toBe(false);
  });
});

describe('Settings › About: Orbo updates', () => {
  beforeEach(async () => {
    resetDemo();
    await backend.session.login('root', 'demo');
  });
  afterEach(() => {
    cleanup();
    document.body.innerHTML = '';
    vi.restoreAllMocks();
  });

  const timing = (): Timing => ({
    interval: 1500,
    timeout: 60_000,
    sleep: (ms) => Promise.resolve(backend.demo.fastForward(ms / 1000)),
    now: () => backend.demo.now(),
  });

  it('shows the version, the release notes and the key; updates, then reloads', async () => {
    const { default: OrboUpdate } = await import('./OrboUpdate.svelte');
    const reload = vi.fn();
    const v = orboVersions();
    render(OrboUpdate, { timing: timing(), reload });
    expect(await screen.findByText(`Orbo ${plainVersion(v.next)} is available`)).toBeTruthy();
    expect(screen.getByText(`Orbo ${VERSION}`)).toBeTruthy();
    expect(screen.getByRole('link', { name: /Release notes/ }).getAttribute('href')).toBe(releaseUrl(v.next));
    expect(screen.getByText('f876b083…5710').getAttribute('title')).toBe(ORBO_KEY_FINGERPRINT);
    await fireEvent.click(screen.getByRole('button', { name: 'Update Orbo' }));
    const dialog = await screen.findByRole('dialog');
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Update Orbo' }));
    await waitFor(() => expect(reload).toHaveBeenCalledOnce());
    expect(unwrap(await backend.packages.self()).installed).toBe(v.next);
  });

  it('says why an update was refused', async () => {
    const { default: OrboUpdate } = await import('./OrboUpdate.svelte');
    vi.spyOn(backend.packages, 'upgrade').mockResolvedValue(
      err('invalid', 'Not enough free flash', { fields: { packages: 'no-space' } }),
    );
    render(OrboUpdate, { timing: timing(), reload: vi.fn() });
    await fireEvent.click(await screen.findByRole('button', { name: 'Update Orbo' }));
    const dialog = await screen.findByRole('dialog');
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Update Orbo' }));
    expect(await screen.findByText(/not enough free storage/i)).toBeTruthy();
  });

  it('check for updates when up to date', async () => {
    const { default: OrboUpdate } = await import('./OrboUpdate.svelte');
    const real = unwrap(await backend.packages.self());
    const { available: _drop, ...current } = real;
    void _drop;
    vi.spyOn(backend.packages, 'self').mockResolvedValue({ ok: true, data: current });
    render(OrboUpdate, { timing: timing(), reload: vi.fn() });
    await fireEvent.click(await screen.findByRole('button', { name: 'Check for updates' }));
    expect(await screen.findByText(/Up to date · lists checked/)).toBeTruthy();
  });
});
