import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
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

// port forwarding (#50)
describe('Port forwarding', () => {
  it('lists the forwards with their state and destination', async () => {
    render(Page);
    const table = await screen.findByRole('table', { name: 'Port forwards from the internet' });
    expect(screen.getByText('2 of 3 on')).toBeTruthy();
    const cam = within(table).getByRole('row', { name: /Old camera/ });
    expect(within(cam).getByText('Unknown device')).toBeTruthy();
    expect(within(cam).getByText('192.168.1.90:80')).toBeTruthy();
    expect((within(cam).getByRole('switch', { name: 'Old camera on' }) as HTMLInputElement).checked).toBe(
      false,
    );
    const mc = within(table).getByRole('row', { name: /Minecraft server/ });
    expect(within(mc).getByText('Port 25565')).toBeTruthy();
    await waitFor(() => expect(within(mc).getByText('desk-pc')).toBeTruthy());
  });

  it('turns a forward on through safe apply', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('switch', { name: 'Old camera on' }));
    await waitFor(async () =>
      expect(await staged()).toContainEqual(
        expect.objectContaining({ op: 'remove', option: 'enabled', label: 'Port forward: Old camera' }),
      ),
    );
  });

  it('adds one from a preset and refuses a port that is taken', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: 'Add port forward' }));
    const dialog = screen.getByRole('dialog', { name: 'Add port forward' });
    await fireEvent.change(within(dialog).getByLabelText('Start from'), { target: { value: 'minecraft' } });
    expect((within(dialog).getByLabelText('Name') as HTMLInputElement).value).toBe('Minecraft server');
    expect(within(dialog).getByText(/already goes to “Minecraft server”/)).toBeTruthy();
    expect(
      (within(dialog).getByRole('button', { name: 'Add port forward' }) as HTMLButtonElement).disabled,
    ).toBe(true);
    await fireEvent.input(within(dialog).getByLabelText('Port from the internet'), {
      target: { value: '25566' },
    });
    await fireEvent.input(within(dialog).getByLabelText('Name'), { target: { value: 'Second world' } });
    await waitFor(() =>
      expect(within(dialog).getByRole('option', { name: /Xbox \(192\.168\.1\.38\)/ })).toBeTruthy(),
    );
    await fireEvent.change(within(dialog).getByLabelText('Goes to device'), {
      target: { value: '192.168.1.38' },
    });
    await fireEvent.input(within(dialog).getByLabelText('Port on the device'), {
      target: { value: '25565' },
    });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Add port forward' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    const changes = await staged();
    expect(changes.every((c) => c.label === 'Port forward: Second world')).toBe(true);
    expect(changes).toContainEqual(
      expect.objectContaining({ section: 'orbo_pf_second_world', option: 'dest_ip', value: '192.168.1.38' }),
    );
    expect(changes).toContainEqual(expect.objectContaining({ option: 'src_dport', value: '25566' }));
  });

  it('shows what is missing before saving', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: 'Add port forward' }));
    const dialog = screen.getByRole('dialog', { name: 'Add port forward' });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Add port forward' }));
    expect(within(dialog).getAllByText('Enter a name.').length).toBeGreaterThan(0);
    expect(within(dialog).getByText('Choose the device this forward goes to.')).toBeTruthy();
    expect(await staged()).toEqual([]);
  });

  it('deletes a forward', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: 'Edit Old camera' }));
    const dialog = screen.getByRole('dialog', { name: 'Edit Old camera' });
    expect((within(dialog).getByLabelText('Device address') as HTMLInputElement).value).toBe('192.168.1.90');
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Delete' }));
    await waitFor(async () =>
      expect(await staged()).toContainEqual(
        expect.objectContaining({ op: 'remove', label: 'Port forward: Old camera' }),
      ),
    );
  });
});

// upnp (#51)
describe('UPnP and DMZ', () => {
  it('shows the ports devices opened and clears them', async () => {
    render(Page);
    const list = await screen.findByRole('list', { name: 'Ports opened by devices' });
    expect(screen.getByText('2 active mappings')).toBeTruthy();
    expect(
      within(list)
        .getAllByRole('listitem')
        .map((li) => li.textContent?.replace(/\s+/g, ' ').trim()),
    ).toEqual(['UDP Port 3074 to Xbox 192.168.1.38:3074', 'TCP Port 3075 to Xbox 192.168.1.38:3075']);
    await fireEvent.click(screen.getByRole('button', { name: 'Clear mappings' }));
    await waitFor(() => expect(screen.getByText('No device has opened a port right now.')).toBeTruthy());
    expect(unwrap(await backend.upnp.status()).mappings).toEqual([]);
    expect(await staged()).toEqual([]);
  });

  it('turns UPnP off through safe apply', async () => {
    render(Page);
    await fireEvent.click(
      await screen.findByRole('switch', { name: 'Let devices open ports by themselves' }),
    );
    await waitFor(async () =>
      expect(await staged()).toContainEqual(
        expect.objectContaining({
          config: 'upnpd',
          section: 'config',
          option: 'enabled',
          value: '0',
          label: 'UPnP',
        }),
      ),
    );
  });

  it('offers to install miniupnpd when it is missing', async () => {
    const spy = vi.spyOn(backend.upnp, 'status').mockResolvedValue({
      ok: true,
      data: { installed: false, enabled: false, running: false, mappings: [] },
    });
    render(Page);
    expect(await screen.findByRole('button', { name: /Install miniupnpd-nftables/ })).toBeTruthy();
    spy.mockRestore();
  });

  it('picks a DMZ device only once it is on, with the warning', async () => {
    render(Page);
    const select = (await screen.findByLabelText('Device')) as HTMLSelectElement;
    expect(select.disabled).toBe(true);
    expect(screen.getByText(/Use only for a game console that needs it\./)).toBeTruthy();
    expect(screen.getByText(/It also takes .*Allow-Orbo-VPN/)).toBeTruthy();
    await fireEvent.click(screen.getByRole('switch', { name: 'Send unrequested traffic to one device' }));
    expect(select.disabled).toBe(false);
    expect(await staged()).toEqual([]);
    await fireEvent.change(select, { target: { value: '192.168.1.38' } });
    await waitFor(async () =>
      expect(await staged()).toContainEqual(
        expect.objectContaining({
          section: 'orbo_dmz',
          option: 'dest_ip',
          value: '192.168.1.38',
          label: 'DMZ',
        }),
      ),
    );
  });

  it('keeps a new port forward before the DMZ', async () => {
    unwrap(
      await backend.apply.stage(
        [
          {
            op: 'add',
            config: 'firewall',
            type: 'redirect',
            name: 'orbo_dmz',
            values: { src: 'wan', proto: 'all', dest_ip: '192.168.1.38', target: 'DNAT' },
          },
        ],
        'DMZ',
      ),
    );
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: 'Add port forward' }));
    const dialog = screen.getByRole('dialog', { name: 'Add port forward' });
    await fireEvent.change(within(dialog).getByLabelText('Start from'), { target: { value: 'ssh' } });
    await waitFor(() => expect(within(dialog).getByRole('option', { name: /desk-pc/ })).toBeTruthy());
    await fireEvent.change(within(dialog).getByLabelText('Goes to device'), {
      target: { value: '192.168.1.15' },
    });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Add port forward' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    const fw = unwrap(await backend.uci.get('firewall'));
    const order = Object.values(fw)
      .filter((s) => s['.type'] === 'redirect')
      .sort((a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0))
      .map((s) => s.name ?? s['.name']);
    expect(order.at(-1)).toBe('orbo_dmz');
    expect(order).toContain('SSH');
  });
});
