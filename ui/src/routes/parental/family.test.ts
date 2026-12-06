// family (#263): what a family account sees: the groups with Pause / Resume (applied at once), Sign out,
// and "not available" for any other address.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, within } from '@testing-library/svelte';
import { unwrap } from '$api';
import { access, clearAccess, setAcl } from '$lib/access.svelte';
import { navigate } from '$lib/router.svelte';
import { backend, resetDemo } from '../../mock/backend';
import Family from './Family.svelte';

beforeEach(async () => {
  // Sun 22 Nov 2026, 14:02 Paris time: the Kids are online.
  vi.useFakeTimers({ toFake: ['Date'] });
  vi.setSystemTime(Date.UTC(2026, 10, 22, 13, 2));
  resetDemo();
  navigate('/', { replace: true });
  unwrap(await backend.session.login('family', 'harbor-kids-7319'));
  setAcl(unwrap(await backend.session.acl()));
  access.username = 'family';
});

afterEach(() => {
  cleanup();
  clearAccess();
  navigate('/', { replace: true });
  vi.useRealTimers();
});

describe('Family view', () => {
  it('pauses and resumes a group, without safe apply', async () => {
    const onLogout = vi.fn();
    render(Family, { props: { onLogout } });
    expect(screen.getByRole('heading', { name: 'Internet pauses' })).toBeTruthy();
    expect(screen.getByText('Signed in as family: you can pause or resume these groups.')).toBeTruthy();
    const card = (await screen.findByRole('heading', { name: 'Kids' })).closest('section')!;
    expect(within(card).getByText('Online')).toBeTruthy();
    await fireEvent.click(within(card).getByRole('button', { name: 'Pause for 1 hour' }));
    expect(await within(card).findByRole('button', { name: 'Resume' })).toBeTruthy();
    expect(within(card).getByText('Paused')).toBeTruthy();
    expect(within(card).getByText(/^Paused until /)).toBeTruthy();
    // Committed at once: nothing waits in safe apply.
    expect(unwrap(await backend.parental.status()).groups[0]?.paused).toBe(true);
    await fireEvent.click(within(card).getByRole('button', { name: 'Resume' }));
    expect(await within(card).findByRole('button', { name: 'Pause now' })).toBeTruthy();
    await fireEvent.click(screen.getByRole('button', { name: 'Log out' }));
    expect(onLogout).toHaveBeenCalledOnce();
  });

  it('says another address is not available', async () => {
    navigate('/wifi', { replace: true });
    render(Family, { props: { onLogout: () => {} } });
    expect(screen.getByText('Not available for this account')).toBeTruthy();
    expect(screen.queryByRole('button', { name: 'Pause now' })).toBeNull();
    expect(screen.getByRole('link', { name: 'Back to pauses' }).getAttribute('href')).toBe('#/');
  });
});
