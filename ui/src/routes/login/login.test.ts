import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { backend } from '$api';
import { session } from '$lib/session.svelte';
import { access, clearAccess, readOnly } from '$lib/access.svelte';
import Login from './Login.svelte';
import { clearThrottle, delayFor, readThrottle, recordFailure, secondsLeft } from './throttle';

beforeEach(() => {
  sessionStorage.clear();
  localStorage.clear();
  session.phase = 'login';
});

afterEach(async () => {
  cleanup();
  await backend.session.logout();
  clearAccess();
});

describe('throttle', () => {
  it('doubles the wait after each failure, up to a minute', () => {
    expect([0, 1, 2, 3, 4, 5, 6, 9].map(delayFor)).toEqual([0, 2, 4, 8, 16, 32, 60, 60]);
  });

  it('remembers failures in sessionStorage and clears on success', () => {
    const t = recordFailure(1000);
    expect(t).toEqual({ fails: 1, until: 3000 });
    expect(recordFailure(5000)).toEqual({ fails: 2, until: 9000 });
    expect(secondsLeft(readThrottle(), 5001)).toBe(4);
    expect(secondsLeft(readThrottle(), 9000)).toBe(0);
    clearThrottle();
    expect(readThrottle()).toEqual({ fails: 0, until: 0 });
  });
});

describe('Login', () => {
  const fill = (v: string) => fireEvent.input(screen.getByLabelText('Password'), { target: { value: v } });
  const submit = () => fireEvent.click(screen.getByRole('button', { name: /^Sign in/ }));

  it('signs in as root with a 12-hour session by default', async () => {
    render(Login);
    expect((screen.getByLabelText('User') as HTMLInputElement).value).toBe('root');
    expect(screen.getByLabelText('User').hasAttribute('readonly')).toBe(false); // accounts (#257)
    expect(screen.getByRole('checkbox', { name: 'Keep me signed in for 12 hours' })).toHaveProperty(
      'checked',
      true,
    );
    expect(screen.getByRole('button', { name: 'Sign in' })).toHaveProperty('disabled', true);
    await fill('demo');
    await submit();
    await waitFor(() => expect(session.phase).toBe('app'));
    const s = (backend as unknown as { demo: { state(): { session: { timeout: number } } } }).demo.state()
      .session;
    expect(s.timeout).toBe(43200);
  });

  it('uses the default 30-minute session when "Keep me signed in" is off', async () => {
    render(Login);
    await fireEvent.click(screen.getByRole('checkbox'));
    await fill('demo');
    await submit();
    await waitFor(() => expect(session.phase).toBe('app'));
    const s = (backend as unknown as { demo: { state(): { session: { timeout: number } } } }).demo.state()
      .session;
    expect(s.timeout).toBe(1800);
  });

  // accounts (#257)
  it('signs in with another account, read-only, and remembers the name', async () => {
    render(Login);
    await fireEvent.input(screen.getByLabelText('User'), { target: { value: 'viewer' } });
    await fill('harbor-view-7319');
    await submit();
    await waitFor(() => expect(session.phase).toBe('app'));
    expect(access.username).toBe('viewer');
    expect(readOnly()).toBe(true);
    expect(localStorage.getItem('orbo.user')).toBe('viewer');
    cleanup();
    render(Login);
    expect((screen.getByLabelText('User') as HTMLInputElement).value).toBe('viewer');
  });

  it('refuses another account with a wrong password', async () => {
    render(Login);
    await fireEvent.input(screen.getByLabelText('User'), { target: { value: 'viewer' } });
    await fill('demo');
    await submit();
    expect(await screen.findByText('Wrong user name or password.')).toBeTruthy();
    expect(session.phase).toBe('login');
  });

  it('wrong password: error and a countdown on the button', async () => {
    render(Login);
    await fill('wrong');
    await submit();
    expect(await screen.findByText('Wrong user name or password.')).toBeTruthy();
    expect(screen.getByText('Wait 2 seconds before trying again.')).toBeTruthy();
    const button = screen.getByRole('button', { name: /Sign in \(\d\)/ });
    expect(button).toHaveProperty('disabled', true);
    expect(session.phase).toBe('login');
    expect(readThrottle().fails).toBe(1);
  });

  it('shows and hides the password', async () => {
    render(Login);
    const field = screen.getByLabelText('Password') as HTMLInputElement;
    const toggle = screen.getByRole('button', { name: 'Show password' });
    expect(field.type).toBe('password');
    await fireEvent.click(toggle);
    expect(field.type).toBe('text');
    expect(toggle.getAttribute('aria-pressed')).toBe('true');
  });

  it('explains why it is showing', () => {
    render(Login, { reason: 'expired' });
    expect(screen.getByText('Your session expired.')).toBeTruthy();
    cleanup();
    render(Login, { error: { kind: 'network', message: 'offline' } });
    expect(screen.getByText('Orbo cannot reach the router.')).toBeTruthy();
  });

  it('names the router from the last sign-in', () => {
    localStorage.setItem(
      'orbo.router',
      JSON.stringify({ hostname: 'orbo-home', model: 'Orbo Demo AX3000', release: '25.12.0' }),
    );
    render(Login);
    expect(screen.getByRole('heading', { name: 'Sign in to orbo-home' })).toBeTruthy();
    expect(screen.getByText(/Orbo Demo AX3000/)).toBeTruthy();
    expect(screen.getByText(/on OpenWrt 25\.12\.0$/)).toBeTruthy();
  });

  it('offers HTTPS when on plain HTTP and links to LuCI', () => {
    render(Login);
    expect(screen.getByRole('link', { name: /Open LuCI instead/ }).getAttribute('href')).toMatch(
      /cgi-bin\/luci/,
    );
    expect(screen.getByRole('link', { name: 'HTTPS on port 8889' }).getAttribute('href')).toBe(
      `https://${location.hostname}:8889/`,
    );
  });
});
