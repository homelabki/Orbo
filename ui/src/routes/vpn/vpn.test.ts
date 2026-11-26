import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/svelte';
import { unwrap } from '$api';
import { apply } from '$lib/apply/apply.svelte';
import { backend, resetDemo } from '../../mock/backend';
import { ago, bytes, confName, headline, maskKey, uciExcerpt } from './format';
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

describe('VPN format', () => {
  it('says who is connected', async () => {
    const s = unwrap(await backend.vpn.status());
    expect(headline(s)).toBe("Sam's phone is connected to home.");
    expect(headline({ ...s, server: null })).toBe('The home VPN is not set up yet.');
    expect(headline({ ...s, server: { ...s.server!, enabled: false } })).toBe('The home VPN server is off.');
    expect(headline({ ...s, peers: s.peers.map((p) => ({ ...p, connected: true })) })).toBe(
      '2 devices are connected to home.',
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
    expect(await screen.findByRole('heading', { name: "Sam's phone is connected to home." })).toBeTruthy();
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
    expect(await screen.findByRole('heading', { name: 'The home VPN server is off.' })).toBeTruthy();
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
