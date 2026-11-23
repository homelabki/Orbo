import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, within } from '@testing-library/svelte';
import { createRawSnippet } from 'svelte';
import AppShell from './AppShell.svelte';
import Placeholder from './Placeholder.svelte';
import { search } from './state.svelte';

const content = createRawSnippet(() => ({ render: () => '<p>Page content</p>' }));

afterEach(() => {
  cleanup();
  localStorage.clear();
  document.documentElement.removeAttribute('data-theme');
});

describe('AppShell', () => {
  it('renders the six groups, marks the current screen and shows the title', () => {
    render(AppShell, {
      current: 'wifi',
      title: 'Wi-Fi',
      device: 'AX3000',
      onLogout: () => {},
      children: content,
    });
    const nav = screen.getByRole('navigation', { name: 'Main' });
    for (const g of ['Overview', 'Clients', 'Network', 'Security', 'Insights', 'System'])
      expect(within(nav).getByRole('group', { name: g })).toBeTruthy();
    const wifi = within(nav).getByRole('link', { name: 'Wi-Fi' });
    expect(wifi.getAttribute('aria-current')).toBe('page');
    expect(wifi.getAttribute('href')).toBe('#/wifi');
    expect(within(nav).getByRole('link', { name: 'Dashboard' }).getAttribute('aria-current')).toBeNull();
    expect(screen.getByRole('heading', { level: 1, name: 'Wi-Fi' })).toBeTruthy();
    expect(screen.getByText('AX3000')).toBeTruthy();
    expect(screen.getByText('Page content')).toBeTruthy();
  });

  it('opens LuCI in a new tab', () => {
    render(AppShell, { title: 'x', onLogout: () => {}, children: content });
    const luci = screen.getByRole('link', { name: /Open LuCI/ });
    expect(luci.getAttribute('target')).toBe('_blank');
    expect(luci.getAttribute('href')).toMatch(/\/cgi-bin\/luci\/$/);
  });

  it('collapses the sidebar to icons and remembers it', async () => {
    render(AppShell, { title: 'x', onLogout: () => {}, children: content });
    await fireEvent.click(screen.getByRole('button', { name: 'Collapse sidebar' }));
    const clients = within(screen.getByRole('navigation', { name: 'Main' })).getByRole('link', {
      name: 'Clients',
    });
    expect(clients.getAttribute('title')).toBe('Clients');
    expect(localStorage.getItem('orbo.sidebar')).toBe('collapsed');
    expect(screen.getByRole('button', { name: 'Expand sidebar' }).getAttribute('aria-expanded')).toBe(
      'false',
    );
  });

  it('account menu: theme switch and log out', async () => {
    const onLogout = vi.fn();
    render(AppShell, { title: 'x', onLogout, children: content });
    const trigger = screen.getByRole('button', { name: /Account and theme/ });
    await fireEvent.click(trigger);
    expect(trigger.getAttribute('aria-expanded')).toBe('true');
    await fireEvent.click(screen.getByRole('button', { name: 'Dark' }));
    expect(document.documentElement.dataset.theme).toBe('dark');
    expect(screen.getByRole('button', { name: 'Dark' }).getAttribute('aria-pressed')).toBe('true');
    await fireEvent.keyDown(window, { key: 'Escape' });
    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    await fireEvent.click(trigger);
    await fireEvent.click(screen.getByRole('button', { name: 'Log out' }));
    expect(onLogout).toHaveBeenCalledOnce();
  });

  it('the search field opens the search palette on click or typing, not on focus', async () => {
    render(AppShell, { title: 'x', onLogout: () => {}, children: content });
    const field = screen.getByRole('searchbox', { name: 'Search Orbo' });
    search.open = false;
    await fireEvent.focus(field);
    expect(search.open).toBe(false);
    await fireEvent.click(field);
    expect(search.open).toBe(true);
    search.open = false;
    await fireEvent.keyDown(field, { key: 'g' });
    expect(search).toEqual({ open: true, query: 'g' });
    search.open = false;
  });
});

describe('Placeholder', () => {
  it('says a screen is coming soon and offers LuCI', () => {
    render(Placeholder, { kind: 'soon', name: 'Firewall', icon: 'firewall' });
    expect(screen.getByRole('heading', { name: 'Firewall is coming soon' })).toBeTruthy();
    expect(screen.getByRole('link', { name: /Do it in LuCI/ })).toBeTruthy();
  });

  it('404 links back to the dashboard', () => {
    render(Placeholder, { kind: 'not-found' });
    expect(screen.getByRole('link', { name: /Go to Dashboard/ }).getAttribute('href')).toBe('#/');
  });
});
