// sign-in check (#291): nothing while the internet works; a warning when the checks fail; the sign-in
// page the router found by itself.
import { afterEach, describe, expect, it } from 'vitest';
import { cleanup, render, screen } from '@testing-library/svelte';
import PortalCard from './PortalCard.svelte';

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

describe('PortalCard', () => {
  it('shows nothing while the internet works', () => {
    render(PortalCard, {
      ssid: 'Livebox-26E0',
      settled: true,
      watch: { failing: false, ssid: 'Livebox-26E0' },
    });
    expect(screen.queryByRole('button')).toBeNull();
    render(PortalCard, { ssid: 'Livebox-26E0', settled: true });
    expect(screen.queryByRole('button')).toBeNull();
  });

  it('warns when the checks fail, with the automatic check that found nothing', () => {
    render(PortalCard, {
      ssid: 'Hotel-Guest',
      settled: true,
      watch: { failing: true, ssid: 'Hotel-Guest', since: 1000, check: { at: 1060, state: 'online' } },
    });
    expect(screen.getByText('Hotel-Guest may need a sign-in')).toBeTruthy();
    expect(screen.getByText(/no sign-in page found/)).toBeTruthy();
    expect(screen.getByRole('button', { name: 'Check for a sign-in page' })).toBeTruthy();
  });

  it('offers the sign-in page the router found', () => {
    render(PortalCard, {
      ssid: 'Hotel-Guest',
      settled: true,
      watch: {
        failing: true,
        ssid: 'Hotel-Guest',
        check: { at: 1060, state: 'portal', url: 'http://login.hotel.example/' },
      },
    });
    expect(screen.getByText('Hotel-Guest needs you to sign in')).toBeTruthy();
    expect(screen.getByText(/Orbo found a sign-in page on this network/)).toBeTruthy();
    expect(screen.getByRole('button', { name: 'Open the sign-in page' })).toBeTruthy();
  });

  it('ignores the watch of another network', () => {
    render(PortalCard, { ssid: 'Cafe', settled: true, watch: { failing: true, ssid: 'Hotel-Guest' } });
    expect(screen.queryByRole('button')).toBeNull();
  });
});
