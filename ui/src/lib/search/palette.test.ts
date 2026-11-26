import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, within, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { backend } from '$api';
import { search } from '$lib/shell/state.svelte';
import { clearRecent, readRecent } from './recent';
import SearchPalette from './SearchPalette.svelte';
import SearchHost from './SearchHost.svelte';

const input = () => screen.getByRole('combobox', { name: 'Search Orbo' }) as HTMLInputElement;
const activeOption = () => document.getElementById(input().getAttribute('aria-activedescendant') ?? '');

async function open(query = '') {
  search.query = query;
  search.open = true;
  render(SearchPalette);
  await waitFor(() => expect(document.activeElement).toBe(input()));
}

beforeAll(async () => {
  await backend.session.login('root', 'demo');
});
beforeEach(() => {
  clearRecent();
  location.hash = '';
});
afterEach(() => {
  search.open = false;
  cleanup();
  vi.restoreAllMocks();
});

describe('SearchPalette', () => {
  it('shows the actions when empty and grouped, highlighted results while typing', async () => {
    await open();
    expect(screen.getByRole('group', { name: 'Actions' })).toBeTruthy();
    expect(screen.getByRole('option', { name: /Reboot router/ })).toBeTruthy();

    await fireEvent.input(input(), { target: { value: 'gue' } });
    expect(screen.getByRole('group', { name: 'Settings' })).toBeTruthy();
    const guest = screen.getByRole('option', { name: /Guest Wi-Fi/ });
    expect(guest.querySelector('mark')?.textContent).toBe('Gue');
    // Dynamic entries arrive from the providers.
    await waitFor(() => expect(screen.getByRole('group', { name: 'Wi-Fi networks' })).toBeTruthy());
    const nets = screen.getByRole('group', { name: 'Wi-Fi networks' });
    expect(within(nets).getByRole('option', { name: /Orbo-Guest/ })).toBeTruthy();
    // Guest Wi-Fi actions and the Guest port role and zone come from the other screens' providers.
    await waitFor(() => expect(screen.getByRole('option', { name: /Turn guest Wi-Fi off/ })).toBeTruthy());
    expect(screen.getByRole('option', { name: /Show guest Wi-Fi QR code/ })).toBeTruthy();
  });

  it('moves with arrows, Home and End, wrapping around', async () => {
    await open('wi');
    const all = screen.getAllByRole('option');
    expect(activeOption()).toBe(all[0]);
    expect(all[0]!.getAttribute('aria-selected')).toBe('true');
    await fireEvent.keyDown(input(), { key: 'ArrowDown' });
    expect(activeOption()).toBe(all[1]);
    await fireEvent.keyDown(input(), { key: 'ArrowUp' });
    await fireEvent.keyDown(input(), { key: 'ArrowUp' });
    expect(activeOption()).toBe(screen.getAllByRole('option').at(-1));
    await fireEvent.keyDown(input(), { key: 'Home' });
    expect(activeOption()).toBe(screen.getAllByRole('option')[0]);
    await fireEvent.keyDown(input(), { key: 'End' });
    expect(activeOption()).toBe(screen.getAllByRole('option').at(-1));
  });

  it('Enter on a setting navigates with the field to highlight and remembers the search', async () => {
    await open('wifi pass');
    expect(activeOption()?.textContent).toContain('Wi-Fi password');
    await fireEvent.keyDown(input(), { key: 'Enter' });
    expect(search.open).toBe(false);
    expect(location.hash).toBe('#/wifi?edit=lan');
    expect(readRecent()).toEqual(['wifi pass']);
  });

  it('asks before running an action that changes the router', async () => {
    const reboot = vi.spyOn(backend.system, 'reboot');
    await open('reboot');
    await fireEvent.keyDown(input(), { key: 'Enter' });
    expect(search.open).toBe(false);
    expect(reboot).not.toHaveBeenCalled();
    const dialog = await screen.findByRole('dialog', { name: 'Reboot the router?' });
    await fireEvent.click(screen.getByRole('button', { name: 'Reboot now' }));
    await waitFor(() => expect(reboot).toHaveBeenCalledOnce());
    await waitFor(() => expect(dialog.isConnected).toBe(false));
  });

  it('cancelling the confirmation does nothing', async () => {
    const reboot = vi.spyOn(backend.system, 'reboot');
    await open('reboot');
    await fireEvent.keyDown(input(), { key: 'Enter' });
    await fireEvent.click(await screen.findByRole('button', { name: 'Cancel' }));
    expect(reboot).not.toHaveBeenCalled();
  });

  it('says when nothing matches', async () => {
    await open('zzqxv');
    await waitFor(() => expect(screen.getByRole('heading', { name: 'No results for “zzqxv”' })).toBeTruthy());
    expect(input().getAttribute('aria-expanded')).toBe('false');
  });

  it('Esc closes', async () => {
    await open();
    await fireEvent.keyDown(input(), { key: 'Escape' });
    expect(search.open).toBe(false);
  });
});

describe('SearchHost shortcuts', () => {
  it('Ctrl K toggles search, "/" opens it unless typing', async () => {
    render(SearchHost);
    await fireEvent.keyDown(window, { key: 'k', ctrlKey: true });
    expect(search.open).toBe(true);
    await fireEvent.keyDown(window, { key: 'K', metaKey: true });
    expect(search.open).toBe(false);

    const field = document.createElement('input');
    document.body.append(field);
    await fireEvent.keyDown(field, { key: '/' });
    expect(search.open).toBe(false);
    field.remove();
    await fireEvent.keyDown(document.body, { key: '/' });
    expect(search.open).toBe(true);
    // The palette chunk loads on first open.
    await waitFor(() => expect(screen.getByRole('combobox', { name: 'Search Orbo' })).toBeTruthy());
  });
});
