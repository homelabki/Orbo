// Tailscale (#209): the screen's helpers, the mock backend and the page on it.
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { unwrap, type Feature, type TailscaleStatus } from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { features } from '$lib/states/features.svelte';
import { backend, resetDemo } from '../../mock/backend';
import { KEY_MS, LOGIN_MS, LOGOUT_MS } from '../../mock/tailscale';
import { headline, isAuthKey, mainIp, needsZone, peerSeen, spaceNote } from './model';
import Page from './Page.svelte';

beforeEach(async () => {
  resetDemo();
  await backend.session.login('root', 'demo');
  await apply.refresh();
  await features.refresh();
});

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

const MB = 1024 * 1024;
const feature = (installed_size: number): Feature => ({
  id: 'tailscale',
  installed: false,
  packages: ['tailscale'],
  installed_size,
});

describe('tailscale model', () => {
  it('says when the package will not fit, like the router (free > size + 10 %)', () => {
    expect(spaceNote(feature(24 * MB), { total: 128 * MB, used: 100 * MB, free: 20 * MB })).toEqual({
      fits: false,
      need: '24 MB',
      free: '20 MB',
      variant: 'stock',
      pkg: 'tailscale',
      threshold: '30 MB',
    });
    expect(spaceNote(feature(24 * MB), { total: 256 * MB, used: 100 * MB, free: 27 * MB }).fits).toBe(true);
    expect(spaceNote(feature(24 * MB), undefined)).toMatchObject({ fits: null, need: '24 MB' });
    expect(spaceNote(undefined, { total: 1, used: 0, free: 1 })).toMatchObject({
      fits: null,
      variant: 'stock',
    });
  });

  it('the slim build below 30 MB free (#230), sized from the estimate until the feed has it', () => {
    const small: Feature = {
      ...feature(0),
      packages: ['orbo-tailscale'],
      variant: 'small',
      min_free: 30_000_000,
    };
    delete small.installed_size;
    const n = spaceNote(small, { total: 128 * MB, used: 108 * MB, free: 20 * MB });
    expect([n.variant, n.pkg, n.fits, n.need, n.threshold]).toEqual([
      'small',
      'orbo-tailscale',
      true,
      '5.8 MB',
      '30 MB',
    ]);
    expect(spaceNote(small, { total: 128 * MB, used: 124 * MB, free: 4 * MB }).fits).toBe(false);
  });

  it('words the state and the peers', async () => {
    const s = unwrap(await backend.tailscale.status());
    expect(headline(s)).toBe('Connected to your tailnet · 2 of 3 devices online');
    expect(headline({ ...s, peers: [] })).toBe('Connected to your tailnet');
    expect(headline({ ...s, state: 'needs-login' })).toBe('Sign in to Tailscale');
    expect(headline({ ...s, running: false })).toBe('Tailscale is off');
    const now = Date.now();
    const p = s.peers[2]!;
    expect(peerSeen({ ...p, last_seen: now / 1000 - 600 }, now)).toBe('Seen 10 min ago');
    expect(peerSeen({ ...p, last_seen: now / 1000 - 5 * 3600 }, now)).toBe('Seen 5 h ago');
    expect(peerSeen({ ...p, last_seen: now / 1000 - 3 * 86400 }, now)).toBe('Seen 3 days ago');
    expect(peerSeen({ ...p, last_seen: undefined }, now)).toBe('Offline');
    expect(peerSeen(s.peers[0]!, now)).toBe('Online');
    expect(mainIp(['fd7a::1', '100.1.2.3'])).toBe('100.1.2.3');
    expect(needsZone(s, 'lan_routes')).toBe(true);
    expect(needsZone(s, 'accept_routes')).toBe(false);
    expect(needsZone({ ...s, firewall: 'orbo' } as TailscaleStatus, 'exit_node')).toBe(false);
    expect(isAuthKey(' tskey-auth-abcdef123456 ')).toBe(true);
    expect(isAuthKey('tskey-x y')).toBe(false);
  });
});

describe('tailscale mock', () => {
  it('signs out and in again: a login link, then the tailnet', async () => {
    const tsb = backend.tailscale;
    expect(unwrap(await tsb.logout()).pending).toBe('logout');
    backend.demo.fastForward(LOGOUT_MS / 1000);
    let s = unwrap(await tsb.status());
    expect([s.state, s.peers.length]).toEqual(['needs-login', 0]);
    s = unwrap(await tsb.login());
    expect([s.pending, s.auth_url]).toEqual(['login', 'https://login.tailscale.com/a/1e7d4c2b9a73']);
    backend.demo.fastForward(LOGIN_MS / 1000);
    s = unwrap(await tsb.status());
    expect([s.state, s.tailnet]).toEqual(['running', 'maple-harbor@example.com']);
    const again = await tsb.login();
    expect(!again.ok && again.error.message).toBe('already signed in');
  });

  it('auth keys, options and errors', async () => {
    const tsb = backend.tailscale;
    await tsb.logout();
    backend.demo.fastForward(LOGOUT_MS / 1000);
    const bad = await tsb.login('nope');
    expect(!bad.ok && bad.error.fields).toEqual({ auth_key: 'bad-value' });
    expect(unwrap(await tsb.login('tskey-auth-abcdef123456')).auth_url).toBeUndefined();
    backend.demo.fastForward(KEY_MS / 1000);
    expect(unwrap(await tsb.status()).state).toBe('running');

    const o = unwrap(await tsb.setOptions({ exit_node: true }));
    expect(o.options).toEqual({ exit_node: true, lan_routes: false, accept_routes: false });
    const none = await tsb.setOptions({});
    expect(!none.ok && none.error.fields).toEqual({ options: 'required' });

    unwrap(await tsb.setEnabled(false));
    const off = await tsb.setOptions({ lan_routes: true });
    expect(!off.ok && off.error.kind).toBe('conflict');
    expect(unwrap(await tsb.status()).options).toBeNull();
  });

  it('stages the firewall zone through safe apply', async () => {
    const st = unwrap(await backend.tailscale.setFirewall(true));
    expect(st.state).toBe('staged');
    const diff = unwrap(await backend.apply.diff());
    expect(diff.some((c) => c.section === 'orbo_ts' && c.label === 'Tailscale')).toBe(true);
    expect(unwrap(await backend.tailscale.status()).firewall).toBe('orbo');
  });
});

describe('tailscale page', () => {
  it('shows the tailnet, the devices and the options', async () => {
    render(Page);
    expect(await screen.findByRole('heading', { name: /Connected to your tailnet/ })).toBeTruthy();
    expect(screen.getByText('maple-harbor@example.com')).toBeTruthy();
    expect(screen.getByText('100.88.12.1')).toBeTruthy();
    expect(screen.getByText('cabin-nas')).toBeTruthy();
    expect(screen.getByText('192.168.50.0/24')).toBeTruthy();
    expect(screen.getByRole('switch', { name: /Share your home network/ })).toBeTruthy();
    expect(screen.getByRole('button', { name: 'Add the Tailscale zone' })).toBeTruthy();
  });

  it('sharing the home network also stages the firewall zone', async () => {
    render(Page);
    const share = await screen.findByRole('switch', { name: /Share your home network/ });
    await fireEvent.click(share);
    await waitFor(async () =>
      expect(unwrap(await backend.tailscale.status()).options?.lan_routes).toBe(true),
    );
    await waitFor(async () =>
      expect(unwrap(await backend.apply.diff()).some((c) => c.section === 'orbo_ts')).toBe(true),
    );
  });

  it('signed out: a sign-in button, then the login link', async () => {
    await backend.tailscale.logout();
    backend.demo.fastForward(LOGOUT_MS / 1000);
    render(Page);
    const btn = await screen.findByRole('button', { name: 'Sign in' });
    await fireEvent.click(btn);
    const link = await screen.findByRole('link', { name: /Open the sign-in page/ });
    expect(link.getAttribute('href')).toBe('https://login.tailscale.com/a/1e7d4c2b9a73');
  });

  it('not installed, little flash: says it installs the slim build', async () => {
    features.list = features.list!.map((f) =>
      f.id === 'tailscale'
        ? {
            ...f,
            installed: false,
            packages: ['orbo-tailscale'],
            variant: 'small' as const,
            installed_size: 6_200_000,
          }
        : f,
    );
    render(Page);
    expect(await screen.findByText('Orbo installs its slim build of Tailscale')).toBeTruthy();
  });

  it('not installed: says it will not fit before the install card', async () => {
    // The demo home has it: the router's feature list says it is missing (flash: 9.8 MB free).
    features.list = features.list!.map((f) => (f.id === 'tailscale' ? { ...f, installed: false } : f));
    render(Page);
    expect(await screen.findByText('Tailscale does not fit on this router')).toBeTruthy();
    expect(screen.getByText(/Tailscale needs tailscale/)).toBeTruthy();
  });
});
