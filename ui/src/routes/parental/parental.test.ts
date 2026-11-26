import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { unwrap } from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { backend, resetDemo } from '../../mock/backend';
import Page from './Page.svelte';

beforeEach(async () => {
  // Sun 22 Nov 2026, 14:02 Paris time.
  vi.useFakeTimers({ toFake: ['Date'] });
  vi.setSystemTime(Date.UTC(2026, 10, 22, 13, 2));
  resetDemo();
  await backend.session.login('root', 'demo');
  await apply.refresh();
});

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
  vi.useRealTimers();
});

const staged = async () => unwrap(await backend.apply.diff());

describe('Parental controls screen', () => {
  it('shows the Kids group, the next pause and the devices', async () => {
    render(Page);
    expect(
      await screen.findByRole('heading', { name: 'Kids are online. Next pause tonight at 21:00.' }),
    ).toBeTruthy();
    const members = screen.getByRole('list', { name: 'Devices in Kids' });
    expect(within(members).getAllByRole('listitem')).toHaveLength(2);
    expect(screen.getByRole('switch', { name: 'Block adult content for this group' })).toHaveProperty(
      'checked',
      true,
    );
    expect(screen.getByText(/Not enforced yet/)).toBeTruthy();
    expect(screen.getByRole('img', { name: /Now is Sunday 14:02\./ })).toBeTruthy();
    const row = await screen.findByRole('row', { name: /Old tablet/ });
    expect(within(row).getByText('Paused')).toBeTruthy();
  });

  it('stages the filter, a schedule switch and a group edit into safe apply', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('switch', { name: 'Block adult content for this group' }));
    await waitFor(async () => expect((await staged()).length).toBeGreaterThan(0));
    const first = await staged();
    expect(first.every((c) => c.label === 'Parental group Kids')).toBe(true);
    expect(first).toContainEqual(expect.objectContaining({ option: 'filter', value: 'off' }));

    await fireEvent.click(screen.getByRole('switch', { name: 'Weekends on' }));
    await waitFor(async () =>
      expect((await staged()).some((c) => c.label === 'Schedule Weekends')).toBe(true),
    );

    await fireEvent.click(screen.getByRole('button', { name: 'Edit members of Kids' }));
    const dialog = screen.getByRole('dialog', { name: 'Edit Kids' });
    await fireEvent.input(within(dialog).getByLabelText('Group name'), { target: { value: '' } });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Save' }));
    expect((within(dialog).getByRole('button', { name: 'Save' }) as HTMLButtonElement).disabled).toBe(true);
    await fireEvent.input(within(dialog).getByLabelText('Group name'), { target: { value: 'Children' } });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Save' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    expect((await staged()).some((c) => c.label === 'Parental group Children')).toBe(true);
  });

  it('shows field errors from the router', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: 'Edit School nights' }));
    const dialog = screen.getByRole('dialog', { name: 'Edit School nights' });
    await fireEvent.input(within(dialog).getByLabelText('Internet off from'), { target: { value: '25:00' } });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Save' }));
    expect(await within(dialog).findByText('Not a valid value.')).toBeTruthy();
    expect((await staged()).length).toBe(0);
  });
});
