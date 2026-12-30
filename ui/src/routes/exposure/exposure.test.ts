import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { unwrap, type Result, type TailscaleStatus } from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { backend, resetDemo } from '../../mock/backend';
import Page from './Page.svelte';

beforeEach(async () => {
  resetDemo();
  await backend.session.login('root', 'demo');
  await apply.refresh();
});

afterEach(() => {
  vi.restoreAllMocks();
  cleanup();
  document.body.innerHTML = '';
});

const failed = async (): Promise<Result<never>> => ({
  ok: false,
  error: { kind: 'unknown', message: 'no answer' },
});

describe("What's open screen", () => {
  it('lists the openings and stages a close into safe apply', async () => {
    render(Page);
    expect(await screen.findByRole('heading', { name: '1 opening is worth a look' })).toBeTruthy();
    const list = screen.getByRole('list', { name: 'Openings' });
    expect(within(list).getByText('Minecraft server')).toBeTruthy();
    expect(screen.queryByText('This list may not be complete.')).toBeNull();

    await fireEvent.click(screen.getByRole('button', { name: 'Close Minecraft server' }));
    await waitFor(async () =>
      expect(unwrap(await backend.apply.diff())).toContainEqual(
        expect.objectContaining({ option: 'enabled', value: '0', label: 'Close: Minecraft server' }),
      ),
    );
    expect(await screen.findByText(/what you closed is still open/)).toBeTruthy();
    await waitFor(() => expect(within(list).queryByText('Minecraft server')).toBeNull());
  });

  it('never says nothing is open when a source could not be read', async () => {
    const fw = unwrap(await backend.uci.get('firewall'));
    const closed = Object.fromEntries(
      Object.entries(fw).filter(([n, s]) => s['.type'] !== 'redirect' && n !== 'orbo_vpn_in'),
    );
    const get = backend.uci.get;
    vi.spyOn(backend.uci, 'get').mockImplementation(async (c) =>
      c === 'firewall' ? { ok: true, data: closed } : get(c),
    );
    vi.spyOn(backend.upnp, 'status').mockResolvedValue({
      ok: true,
      data: { installed: false, enabled: false, running: false, mappings: [] },
    });
    vi.spyOn(backend.tailscale, 'status').mockResolvedValue({
      ok: true,
      data: {
        installed: false,
        enabled: false,
        running: false,
        state: 'stopped',
      } as unknown as TailscaleStatus,
    });
    const { unmount } = render(Page);
    expect(await screen.findByRole('heading', { name: 'Nothing is open from the Internet' })).toBeTruthy();
    unmount();

    vi.spyOn(backend.upnp, 'status').mockImplementation(failed);
    render(Page);
    expect(await screen.findByRole('heading', { name: 'Not everything could be checked' })).toBeTruthy();
    expect(screen.getByText(/\(UPnP\) could not be read/)).toBeTruthy();
    expect(screen.queryByText(/Nothing is open/)).toBeNull();
  });

  it('says it is unknown when the settings cannot be read', async () => {
    vi.spyOn(backend.uci, 'get').mockImplementation(failed);
    render(Page);
    expect(await screen.findByText(/what is open from the Internet is unknown/)).toBeTruthy();
    expect(screen.queryByText(/Nothing is open/)).toBeNull();
  });
});
