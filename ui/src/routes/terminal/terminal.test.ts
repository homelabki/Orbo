// Terminal (#202): the URL the page embeds, the errors it explains, the demo's orbo.terminal, and the
// screen: install card without ttyd, open on mount, iframe on a router, Close / Reconnect, close on leave.
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { err, ok, unwrap, type Backend, type TerminalSession } from '$api';
import { createFeatureStore, features } from '$lib/states/features.svelte';
import { backend, INSTALL_MS, resetDemo } from '../../mock/backend';
import { openError, terminalUrl } from './model';
import Terminal from './Terminal.svelte';

const S: TerminalSession = {
  port: 8890,
  path: '/0123456789abcdef0011223344556677/',
  tls: false,
  address: '192.168.1.1',
  expires: 1795350060,
  idle_timeout: 1800,
};

describe('terminalUrl', () => {
  it('uses the host the page was opened with, the port and the secret path', () => {
    expect(terminalUrl(S, { hostname: 'orbo.lan' })).toBe(
      'http://orbo.lan:8890/0123456789abcdef0011223344556677/',
    );
    expect(terminalUrl({ ...S, tls: true }, { hostname: '192.168.1.1' })).toBe(
      'https://192.168.1.1:8890/0123456789abcdef0011223344556677/',
    );
  });
  it('falls back to the LAN address for an IPv6 literal or no host', () => {
    expect(terminalUrl(S, { hostname: '[fd00::1]' })).toBe(
      'http://192.168.1.1:8890/0123456789abcdef0011223344556677/',
    );
    expect(terminalUrl(S, { hostname: '' })).toMatch(/^http:\/\/192\.168\.1\.1:8890\//);
  });
});

describe('openError', () => {
  it('explains the documented failures, generic text otherwise', () => {
    expect(openError({ kind: 'not-found', message: '', fields: { interface: 'not-found' } })).toMatch(
      /no IPv4 address/,
    );
    expect(openError({ kind: 'not-found', message: '', fields: { tls: 'not-found' } })).toMatch(
      /certificate/,
    );
    expect(openError({ kind: 'conflict', message: '', fields: { port: 'exists' } })).toMatch(/port 8890/);
    expect(openError({ kind: 'unknown', message: 'ttyd did not start' })).toBeNull();
  });
});

describe('demo orbo.terminal', () => {
  beforeEach(async () => {
    resetDemo();
    unwrap(await backend.session.login('root', 'demo'));
  });

  it('is not-found until ttyd is installed, then opens and closes', async () => {
    const r = await backend.terminal.open({ tls: false });
    expect(r.ok ? null : r.error.fields).toEqual({ package: 'not-found' });

    vi.useFakeTimers({ toFake: ['Date', 'setTimeout'] });
    try {
      const job = unwrap(await backend.features.install('terminal'));
      vi.advanceTimersByTime(INSTALL_MS + 10);
      expect(unwrap(await backend.features.job(job.id)).state).toBe('done');
    } finally {
      vi.useRealTimers();
    }

    const s = unwrap(await backend.terminal.open({ tls: true }));
    expect(s).toMatchObject({ port: 8890, tls: true, address: '192.168.1.1', idle_timeout: 1800 });
    expect(s.path).toMatch(/^\/[0-9a-f]{32}\/$/);
    expect(unwrap(await backend.terminal.close())).toEqual({ closed: true });
    expect(unwrap(await backend.terminal.close())).toEqual({ closed: false });
  });
});

describe('terminal page', () => {
  it('shows the root-shell warning and the ttyd install card in the demo', async () => {
    resetDemo();
    unwrap(await backend.session.login('root', 'demo'));
    await features.refresh();
    const { default: Page } = await import('./Page.svelte');
    render(Page);
    expect(screen.getByText('This is a root shell on the router')).toBeTruthy();
    expect(await screen.findByRole('button', { name: /Install orbo-ttyd/ })).toBeTruthy();
  });
});

// #310: OpenWrt's ttyd installed: the router lists the feature as `stock` with Orbo's build to add.
const STOCK = {
  id: 'terminal' as const,
  installed: true,
  packages: ['ttyd'],
  variant: 'stock' as const,
  own: { packages: ['orbo-ttyd'], installed_size: 1_100_000 },
};

describe("terminal page with OpenWrt's ttyd (#310)", () => {
  it("offers orbo-ttyd first where OpenWrt's ttyd cannot run, without opening", async () => {
    resetDemo();
    unwrap(await backend.session.login('root', 'demo'));
    const open = vi.spyOn(backend.terminal, 'open');
    features.list = [{ ...STOCK, stock_broken: true }];
    const { default: Page } = await import('./Page.svelte');
    render(Page);
    expect(await screen.findByText("OpenWrt's ttyd does not run on this router")).toBeTruthy();
    expect(screen.getByRole('button', { name: /Install orbo-ttyd \(1\.0 MB\)/ })).toBeTruthy();
    expect(screen.queryByRole('heading', { name: 'Router terminal' })).toBeNull();
    expect(open).not.toHaveBeenCalled();
    open.mockRestore();
  });

  it('says when orbo-ttyd is not in the feeds', async () => {
    features.list = [{ ...STOCK, stock_broken: true, own: { packages: ['orbo-ttyd'], available: false } }];
    const { default: Page } = await import('./Page.svelte');
    render(Page);
    expect(await screen.findByText("orbo-ttyd is not in the router's package feeds")).toBeTruthy();
    expect(screen.queryByRole('button', { name: /Install orbo-ttyd/ })).toBeNull();
  });
});

function fakeApi(open: Backend['terminal']['open']) {
  const close = vi.fn(async () => ok({ closed: true }));
  const api = { kind: 'router' as const, terminal: { open: vi.fn(open), close } };
  return { api, close };
}

describe('Terminal', () => {
  it('opens on mount with tls from the page, embeds ttyd, closes on Close and on leave', async () => {
    const { api, close } = fakeApi(async (o) => ok({ ...S, tls: o.tls }));
    const view = render(Terminal, { api, loc: { hostname: '192.168.1.1', protocol: 'https:' } });
    const frame = (await screen.findByTitle('Root shell on the router')) as HTMLIFrameElement;
    expect(api.terminal.open).toHaveBeenCalledWith({ tls: true, host: '192.168.1.1' });
    expect(frame.getAttribute('src')).toBe('https://192.168.1.1:8890/0123456789abcdef0011223344556677/');
    expect(frame.getAttribute('referrerpolicy')).toBe('no-referrer');
    expect(screen.getByText(/accept the router's certificate for port 8890/)).toBeTruthy();

    await fireEvent.click(screen.getByRole('button', { name: 'Close' }));
    expect(close).toHaveBeenCalledTimes(1);
    expect(await screen.findByText('The terminal is closed')).toBeTruthy();
    expect(screen.queryByTitle('Root shell on the router')).toBeNull();

    await fireEvent.click(screen.getByRole('button', { name: 'Open the terminal' }));
    expect(await screen.findByTitle('Root shell on the router')).toBeTruthy();
    expect(api.terminal.open).toHaveBeenCalledTimes(2);

    view.unmount();
    expect(close).toHaveBeenCalledTimes(2);
  });

  it('Reconnect starts a fresh session', async () => {
    let n = 0;
    const { api } = fakeApi(async () => ok({ ...S, path: `/${String(++n).repeat(32)}/` }));
    render(Terminal, { api, loc: { hostname: 'orbo.lan', protocol: 'http:' } });
    await waitFor(() =>
      expect(screen.getByTitle('Root shell on the router').getAttribute('src')).toContain('/1111'),
    );
    expect(screen.queryByText(/accept the router's certificate/)).toBeNull();
    await fireEvent.click(screen.getByRole('button', { name: 'Reconnect' }));
    await waitFor(() =>
      expect(screen.getByTitle('Root shell on the router').getAttribute('src')).toBe(
        `http://orbo.lan:8890/${'2'.repeat(32)}/`,
      ),
    );
  });

  it('explains a LAN without IPv4 and retries', async () => {
    const { api } = fakeApi(async () =>
      err('not-found', 'the LAN has no IPv4 address', { fields: { interface: 'not-found' } }),
    );
    render(Terminal, { api, loc: { hostname: 'orbo.lan', protocol: 'http:' } });
    expect(await screen.findByText('Could not start the terminal')).toBeTruthy();
    expect(screen.getByText(/no IPv4 address/)).toBeTruthy();
    await fireEvent.click(screen.getByRole('button', { name: 'Try again' }));
    expect(api.terminal.open).toHaveBeenCalledTimes(2);
  });

  it("#310: OpenWrt's ttyd failed: offers orbo-ttyd, and opens again once it is installed", async () => {
    let n = 0;
    const { api } = fakeApi(async () =>
      ++n === 1
        ? err('unknown', "ttyd did not start: lws_context_destroy: initiated (OpenWrt's ttyd)", {
            fields: { ttyd: 'stock' },
          })
        : ok(S),
    );
    const store = createFeatureStore(
      { features: { list: async () => ok([STOCK]), install: vi.fn(), job: vi.fn() } } as never,
      { connection: null },
    );
    store.list = [STOCK];
    render(Terminal, { api, store, loc: { hostname: '192.168.178.40', protocol: 'http:' } });
    expect(await screen.findByText("Try Orbo's build of ttyd")).toBeTruthy();
    expect(screen.getByRole('button', { name: /Install orbo-ttyd/ })).toBeTruthy();
    expect(api.terminal.open).toHaveBeenCalledWith({ tls: false, host: '192.168.178.40' });

    // The install finished: the list now says orbo-ttyd (no more offer), and the terminal opens on it.
    store.list = [{ id: 'terminal', installed: true, packages: ['orbo-ttyd'], variant: 'small' }];
    expect(await screen.findByTitle('Root shell on the router')).toBeTruthy();
    expect(api.terminal.open).toHaveBeenCalledTimes(2);
    expect(screen.queryByText("Try Orbo's build of ttyd")).toBeNull();
  });

  it('no orbo-ttyd offer when the router has no stock ttyd to replace', async () => {
    const { api } = fakeApi(async () => err('unknown', 'ttyd did not start'));
    const store = createFeatureStore({ features: { list: async () => ok([]) } } as never, {
      connection: null,
    });
    store.list = [{ id: 'terminal', installed: true, packages: ['orbo-ttyd'], variant: 'small' }];
    render(Terminal, { api, store, loc: { hostname: 'orbo.lan', protocol: 'http:' } });
    expect(await screen.findByText(/Orbo could not/)).toBeTruthy();
    expect(screen.queryByRole('button', { name: /Install orbo-ttyd/ })).toBeNull();
  });

  it('the demo shows what would open instead of an iframe', async () => {
    const { api } = fakeApi(async () => ok(S));
    render(Terminal, { api, live: false, loc: { hostname: 'demo', protocol: 'https:' } });
    expect(await screen.findByRole('img', { name: 'Demo: no router behind this page' })).toBeTruthy();
    expect(screen.queryByTitle('Root shell on the router')).toBeNull();
    expect(screen.queryByRole('button', { name: 'Open in a new tab' })).toBeNull();
  });
});

describe('CSP and the router keep the same terminal port', () => {
  const root = resolve(dirname(fileURLToPath(import.meta.url)), '../../../..');
  const read = (p: string) => readFileSync(resolve(root, p), 'utf8');

  it("frame-src allows exactly ttyd's port (router/lib/orbo/terminal.uc PORT), over http and https", () => {
    const port = /^const PORT = (\d+);$/m.exec(read('router/lib/orbo/terminal.uc'))?.[1];
    expect(port).toBe('8890');
    const csp =
      /http-equiv="Content-Security-Policy"\s+content="([^"]+)"/.exec(read('ui/index.html'))?.[1] ?? '';
    const frameSrc = csp
      .split(';')
      .map((d) => d.trim())
      .find((d) => d.startsWith('frame-src '));
    expect(frameSrc).toBe(`frame-src http://*:${port} https://*:${port}`);
    expect(openError({ kind: 'conflict', message: '', fields: { port: 'exists' } })).toContain(
      `port ${port}`,
    );
  });
});
