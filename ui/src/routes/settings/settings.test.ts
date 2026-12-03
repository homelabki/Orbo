// Settings (#64): ops for safe apply (hostname/time zone, Force HTTPS on Orbo's instance only), the
// sign-out preference, the admin mock, the page staging Force HTTPS, and its quick toggles reaching the
// dashboard (#204).
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { ok, unwrap } from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { quick } from '$lib/dashboard/quick.svelte';
import { resetLuci } from '$lib/luci-status.svelte';
import { loginTimeout, setSignOutAfter } from '$lib/signout';
import { backend, resetDemo } from '../../mock/backend';
import { hostnameError, httpsOps, routerOps } from './model';

const cfg = {
  system: { cfg01: { '.type': 'system', '.name': 'cfg01', hostname: 'orbo-home', zonename: 'Europe/Paris' } },
  orbo: { main: { '.type': 'orbo', '.name': 'main' } },
} as never;

describe('settings model', () => {
  it('stages only what changed on the system section', () => {
    expect(routerOps(cfg, 'orbo-home', 'Europe/Paris', 'CET')).toEqual([]);
    expect(routerOps(cfg, 'gateway', 'UTC', 'UTC0')).toEqual([
      {
        op: 'set',
        config: 'system',
        section: 'cfg01',
        values: { hostname: 'gateway', zonename: 'UTC', timezone: 'UTC0' },
      },
    ]);
    expect(hostnameError('bad name')).toBe('bad-value');
    expect(hostnameError('')).toBe('required');
  });

  it('Force HTTPS is orbo.main.force_https only, never uhttpd', () => {
    expect(httpsOps(true)).toEqual([
      { op: 'set', config: 'orbo', section: 'main', values: { force_https: '1' } },
    ]);
  });

  it('sign out after', () => {
    localStorage.clear();
    expect([loginTimeout(false), loginTimeout(true)]).toEqual([1800, 43200]);
    setSignOutAfter(3600);
    expect([loginTimeout(false), loginTimeout(true)]).toEqual([3600, 43200]);
    setSignOutAfter(604800);
    expect(loginTimeout(true)).toBe(604800);
    localStorage.clear();
  });
});

describe('admin (mock)', () => {
  beforeEach(async () => {
    resetDemo();
    await backend.session.login('root', 'demo');
  });

  it('changes the password and refuses key-only without a key', async () => {
    expect(unwrap(await backend.admin.status()).password_set).toBe(true);
    const short = await backend.admin.setPassword('short');
    expect(!short.ok && short.error.fields).toEqual({ password: 'too-short' });
    expect(
      unwrap(await backend.admin.setPassword('copper-lantern-river-42')).password_changed,
    ).toBeGreaterThan(0);
    const ssh = await backend.admin.setSsh(true);
    expect(!ssh.ok && ssh.error.fields).toEqual({ key_only: 'no-key' });
  });
});

describe('Settings page', () => {
  beforeEach(async () => {
    resetDemo();
    localStorage.clear();
    quick.forget();
    resetLuci();
    await backend.session.login('root', 'demo');
    await apply.refresh();
  });
  afterEach(() => {
    cleanup();
    document.body.innerHTML = '';
    vi.restoreAllMocks();
  });

  // luci (#201)
  it('shows LuCI with the port of uhttpd.main when it is installed', async () => {
    const { default: Page } = await import('./Page.svelte');
    const real = unwrap(await backend.maintenance.status());
    vi.spyOn(backend.maintenance, 'status').mockResolvedValue(
      ok({ ...real, luci: { installed: true, http_port: 8080, https_port: null } }),
    );
    render(Page);
    expect(await screen.findByText(/Also installed, on port 8080\./)).toBeTruthy();
    expect(screen.getByRole('link', { name: /Open LuCI/ })).toBeTruthy();
  });

  it('hides LuCI when only uhttpd is there, without LuCI', async () => {
    const { default: Page } = await import('./Page.svelte');
    const real = unwrap(await backend.maintenance.status());
    const spy = vi
      .spyOn(backend.maintenance, 'status')
      .mockResolvedValue(ok({ ...real, luci: { installed: false, http_port: null, https_port: null } }));
    render(Page);
    await screen.findByRole('switch', { name: /Force HTTPS/ });
    await waitFor(() => expect(spy).toHaveBeenCalled());
    await Promise.resolve();
    expect(screen.queryByText(/Also installed/)).toBeNull();
    expect(screen.queryByText('LuCI')).toBeNull();
  });
  // /luci (#201)

  it('stages Force HTTPS through safe apply', async () => {
    const { default: Page } = await import('./Page.svelte');
    render(Page);
    const sw = await screen.findByRole('switch', { name: /Force HTTPS/ });
    await fireEvent.click(sw);
    await waitFor(async () => {
      const d = unwrap(await backend.apply.diff());
      expect(d.some((c) => c.config === 'orbo' && c.option === 'force_https' && c.value === '1')).toBe(true);
      expect(d.some((c) => c.config === 'uhttpd')).toBe(false);
    });
  });

  it('quick toggles are saved on the router, not staged, and the dashboard shows them (#204)', async () => {
    const { default: Page } = await import('./Page.svelte');
    const { default: Dashboard } = await import('../dashboard/Page.svelte');
    render(Page);
    const box = await screen.findByRole('checkbox', { name: 'VPN server' });
    await waitFor(() => expect((box as HTMLInputElement).disabled).toBe(false));
    await fireEvent.click(box);
    await waitFor(async () =>
      expect(unwrap(await backend.uci.get('orbo')).main?.quick).toEqual([
        'guest-wifi',
        'pause:kids',
        'adblock',
      ]),
    );
    expect(unwrap(await backend.apply.diff())).toEqual([]);
    cleanup();

    quick.forget(); // another browser: reads the router
    render(Dashboard);
    expect(await screen.findByRole('switch', { name: 'Ad blocking' })).toBeTruthy();
    expect(screen.queryByRole('switch', { name: 'VPN server' })).toBeNull();
    await fireEvent.click(screen.getByRole('button', { name: 'Customize' }));
    const dialog = screen.getByRole('dialog', { name: 'Quick toggles' });
    expect((within(dialog).getByRole('checkbox', { name: 'VPN server' }) as HTMLInputElement).checked).toBe(
      false,
    );
    expect((within(dialog).getByRole('checkbox', { name: 'Ad blocking' }) as HTMLInputElement).checked).toBe(
      true,
    );
  });
});
