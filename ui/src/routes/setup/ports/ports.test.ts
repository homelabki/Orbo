import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import type { PortInfo, PortRoles } from '$api';
import { ok } from '../../../api/errors';
import { backend, resetDemo } from '../../../mock/backend';
import { resetDraft } from '../draft.svelte';
import Ports from '../steps/Ports.svelte';
import { linkSpeed } from '$lib/units';
import { assignRole, cutsConnection, mapping, networks, portSummary } from './roles';

const port = (p: Partial<PortInfo> & Pick<PortInfo, 'device' | 'label'>): PortInfo => ({
  index: 0,
  role: 'lan',
  suggested: 'lan',
  carrier: true,
  speed: 1000,
  devices: 0,
  is_request_port: false,
  ...p,
});

describe('roles', () => {
  const roles: PortRoles = { wan: 'wan', lan1: 'wan2', lan2: 'lan', lan3: 'lan' };

  it('keeps one Internet and one Backup port, swapping the two', () => {
    expect(assignRole(roles, 'lan3', 'wan')).toEqual({
      roles: { wan: 'lan', lan1: 'wan2', lan2: 'lan', lan3: 'wan' },
      swapped: 'wan',
    });
    expect(assignRole(roles, 'lan1', 'wan')).toEqual({
      roles: { wan: 'wan2', lan1: 'wan', lan2: 'lan', lan3: 'lan' },
      swapped: 'wan',
    });
    expect(assignRole(roles, 'lan3', 'guest')).toEqual({ roles: { ...roles, lan3: 'guest' } });
  });

  it('knows what cuts this page off', () => {
    const here = port({ device: 'lan2', label: '3', is_request_port: true });
    expect(cutsConnection(here, 'lan')).toBe(false);
    expect(cutsConnection(here, 'guest')).toBe(true);
    expect(cutsConnection(port({ device: 'lan3', label: '4' }), 'off')).toBe(false);
  });

  it('words speeds, names and networks', () => {
    expect([linkSpeed(2500), linkSpeed(1000), linkSpeed(100)]).toEqual(['2.5 Gbps', '1 Gbps', '100 Mbps']);
    expect(portSummary(port({ device: 'lan3', label: '4', name: 'Office switch', devices: 3 }))).toBe(
      'Office switch, 3 devices, 1 Gbps',
    );
    expect(portSummary(port({ device: 'lan5', label: '6', carrier: false, speed: undefined }))).toBe(
      'Not in use, No link',
    );
    const list = [
      port({ device: 'wan', label: '1', role: 'wan' }),
      port({ device: 'lan3', label: '4' }),
      port({ device: 'lan5', label: '6', role: 'guest' }),
    ];
    expect(networks(list, { wan: 'wan', lan3: 'guest', lan5: 'guest' })).toEqual([
      { role: 'wan', ports: 'Port 1', changed: false },
      { role: 'guest', ports: 'Ports 4 (new), 6', changed: true },
    ]);
  });

  it('maps roles to DSA bridge VLANs only when a side network exists', () => {
    const list = [port({ device: 'wan', label: '1', role: 'wan' }), port({ device: 'lan1', label: '2' })];
    expect(mapping(list, { wan: 'wan', lan1: 'lan' })).not.toContain('bridge-vlan');
    const m = mapping(list, { wan: 'wan', lan1: 'iot' });
    expect(m).toContain("option vlan '30'  list ports 'lan1:u*'");
    expect(m).toContain('lan1 was VLAN 1');
    expect(m).toContain("config interface 'wan'  option device 'wan'");
  });
});

describe('Port roles step', () => {
  let draft: { roles: PortRoles } | undefined;
  let valid = false;
  let next: (() => boolean | Promise<boolean>) | null = null;

  function mount(start?: { roles: PortRoles }) {
    draft = start;
    render(Ports, {
      draft: start,
      onChange: (v: { roles: PortRoles }) => (draft = v),
      onValid: (v: boolean) => (valid = v),
      goTo: () => {},
      registerNext: (h: (() => boolean | Promise<boolean>) | null) => (next = h),
      setView: () => {},
    });
  }
  const portButton = (label: string) => screen.getByRole('button', { name: new RegExp(`^Port ${label},`) });
  const role = (name: string) => screen.getByRole('radio', { name: new RegExp(`^${name}`) });

  beforeEach(async () => {
    resetDemo();
    sessionStorage.clear();
    resetDraft();
    valid = false;
    next = null;
    await backend.session.login('root', 'demo');
  });
  afterEach(async () => {
    cleanup();
    vi.restoreAllMocks();
    await backend.session.logout();
  });

  it('shows the demo panel with "You are here" and the networks', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    expect(draft?.roles).toEqual({
      wan: 'wan',
      lan1: 'wan2',
      lan2: 'lan',
      lan3: 'lan',
      lan4: 'iot',
      lan5: 'guest',
    });
    expect(portButton('3').textContent).toContain('you are connected here');
    expect(screen.getByText(/You are connected through port 3\. It keeps its role/)).toBeTruthy();
    const nets = screen.getByRole('region', { name: 'Your networks' });
    expect(within(nets).getByText('Ports 3, 4')).toBeTruthy();
    expect(screen.getByRole('heading', { name: 'Port 1 · Fiber ONT, 1 Gbps' })).toBeTruthy();
  });

  it('moves a port to guests with a warning and keeps one WAN', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    await fireEvent.click(portButton('4'));
    expect(screen.getByRole('heading', { name: /^Port 4 · Office switch/ })).toBeTruthy();
    await fireEvent.click(role('Guests'));
    expect(draft?.roles.lan3).toBe('guest');
    expect(screen.getByText('Port 4 moves to the guest network.')).toBeTruthy();
    expect(screen.getByText('Ports 4 (new), 6')).toBeTruthy();
    expect(screen.getByText(/config bridge-vlan .* 'lan3:u\*' 'lan5:u\*'/)).toBeTruthy();

    await fireEvent.click(role('Internet'));
    expect(draft?.roles).toMatchObject({ wan: 'lan', lan3: 'wan' });
    expect(screen.getAllByText('Port 1 is now Home devices: only one port can be Internet.').length).toBe(2);

    await fireEvent.click(screen.getByRole('button', { name: 'Reset to suggested roles' }));
    expect(draft?.roles).toEqual({
      wan: 'wan',
      lan1: 'lan',
      lan2: 'lan',
      lan3: 'lan',
      lan4: 'lan',
      lan5: 'lan',
    });
  });

  it('asks before cutting the browser’s port off, and never turns it off', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    await fireEvent.click(portButton('3'));
    await fireEvent.click(role('Turn off'));
    expect(draft?.roles.lan2).toBe('lan');
    expect(role('Turn off').getAttribute('aria-disabled')).toBe('true');

    await fireEvent.click(role('Guests'));
    const dialog = screen.getByRole('dialog', { name: 'You are connected through port 3' });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Keep it on Home' }));
    expect(draft?.roles.lan2).toBe('lan');

    await fireEvent.click(role('Guests'));
    await fireEvent.click(screen.getByRole('button', { name: 'Use Guests anyway' }));
    expect(draft?.roles.lan2).toBe('guest');
    expect(screen.getByText('You are connected through port 3.')).toBeTruthy();
    await fireEvent.click(screen.getByRole('button', { name: 'Keep it on Home' }));
    expect(draft?.roles.lan2).toBe('lan');
  });

  it('moves between roles with the arrow keys', async () => {
    mount();
    await waitFor(() => expect(valid).toBe(true));
    const internet = role('Internet');
    expect(internet.tabIndex).toBe(0);
    internet.focus();
    await fireEvent.keyDown(internet, { key: 'ArrowRight' });
    expect(document.activeElement).toBe(role('Backup internet'));
    await fireEvent.keyDown(document.activeElement!, { key: 'End' });
    expect(document.activeElement).toBe(role('Turn off'));
  });

  it('works on a 2-port board without a WAN label (RBS350)', async () => {
    const two = [
      port({ device: 'eth0', label: 'eth0', role: 'lan', suggested: 'wan', is_request_port: true }),
      port({ device: 'eth1', label: 'eth1', index: 1, role: 'lan', suggested: 'lan', carrier: false }),
    ];
    vi.spyOn(backend.ports, 'list').mockResolvedValue(ok(two));
    vi.spyOn(backend.ports, 'getRoles').mockResolvedValue(
      ok({ roles: { eth0: 'lan', eth1: 'lan' }, suggested: { eth0: 'wan', eth1: 'lan' } }),
    );
    mount();
    await waitFor(() => expect(valid).toBe(true));
    expect(screen.getByText('No port is set to Internet.')).toBeTruthy();
    // The suggested WAN is the port in use: reset keeps it on Home.
    await fireEvent.click(screen.getByRole('button', { name: 'Reset to suggested roles' }));
    expect(draft?.roles).toEqual({ eth0: 'lan', eth1: 'lan' });
    await fireEvent.click(portButton('eth1'));
    await fireEvent.click(role('Internet'));
    expect(draft?.roles).toEqual({ eth0: 'lan', eth1: 'wan' });
    expect(screen.queryByText('No port is set to Internet.')).toBeNull();
  });

  it('keeps the draft and shows the router’s issues on Next', async () => {
    mount({ roles: { wan: 'wan', lan1: 'wan2', lan2: 'lan', lan3: 'guest', lan4: 'iot', lan5: 'guest' } });
    await waitFor(() => expect(valid).toBe(true));
    expect(draft?.roles.lan3).toBe('guest');
    expect(await next!()).toBe(true);

    vi.spyOn(backend.wizard, 'validate').mockResolvedValue(
      ok({
        valid: false,
        errors: [{ step: 'ports', field: 'ports.roles.lan5', code: 'too-many' }],
        warnings: [],
        changes: [],
      }),
    );
    expect(await next!()).toBe(false);
    expect(screen.getByText('Port 6: only one port can have this internet role.')).toBeTruthy();
    expect(screen.getByRole('heading', { name: /^Port 6 · / })).toBeTruthy();
  });
});
