// Known malicious addresses (#364): the card in every state.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import type { BanipStatus } from '$api';
import { features } from '$lib/states/features.svelte';
import { backend, resetDemo } from '../../mock/backend';
import BanipCard from './BanipCard.svelte';

const list = (id: string, over: Partial<BanipStatus['lists'][0]> = {}) => ({
  id,
  known: true,
  selected: false,
  recommended: id === 'spamhaus' || id === 'dshield',
  loaded: false,
  memory: 2,
  inbound: 0,
  outbound: 0,
  ...over,
});
const base: BanipStatus = {
  installed: true,
  enabled: false,
  state: 'off',
  custom: false,
  lists: [list('spamhaus'), list('dshield'), list('hagezi', { memory: 38 })],
  allow: [],
  automatic: [],
  blocked: 0,
  memory: { total: 485, available: 70, base: 64 },
};
const on: BanipStatus = { ...base, enabled: true, automatic: ['10.0.0.0/8', '192.168.0.0/16'] };
const give = (s: BanipStatus) => vi.spyOn(backend.banip, 'status').mockResolvedValue({ ok: true, data: s });

beforeEach(async () => {
  resetDemo();
  await backend.session.login('root', 'demo');
  await features.ensure();
});

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  document.body.innerHTML = '';
});

describe('BanipCard', () => {
  it('not installed: the install card', async () => {
    render(BanipCard);
    expect(await screen.findByRole('button', { name: /Install/ })).toBeTruthy();
    expect(screen.getByText(/public lists report/)).toBeTruthy();
  });

  it('status cannot be read: an error with Try again', async () => {
    const spy = vi
      .spyOn(backend.banip, 'status')
      .mockResolvedValue({ ok: false, error: { kind: 'unknown', message: 'x' } });
    render(BanipCard);
    const retry = await screen.findByRole('button', { name: 'Retry' });
    spy.mockResolvedValue({ ok: true, data: base });
    await fireEvent.click(retry);
    expect(await screen.findByRole('switch', { name: /Block known malicious/ })).toBeTruthy();
  });

  it('off: the recommended lists are ticked, and turning on sends them', async () => {
    give(base);
    const set = vi.spyOn(backend.banip, 'setEnabled').mockResolvedValue({ ok: true, data: on });
    render(BanipCard);
    const sw = await screen.findByRole('switch', { name: /Block known malicious/ });
    expect((sw as HTMLInputElement).checked).toBe(false);
    expect(screen.queryByRole('button', { name: 'Save lists' })).toBeNull();
    await fireEvent.click(sw);
    expect(set).toHaveBeenCalledWith(true, ['spamhaus', 'dshield']);
  });

  it('too little memory: says how much is needed, and the switch goes back', async () => {
    give(base);
    vi.spyOn(backend.banip, 'setEnabled').mockResolvedValue({
      ok: false,
      error: { kind: 'invalid', message: 'x', fields: { memory: 'too-low' } },
    });
    render(BanipCard);
    await fireEvent.click(await screen.findByRole('checkbox', { name: /HaGeZi/ }));
    const sw = screen.getByRole('switch', { name: /Block known malicious/ }) as HTMLInputElement;
    await fireEvent.click(sw);
    const alert = await screen.findByRole('alert');
    expect(alert.textContent).toContain('Not enough free memory');
    expect(alert.textContent).toContain('Needs 106 MB of free memory. The router has 70 MB.');
    expect(sw.checked).toBe(false);
  });

  it('loading, then active with counters and a list that is missing', async () => {
    const spy = give({ ...on, state: 'loading' });
    render(BanipCard);
    expect(await screen.findByText(/Loading the lists/)).toBeTruthy();
    spy.mockResolvedValue({
      ok: true,
      data: {
        ...on,
        state: 'active',
        lists: [
          list('spamhaus', { selected: true, loaded: true, inbound: 40, outbound: 2 }),
          list('dshield', { selected: true }),
        ],
        blocked: 42,
        entries: 1861,
        loaded_at: 1_798_000_000,
      },
    });
    expect(await screen.findByText('42 blocked', {}, { timeout: 4000 })).toBeTruthy();
    expect(screen.getByText(/Could not be downloaded, or empty: DShield\./)).toBeTruthy();
    expect(screen.getByText(/^1\D861$/)).toBeTruthy();
  });

  it('error: why nothing is blocked, and Try again', async () => {
    give({ ...on, state: 'error', reason: 'no-list', lists: [list('spamhaus', { selected: true })] });
    const set = vi.spyOn(backend.banip, 'setEnabled').mockResolvedValue({ ok: true, data: on });
    render(BanipCard);
    expect((await screen.findByRole('alert')).textContent).toContain('None of the lists could be downloaded');
    await fireEvent.click(screen.getByRole('button', { name: /Try again/ }));
    expect(set).toHaveBeenCalledWith(true);
  });

  it('lists are saved together; LuCI lists keep their description', async () => {
    give({
      ...on,
      state: 'active',
      custom: true,
      lists: [
        list('spamhaus', { selected: true, loaded: true }),
        list('dshield'),
        list('tor', { known: false, selected: true, loaded: true, description: 'tor exit nodes' }),
      ],
    });
    const set = vi.spyOn(backend.banip, 'setLists').mockResolvedValue({ ok: true, data: on });
    render(BanipCard);
    expect(await screen.findByText('tor exit nodes')).toBeTruthy();
    expect(screen.getByText(/banIP was set up in LuCI/)).toBeTruthy();
    await fireEvent.click(screen.getByRole('checkbox', { name: /DShield/ }));
    await fireEvent.click(screen.getByRole('button', { name: 'Save lists' }));
    expect(set).toHaveBeenCalledWith(['spamhaus', 'tor', 'dshield']);
  });

  it('allow list: a bad address is explained on the field; add and remove', async () => {
    give({ ...on, state: 'active', allow: [{ address: '203.0.113.9', kind: 'ip', name: 'Work' }] });
    const add = vi.spyOn(backend.banip, 'addAllow').mockResolvedValue({
      ok: false,
      error: { kind: 'invalid', message: 'x', fields: { address: 'too-wide' } },
    });
    const remove = vi.spyOn(backend.banip, 'removeAllow').mockResolvedValue({ ok: true, data: on });
    render(BanipCard);
    const field = await screen.findByLabelText('Address or network');
    await fireEvent.input(field, { target: { value: '0.0.0.0/0' } });
    await fireEvent.click(screen.getByRole('button', { name: 'Allow' }));
    expect(await screen.findByText(/This network is too large/)).toBeTruthy();
    expect(add).toHaveBeenCalledWith('0.0.0.0/0', '');
    await fireEvent.click(screen.getByRole('button', { name: 'Remove 203.0.113.9' }));
    await waitFor(() => expect(remove).toHaveBeenCalledWith('203.0.113.9'));
  });
});
