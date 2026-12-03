import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { ok, unwrap } from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { features } from '$lib/states/features.svelte';
import { backend, resetDemo } from '../../mock/backend';
import Page from './Page.svelte';

beforeEach(async () => {
  resetDemo();
  await backend.session.login('root', 'demo');
  await apply.refresh();
  await features.refresh();
});

afterEach(() => {
  cleanup();
  document.body.innerHTML = '';
});

const staged = async () => unwrap(await backend.apply.diff());

describe('Internet screen', () => {
  it('shows both uplinks, the policy and the failover history', async () => {
    render(Page);
    expect(
      await screen.findByRole('heading', { name: 'Online on Fiber. Cable is ready as a backup.' }),
    ).toBeTruthy();
    const fiber = screen.getByRole('article', { name: 'Fiber' });
    expect(within(fiber).getByText('Online')).toBeTruthy();
    expect(within(fiber).getByText('84.12.53.201')).toBeTruthy();
    expect(within(fiber).getByText('940 / 320 Mbps')).toBeTruthy();
    const cable = screen.getByRole('article', { name: 'Cable' });
    expect(within(cable).getByText('Standby')).toBeTruthy();
    expect(screen.getByRole('radio', { name: 'Failover' }).getAttribute('aria-checked')).toBe('true');
    expect(await screen.findByText('Fiber went down. Switched to the backup connection.')).toBeTruthy();
    // ddns-scripts is not installed in the demo: its install card is shown.
    expect(await screen.findByRole('button', { name: /Install ddns-scripts/ })).toBeTruthy();
  });

  it('stages a policy change into safe apply', async () => {
    render(Page);
    const radio = await screen.findByRole('radio', { name: 'Load balancing' });
    await fireEvent.click(radio);
    const weight = screen.getByLabelText('Fiber share');
    await fireEvent.input(weight, { target: { value: '3' } });
    await fireEvent.click(screen.getByRole('button', { name: 'Save' }));
    await waitFor(async () => expect((await staged()).length).toBeGreaterThan(0));
    const changes = await staged();
    expect(changes.every((c) => c.label === 'Dual-WAN policy')).toBe(true);
    expect(changes).toContainEqual(
      expect.objectContaining({ section: 'default_rule_v4', option: 'use_policy', value: 'balanced' }),
    );
  });

  it('edits an uplink in a dialog and checks the fields', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: 'Edit Fiber' }));
    const dialog = screen.getByRole('dialog', { name: 'Edit Fiber' });
    await fireEvent.change(within(dialog).getByLabelText('Connection type'), { target: { value: 'pppoe' } });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Save' }));
    expect(within(dialog).getAllByText('Required.')).toHaveLength(2);
    await fireEvent.input(within(dialog).getByLabelText('Username'), { target: { value: 'fiber@isp' } });
    await fireEvent.input(within(dialog).getByLabelText('Password'), { target: { value: 'pw' } });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Save' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    expect(await staged()).toContainEqual(
      expect.objectContaining({
        config: 'network',
        section: 'wan',
        option: 'proto',
        value: 'pppoe',
        label: 'Internet: Fiber',
      }),
    );
  });

  it('joins a Wi-Fi network as a backup uplink', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: /Join a Wi-Fi network/ }));
    const dialog = screen.getByRole('dialog', { name: 'Join a Wi-Fi network' });
    await fireEvent.click(await within(dialog).findByRole('radio', { name: /Neighbour-5G/ }));
    expect(within(dialog).getByRole('radio', { name: /FreeWifi_secure/ })).toHaveProperty('disabled', true);
    await fireEvent.input(within(dialog).getByLabelText('Password for Neighbour-5G'), {
      target: { value: 'neighbour-pass' },
    });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Save' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    const changes = await staged();
    expect(changes).toContainEqual(
      expect.objectContaining({ config: 'wireless', section: 'wwan', op: 'add' }),
    );
    expect(changes).toContainEqual(expect.objectContaining({ config: 'mwan3', section: 'wwan', op: 'add' }));
  });

  it('offers 4G only when a modem is detected', async () => {
    render(Page);
    const modem = await screen.findByRole('button', { name: /4G modem/ });
    expect(modem.getAttribute('aria-disabled')).toBe('true');
    await fireEvent.click(modem);
    expect(screen.queryByRole('dialog')).toBeNull();
  });
});

describe('one Internet unless dual WAN (#217)', () => {
  it('names the Wi-Fi uplink in use; the unplugged wired WAN reads "No cable", not an outage', async () => {
    vi.spyOn(backend.wan, 'status').mockResolvedValue(
      ok({
        uplinks: [
          {
            interface: 'wan',
            name: 'Fiber',
            device: 'wan',
            port: 'WAN',
            proto: 'dhcp',
            up: false,
            dns: [],
            mwan3: 'offline',
          },
          { interface: 'wwan', device: 'phy0-sta0', proto: 'dhcp', up: true, dns: [], mwan3: 'online' },
        ],
        modems: [],
      }),
    );
    const ports = unwrap(await backend.ports.list()).map((p) =>
      p.device === 'wan' ? { ...p, carrier: false } : p,
    );
    vi.spyOn(backend.ports, 'list').mockResolvedValue(ok(ports));
    render(Page);
    expect(await screen.findByRole('heading', { name: 'Online on Wi-Fi uplink.' })).toBeTruthy();
    const fiber = screen.getByRole('article', { name: 'Fiber' });
    expect(await within(fiber).findByText('No cable')).toBeTruthy();
    expect(within(fiber).getByText('Not used for internet traffic')).toBeTruthy();
    expect(within(fiber).queryByText('Offline')).toBeNull();
    vi.restoreAllMocks();
  });
});
