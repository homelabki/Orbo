import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { unwrap } from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { backend, resetDemo } from '../../mock/backend';
import Page from './Page.svelte';

beforeEach(async () => {
  resetDemo();
  await backend.session.login('root', 'demo');
  await apply.refresh();
});

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

const staged = async () => unwrap(await backend.apply.diff());

describe('Firewall screen', () => {
  it('shows the zones, the reachability, the matrix, the policies and the rules', async () => {
    render(Page);
    expect(await screen.findByRole('heading', { name: /Your network is protected\./ })).toBeTruthy();
    const tiles = screen.getByRole('list', { name: 'Zones' });
    expect(
      within(tiles)
        .getAllByRole('listitem')
        .map((li) => li.querySelector('strong')?.textContent),
    ).toEqual(['Internet', 'Home', 'Guest', 'Smart home', 'VPN', 'VPN client']);
    expect(within(tiles).getByText(/192\.168\.40\.0\/24/)).toBeTruthy();
    expect(screen.getByText('Guest → Home: blocked.')).toBeTruthy();
    expect(screen.getByText('Only your 2 port forwards get in.')).toBeTruthy();

    const table = screen.getByRole('table', { name: /Traffic allowed from each zone/ });
    const guest = within(table).getByRole('row', { name: /^Guest/ });
    expect(
      within(guest)
        .getAllByRole('cell')
        .map((c) => c.textContent?.replace('—', '').trim()),
    ).toEqual(['Allowed', 'Blocked', 'Blocked', 'Same zone', 'Blocked', 'Blocked']);
    expect(within(table).getByText('Forwards only')).toBeTruthy();

    const rules = screen.getByRole('list', { name: 'Traffic rules' });
    expect(within(rules).getByText('Kids school nights')).toBeTruthy();
    expect(screen.getByRole('link', { name: /Edit in LuCI/ }).getAttribute('target')).toBe('_blank');
  });

  it('stages a zone change into safe apply', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: /Change zone rules/ }));
    const dialog = screen.getByRole('dialog', { name: 'Change zone rules' });
    const guest = within(dialog).getByRole('group', { name: /From Guest/ });
    await fireEvent.click(within(guest).getByRole('switch', { name: 'Can reach Smart home' }));
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Save' }));
    await waitFor(async () => expect((await staged()).length).toBeGreaterThan(0));
    const changes = await staged();
    expect(changes.every((c) => c.label === 'Zone rules')).toBe(true);
    expect(changes).toContainEqual(expect.objectContaining({ section: 'orbo_fwd_guest_iot', op: 'add' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
  });

  it('warns before blocking router access from the zone this browser is in', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: 'Edit Home' }));
    const dialog = screen.getByRole('dialog', { name: 'Home policies' });
    await fireEvent.change(within(dialog).getByLabelText('Access to the router'), {
      target: { value: 'REJECT' },
    });
    expect(within(dialog).getByText(/can cut this browser off/)).toBeTruthy();
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Save anyway' }));
    await waitFor(async () =>
      expect(await staged()).toContainEqual(
        expect.objectContaining({ option: 'input', value: 'REJECT', label: 'Home zone policy' }),
      ),
    );
  });
});
