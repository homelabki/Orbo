// vpn (#54): orbo.vpn in the mock backend, on the demo home of the VPN board.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { fakeKey, isKey, parseWgQuick } from './vpn';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'anything'));
});

const OFFICE = [
  '[Interface]',
  `PrivateKey = ${fakeKey('c')}`,
  'Address = 10.70.0.2/32',
  'PostUp = echo hi',
  '',
  '[Peer]',
  `PublicKey = ${fakeKey('s')}`,
  'AllowedIPs = 0.0.0.0/0',
  'Endpoint = vpn.provider.example:51820',
].join('\n');

const applyAndKeep = async () => {
  unwrap(await b.apply.apply());
  clock.advance(6000);
  unwrap(await b.apply.keep());
};

describe('orbo.vpn (mock)', () => {
  it('shows the demo home of the VPN board, without private keys', async () => {
    const s = unwrap(await b.vpn.status());
    expect(s.server).toMatchObject({
      interface: 'wg0',
      enabled: true,
      up: true,
      port: 51820,
      address: '10.8.0.1',
      subnet: '10.8.0.0/24',
      endpoint: 'orbo-home.duckdns.org',
    });
    expect(s.peers.map((p) => [p.name, p.address, p.access, p.connected])).toEqual([
      ["Sam's phone", '10.8.0.2', 'full', true],
      ['Travel laptop', '10.8.0.3', 'lan', false],
    ]);
    expect(s.peers[0]!.rx_bytes).toBeGreaterThan(100e6);
    expect(s.clients).toMatchObject([
      {
        id: 'orbo_vpnc1',
        name: 'Office VPN',
        enabled: false,
        up: false,
        endpoint: 'vpn.office.example:51820',
        devices: [{ mac: 'F0:18:98:4C:9E:10', ip: '192.168.1.23', kill_switch: true }],
      },
    ]);
    expect(JSON.stringify(s)).not.toContain('private');
  });

  it('adds a device with a one-time config and stages it as "VPN server"', async () => {
    const r = unwrap(await b.vpn.addPeer({ name: "Sam's tablet" }));
    expect(r.peer).toMatchObject({
      id: 'orbo_peer_3',
      address: '10.8.0.4',
      access: 'full',
      connected: false,
    });
    expect(r.config).toContain('Address = 10.8.0.4/32');
    expect(r.config).toContain('Endpoint = orbo-home.duckdns.org:51820');
    expect(r.config).toContain('AllowedIPs = 0.0.0.0/0, ::/0');
    const priv = /PrivateKey = (\S+)/.exec(r.config)![1]!;
    expect(isKey(priv)).toBe(true);
    expect(r.status.state).toBe('staged');
    const diff = unwrap(await b.apply.diff());
    expect(diff.every((c) => c.label === 'VPN server')).toBe(true);
    expect(JSON.stringify(diff)).not.toContain(priv);
    expect(JSON.stringify(unwrap(await b.uci.get('network')))).not.toContain(priv);

    const home = unwrap(await b.vpn.addPeer({ name: 'Kindle', access: 'lan' }));
    expect(home.config).toContain('AllowedIPs = 10.8.0.0/24, 192.168.1.0/24');

    const bad = await b.vpn.addPeer({ name: '' });
    expect(!bad.ok && bad.error.fields).toEqual({ name: 'bad-value' });
  });

  // vpn screen (#52)
  it('renews a peer key: a new config once, same address and access', async () => {
    const before = unwrap(await b.vpn.status()).peers[1]!;
    const r = unwrap(await b.vpn.renewPeer('orbo_peer_2'));
    expect(r.peer).toMatchObject({
      id: 'orbo_peer_2',
      name: 'Travel laptop',
      address: '10.8.0.3',
      access: 'lan',
    });
    expect(r.peer.public_key).not.toBe(before.public_key);
    expect(r.config).toContain('Address = 10.8.0.3/32');
    expect(r.config).toContain('AllowedIPs = 10.8.0.0/24, 192.168.1.0/24');
    const priv = /PrivateKey = (\S+)/.exec(r.config)![1]!;
    expect(JSON.stringify(unwrap(await b.apply.diff()))).not.toContain(priv);
    expect(unwrap(await b.vpn.status()).peers[1]!.public_key).toBe(r.peer.public_key);
    const bad = await b.vpn.renewPeer('nope');
    expect(!bad.ok && bad.error.kind).toBe('not-found');
  });

  it('renames, switches access and removes peers', async () => {
    unwrap(await b.vpn.updatePeer({ id: 'orbo_peer_2', name: 'Work laptop', access: 'full' }));
    let s = unwrap(await b.vpn.status());
    expect(s.peers[1]).toMatchObject({ name: 'Work laptop', access: 'full' });
    unwrap(await b.vpn.removePeer('orbo_peer_1'));
    s = unwrap(await b.vpn.status());
    expect(s.peers.map((p) => p.id)).toEqual(['orbo_peer_2']);
    const r = await b.vpn.removePeer('orbo_peer_1');
    expect(!r.ok && r.error.kind).toBe('not-found');
  });

  it('turns the server off and validates settings', async () => {
    unwrap(await b.vpn.setServer({ enabled: false }));
    expect(unwrap(await b.vpn.status()).server?.enabled).toBe(false);
    const r = await b.vpn.setServer({ enabled: true, subnet: '192.168.1.0/24', port: 0 });
    expect(!r.ok && r.error.fields).toEqual({ subnet: 'not-allowed', port: 'out-of-range' });
  });

  it('turns Office VPN on with safe apply, then the tunnel is up', async () => {
    unwrap(await b.vpn.updateClient({ id: 'orbo_vpnc1', enabled: true }));
    let c = unwrap(await b.vpn.status()).clients[0]!;
    expect([c.enabled, c.up]).toEqual([true, false]);
    const diff = unwrap(await b.apply.diff());
    expect(diff.some((d) => d.section === 'orbo_vpnc1_kf018984c9e10' && d.option === 'src_mac')).toBe(true);
    expect(diff.some((d) => d.section === 'orbo_vpnc1_tf018984c9e10' && d.value === '1001')).toBe(true);
    await applyAndKeep();
    c = unwrap(await b.vpn.status()).clients[0]!;
    expect([c.up, c.connected]).toEqual([true, true]);
  });

  it('imports a provider config and adds devices from their leases', async () => {
    const bad = await b.vpn.importClient({ name: 'X', config: 'nope' });
    expect(!bad.ok && bad.error.fields).toEqual({
      config: 'bad-value',
      'config.interface': 'required',
      'config.peer': 'required',
    });
    const r = unwrap(await b.vpn.importClient({ name: 'Provider', config: OFFICE, enabled: false }));
    expect(r.client).toMatchObject({
      id: 'orbo_vpnc2',
      endpoint: 'vpn.provider.example:51820',
      enabled: false,
    });
    expect(r.ignored).toEqual(['PostUp']);
    const diff = unwrap(await b.apply.diff());
    expect(diff.find((d) => d.option === 'private_key')?.value).toBe('(hidden)');

    const taken = await b.vpn.updateClient({ id: 'orbo_vpnc2', devices: [{ mac: 'F0:18:98:4C:9E:10' }] });
    expect(!taken.ok && taken.error.fields).toEqual({ 'devices.0.mac': 'exists' });
    unwrap(
      await b.vpn.updateClient({
        id: 'orbo_vpnc2',
        devices: [{ mac: 'a8:5c:2c:71:0b:9e', kill_switch: false }],
      }),
    );
    const c = unwrap(await b.vpn.status()).clients[1]!;
    expect(c.devices).toEqual([{ mac: 'A8:5C:2C:71:0B:9E', ip: '192.168.1.64', kill_switch: false }]);

    unwrap(await b.vpn.removeClient('orbo_vpnc2'));
    expect(unwrap(await b.vpn.status()).clients.map((x) => x.id)).toEqual(['orbo_vpnc1']);
  });

  it('parses wg-quick like the router', () => {
    const r = parseWgQuick(OFFICE);
    expect('conf' in r && r.conf.addresses).toEqual(['10.70.0.2/32']);
    expect(parseWgQuick('')).toEqual({ fields: { config: 'required' } });
  });
});
