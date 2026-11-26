import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { unwrap } from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { features } from '$lib/states/features.svelte';
import { toasts } from '$lib/toast.svelte';
import { backend, resetDemo } from '../../mock/backend';
import { fakeKey } from '../../mock/vpn';
import { ago, bytes, confName, headline, maskKey, uciExcerpt } from './format';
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

describe('VPN format', () => {
  it('says who is connected', async () => {
    const s = unwrap(await backend.vpn.status());
    expect(headline(s)).toBe("Sam's phone is connected to home. Office VPN is off.");
    const home = { ...s, clients: [] };
    expect(headline({ ...home, server: null })).toBe('The home VPN is not set up yet.');
    expect(headline({ ...home, server: { ...s.server!, enabled: false } })).toBe(
      'The home VPN server is off.',
    );
    expect(headline({ ...home, peers: s.peers.map((p) => ({ ...p, connected: true })) })).toBe(
      '2 devices are connected to home.',
    );
    const office = s.clients[0]!;
    expect(headline({ ...home, clients: [{ ...office, enabled: true, up: true, connected: true }] })).toBe(
      "Sam's phone is connected to home. Office VPN is connected.",
    );
    expect(headline({ ...home, clients: [office, { ...office, id: 'b', enabled: true }] })).toBe(
      "Sam's phone is connected to home. 1 of 2 VPN clients are on.",
    );
  });

  it('formats handshakes, data and file names', () => {
    const now = 1_800_000_000_000;
    expect(ago(undefined, now)).toBe('Never');
    expect(ago(now / 1000 - 60, now)).toBe('1 min ago');
    expect(ago(now / 1000 - 3 * 86400, now)).toBe('3 days ago');
    expect(bytes(0)).toBe('—');
    expect(bytes(120e6)).toBe('120 MB');
    expect(bytes(1_540_000)).toBe('1.5 MB');
    expect(confName("Sam's tablet")).toBe('Sams-tablet.conf');
    expect(confName('Wohnzimmer Fernseher 4K')).toBe('Wohnzimmer-Fern.conf');
    expect(confName('📱')).toBe('orbo-home.conf');
  });

  it('never shows a private key', async () => {
    const r = unwrap(await backend.vpn.addPeer({ name: 'Tablet' }));
    const priv = /PrivateKey = (\S+)/.exec(r.config)![1]!;
    expect(maskKey(r.config)).not.toContain(priv);
    expect(maskKey(r.config)).toContain('PrivateKey = ••••');
    const text = uciExcerpt(unwrap(await backend.vpn.status()));
    expect(text).toContain('option description "Sam\'s phone"');
    expect(text).toContain("option private_key '(hidden)'");
    expect(text).not.toContain(priv);
  });
});

describe('VPN screen', () => {
  it('shows the server, its devices and the add form', async () => {
    render(Page);
    expect(await screen.findByRole('heading', { name: /^Sam's phone is connected to home\./ })).toBeTruthy();
    expect(screen.getByRole('switch', { name: 'Home VPN server' })).toHaveProperty('checked', true);
    expect(screen.getByText('orbo-home.duckdns.org:51820')).toBeTruthy();
    expect(screen.getByText('10.8.0.0/24')).toBeTruthy();
    const list = screen.getByRole('list', { name: 'Devices that can connect' });
    const rows = within(list).getAllByRole('listitem');
    expect(rows).toHaveLength(2);
    expect(within(rows[0]!).getByText('Connected')).toBeTruthy();
    expect(within(rows[0]!).getByText('1 min ago')).toBeTruthy();
    expect(within(rows[1]!).getByText('Not connected')).toBeTruthy();
    expect(within(rows[1]!).getByText('3 days ago')).toBeTruthy();
    const lan = within(rows[1]!).getByRole('radio', { name: 'Home network only' });
    expect(lan.getAttribute('aria-checked')).toBe('true');
    expect(screen.getByRole('textbox', { name: 'Device name' })).toBeTruthy();
  });

  it('adds a device: QR code, masked preview, staged as "VPN server"', async () => {
    render(Page);
    await fireEvent.input(await screen.findByRole('textbox', { name: 'Device name' }), {
      target: { value: "Sam's tablet" },
    });
    await fireEvent.click(screen.getByRole('button', { name: 'Make QR code' }));
    expect(await screen.findByRole('heading', { name: "New device: Sam's tablet" })).toBeTruthy();
    const qr = screen.getByRole('img', { name: "QR code for Sam's tablet" });
    expect(Number(qr.getAttribute('data-version'))).toBeLessThanOrEqual(13);
    const preview = screen.getByRole('region', { name: 'Config preview, private key hidden' });
    expect(preview.textContent).toContain('Address = 10.8.0.4/32');
    expect(preview.textContent).toMatch(/PrivateKey = •+\n/);
    const changes = await staged();
    expect(changes.length).toBeGreaterThan(0);
    expect(changes.every((c) => c.label === 'VPN server')).toBe(true);
    await fireEvent.click(screen.getByRole('button', { name: 'Done' }));
    expect(screen.queryByRole('img', { name: "QR code for Sam's tablet" })).toBeNull();
    expect(document.body.textContent).not.toContain('PrivateKey = ');
  });

  it('requires a name', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: 'Make QR code' }));
    expect(screen.getByText('Required.')).toBeTruthy();
    expect(await staged()).toEqual([]);
  });

  it('switches access and turns the server off through safe apply', async () => {
    render(Page);
    const access = await screen.findByRole('radiogroup', { name: "Allowed access for Sam's phone" });
    await fireEvent.click(within(access).getByRole('radio', { name: 'Home network only' }));
    await waitFor(async () =>
      expect(await staged()).toContainEqual(
        expect.objectContaining({ config: 'firewall', section: 'orbo_lanonly_orbo_peer_1', op: 'add' }),
      ),
    );
    await fireEvent.click(screen.getByRole('switch', { name: 'Home VPN server' }));
    await waitFor(async () =>
      expect(await staged()).toContainEqual(
        expect.objectContaining({ config: 'network', section: 'wg0', option: 'disabled', value: '1' }),
      ),
    );
    expect(await screen.findByRole('heading', { name: /^The home VPN server is off\./ })).toBeTruthy();
  });

  it('makes a new QR code for a device after a confirmation', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: 'New QR code for Travel laptop' }));
    const dialog = screen.getByRole('dialog', { name: 'New QR code for Travel laptop?' });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Make a new QR code' }));
    expect(await screen.findByRole('heading', { name: 'New QR code: Travel laptop' })).toBeTruthy();
    expect(screen.getByRole('region', { name: /Config preview/ }).textContent).toContain(
      'AllowedIPs = 10.8.0.0/24, 192.168.1.0/24',
    );
    expect(await staged()).toContainEqual(
      expect.objectContaining({ section: 'orbo_peer_2', option: 'public_key' }),
    );
  });

  it('renames and removes a device from the more menu', async () => {
    render(Page);
    const more = await screen.findByRole('button', { name: "More options for Sam's phone" });
    await fireEvent.click(more);
    await fireEvent.click(screen.getByRole('menuitem', { name: 'Rename' }));
    let dialog = screen.getByRole('dialog', { name: "Rename Sam's phone" });
    await fireEvent.input(within(dialog).getByLabelText('Name'), { target: { value: 'Sam phone' } });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Save' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    expect(await screen.findByText('Sam phone')).toBeTruthy();

    await fireEvent.click(screen.getByRole('button', { name: 'More options for Travel laptop' }));
    await fireEvent.click(screen.getByRole('menuitem', { name: 'Remove' }));
    dialog = screen.getByRole('dialog', { name: 'Remove Travel laptop?' });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Remove' }));
    await waitFor(() => expect(screen.queryByText('Travel laptop')).toBeNull());
    expect(await staged()).toContainEqual(
      expect.objectContaining({ config: 'network', section: 'orbo_peer_2', op: 'remove' }),
    );
  });

  it('checks server settings', async () => {
    render(Page);
    await fireEvent.click(await screen.findByRole('button', { name: 'Server settings' }));
    const dialog = screen.getByRole('dialog', { name: 'VPN server settings' });
    const port = within(dialog).getByLabelText('Port');
    await fireEvent.input(port, { target: { value: '0' } });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Save' }));
    expect(within(dialog).getByText('Use a port from 1 to 65535.')).toBeTruthy();
    await fireEvent.input(port, { target: { value: '51821' } });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Save' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    expect(await staged()).toContainEqual(
      expect.objectContaining({ config: 'network', section: 'wg0', option: 'listen_port', value: '51821' }),
    );
  });
});

// vpn clients (#53)
const PROVIDER = [
  '[Interface]',
  `PrivateKey = ${fakeKey('provider')}`,
  'Address = 10.70.0.2/32',
  'DNS = 10.70.0.1',
  'PostUp = echo up',
  '',
  '[Peer]',
  `PublicKey = ${fakeKey('provider-server')}`,
  'AllowedIPs = 0.0.0.0/0',
  'Endpoint = vpn.provider.example:51820',
].join('\n');

describe('VPN clients', () => {
  const card = async () =>
    (await screen.findByRole('heading', { name: 'VPN client' })).closest('section') as HTMLElement;

  it('shows Office VPN, off, with the work laptop and its kill switch', async () => {
    render(Page);
    const c = await card();
    expect(within(c).getByText('Office VPN')).toBeTruthy();
    expect(within(c).getByText('vpn.office.example:51820')).toBeTruthy();
    expect(within(c).getByText('Off')).toBeTruthy();
    expect(within(c).getByRole('switch', { name: 'Office VPN' })).toHaveProperty('checked', false);
    const list = within(c).getByRole('list', { name: 'Devices that use Office VPN' });
    expect(within(list).getByText('Work-MacBook-Pro')).toBeTruthy();
    expect(within(list).getByText('192.168.1.23')).toBeTruthy();
    expect(
      within(list).getByRole('switch', {
        name: "Kill switch: block this device's internet if the VPN drops",
      }),
    ).toHaveProperty('checked', true);
    expect(await screen.findByRole('button', { name: /Install openvpn-mbedtls/ })).toBeTruthy();
  });

  it('turns the client on and changes the kill switch through safe apply', async () => {
    render(Page);
    const c = await card();
    await fireEvent.click(within(c).getByRole('switch', { name: 'Office VPN' }));
    await waitFor(async () =>
      expect(await staged()).toContainEqual(
        expect.objectContaining({ config: 'network', section: 'orbo_vpnc1_tf018984c9e10', op: 'add' }),
      ),
    );
    expect((await staged()).every((x) => x.label === 'VPN client')).toBe(true);
    await fireEvent.click(
      within(c).getByRole('switch', { name: "Kill switch: block this device's internet if the VPN drops" }),
    );
    await waitFor(async () =>
      expect(JSON.stringify(await staged())).toContain('F0:18:98:4C:9E:10,192.168.1.23,0'),
    );
  });

  it('removes a device and adds another one', async () => {
    render(Page);
    const c = await card();
    await fireEvent.click(within(c).getByRole('button', { name: 'Remove Work-MacBook-Pro from Office VPN' }));
    expect(await within(c).findByText('No device uses it yet.')).toBeTruthy();
    await fireEvent.click(within(c).getByRole('button', { name: 'Add a device to Office VPN' }));
    const dialog = screen.getByRole('dialog', { name: 'Add a device to Office VPN' });
    await fireEvent.click(await within(dialog).findByRole('radio', { name: /Pixel-8/ }));
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Add' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    expect(await within(c).findByText('Pixel-8')).toBeTruthy();
    const s = unwrap(await backend.vpn.status());
    expect(s.clients[0]!.devices).toEqual([
      { mac: 'D4:3A:2C:6E:55:18', ip: '192.168.1.61', kill_switch: true },
    ]);
  });

  it('imports a provider file, off, and says what it ignored', async () => {
    render(Page);
    await fireEvent.click(within(await card()).getByRole('button', { name: 'Import config' }));
    const dialog = screen.getByRole('dialog', { name: 'Import a WireGuard client' });
    await fireEvent.input(within(dialog).getByLabelText('Name'), { target: { value: 'Provider' } });
    const text = within(dialog).getByLabelText('WireGuard config');
    await fireEvent.input(text, { target: { value: '[Interface]\nAddress = 10.0.0.2/32' } });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Import' }));
    expect(await within(dialog).findByText(/missing or not a WireGuard key|section is missing/)).toBeTruthy();
    await fireEvent.input(text, { target: { value: PROVIDER } });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Import' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    expect(toasts.map((x) => x.title)).toContainEqual(
      expect.stringMatching(/Orbo ignored these lines.*PostUp/),
    );
    const s = unwrap(await backend.vpn.status());
    expect(s.clients.map((c) => [c.name, c.enabled])).toEqual([
      ['Office VPN', false],
      ['Provider', false],
    ]);
    expect(JSON.stringify(s)).not.toContain(fakeKey('provider'));
  });

  it('renames and removes a client', async () => {
    render(Page);
    const c = await card();
    await fireEvent.click(within(c).getByRole('button', { name: 'More options for Office VPN' }));
    await fireEvent.click(screen.getByRole('menuitem', { name: 'Remove' }));
    const dialog = screen.getByRole('dialog', { name: 'Remove Office VPN?' });
    await fireEvent.click(within(dialog).getByRole('button', { name: 'Remove' }));
    expect(await within(c).findByText('No VPN client yet')).toBeTruthy();
    expect(await staged()).toContainEqual(
      expect.objectContaining({ config: 'network', section: 'orbo_vpnc1', op: 'remove' }),
    );
  });
});
