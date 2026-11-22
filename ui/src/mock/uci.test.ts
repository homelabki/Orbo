import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock } from './clock';

let b: MockBackend;

beforeEach(async () => {
  b = createMockBackend({ clock: manualClock() });
  unwrap(await b.session.login('root', 'demo'));
});

const fieldsOf = (r: Awaited<ReturnType<MockBackend['apply']['stage']>>) =>
  !r.ok ? r.error.fields : undefined;

describe('staging and validation', () => {
  it('validates all ops and stages nothing if one fails', async () => {
    const r = await b.apply.stage(
      [
        { op: 'set', config: 'system', section: 'cfg00e3e4', values: {} },
        { op: 'set', config: 'wireless', section: 'home_5g', values: { ssid: 'Fine' } },
        { op: 'set', config: 'wireless', section: 'home_2g', values: { key: 'short' } },
      ],
      'Wi-Fi',
    );
    expect(r.ok).toBe(false);
    expect(!r.ok && r.error).toMatchObject({ kind: 'invalid', call: 'orbo.apply.stage' });
    expect(fieldsOf(r)).toMatchObject({ 'wireless.home_2g.key': 'too-short' });
    expect(unwrap(await b.apply.status()).state).toBe('idle');
    expect(unwrap(await b.uci.section('wireless', 'home_5g')).ssid).toBe('Orbo-Home');
  });

  it.each([
    [{ op: 'set', config: 'nope', section: 'x', values: { a: '1' } }, { nope: 'unknown-config' }],
    [{ op: 'set', config: 'network', section: 'nope', values: { a: '1' } }, { 'network.nope': 'not-found' }],
    [
      { op: 'set', config: 'network', section: 'lan', values: { 'bad-name': '1' } },
      { 'network.lan.bad-name': 'invalid-name' },
    ],
    [
      { op: 'set', config: 'network', section: 'lan', values: { ipaddr: '192.168.1.300/24' } },
      { 'network.lan.ipaddr': 'invalid-ip' },
    ],
    [
      { op: 'set', config: 'dhcp', section: 'lan', values: { leasetime: 'forever' } },
      { 'dhcp.lan.leasetime': 'invalid-leasetime' },
    ],
    [
      { op: 'set', config: 'wireless', section: 'home_5g', values: { ssid: 'x'.repeat(33) } },
      { 'wireless.home_5g.ssid': 'too-long' },
    ],
    [
      { op: 'set', config: 'wireless', section: 'radio0', values: { channel: 'twelve' } },
      { 'wireless.radio0.channel': 'invalid-channel' },
    ],
    [
      { op: 'add', config: 'dhcp', type: 'host', values: { mac: 'nope', ip: '192.168.1.99' } },
      { 'dhcp.cfg80f5b7.mac': 'invalid-mac' },
    ],
    [{ op: 'add', config: 'dhcp', type: 'host', name: 'kids_ipad' }, { 'dhcp.kids_ipad': 'exists' }],
    [{ op: 'delete', config: 'firewall', section: 'nope' }, { 'firewall.nope': 'not-found' }],
  ] as const)('rejects %j', async (op, fields) => {
    const r = await b.apply.stage([op as never]);
    const f = fieldsOf(r) ?? {};
    // Anonymous names depend on a hash; compare keys loosely for adds.
    if (op.op === 'add' && !('name' in op)) expect(Object.values(f)).toEqual(Object.values(fields));
    else expect(f).toEqual(fields);
  });

  it('accepts a key change together with turning encryption off', async () => {
    unwrap(
      await b.apply.stage([
        { op: 'set', config: 'wireless', section: 'guest_2g', values: { encryption: 'none', key: '' } },
      ]),
    );
    const s = unwrap(await b.uci.section('wireless', 'guest_2g'));
    expect(s.encryption).toBe('none');
    expect(s.key).toBeUndefined();
  });

  it('add, delete and order are reflected by uci get and diff', async () => {
    unwrap(
      await b.apply.stage(
        [
          {
            op: 'add',
            config: 'dhcp',
            type: 'host',
            values: { name: 'Pixel-8', mac: 'D4:3A:2C:6E:55:18', ip: '192.168.1.61' },
          },
          { op: 'delete', config: 'firewall', section: unwrap(await redirectNamed('Old camera')) },
          { op: 'delete', config: 'dhcp', section: 'lan', options: ['ra'] },
          { op: 'order', config: 'wireless', sections: ['radio2', 'radio1', 'radio0'] },
        ],
        'Housekeeping',
      ),
    );
    const dhcp = unwrap(await b.uci.get('dhcp'));
    const added = Object.values(dhcp).find((s) => s.name === 'Pixel-8')!;
    expect(added['.anonymous']).toBe(true);
    expect(added['.type']).toBe('host');
    expect(dhcp.lan!.ra).toBeUndefined();
    const fw = unwrap(await b.uci.get('firewall'));
    expect(Object.values(fw).some((s) => s.name === 'Old camera')).toBe(false);
    const wl = unwrap(await b.uci.get('wireless'));
    expect(['radio2', 'radio1', 'radio0'].map((n) => wl[n]!['.index'])).toEqual([0, 1, 2]);

    const diff = unwrap(await b.apply.diff());
    expect(diff.every((c) => c.label === 'Housekeeping')).toBe(true);
    expect(diff.map((c) => c.op)).toEqual([
      'add',
      'set',
      'set',
      'set',
      'remove',
      'remove',
      'order',
      'order',
      'order',
    ]);
    expect(unwrap(await b.apply.status()).changes).toBe(diff.length);

    unwrap(await b.apply.discard());
    expect(Object.values(unwrap(await b.uci.get('dhcp'))).some((s) => s.name === 'Pixel-8')).toBe(false);
    expect(unwrap(await b.uci.section('dhcp', 'lan')).ra).toBe('server');
  });

  it('later stages build on earlier ones', async () => {
    unwrap(
      await b.apply.stage([
        { op: 'add', config: 'network', type: 'interface', name: 'vpn', values: { proto: 'none' } },
      ]),
    );
    unwrap(
      await b.apply.stage([{ op: 'set', config: 'network', section: 'vpn', values: { proto: 'wireguard' } }]),
    );
    expect(unwrap(await b.uci.section('network', 'vpn')).proto).toBe('wireguard');
  });

  it('unknown configs and sections are not-found', async () => {
    const c = await b.uci.get('luci');
    expect(!c.ok && c.error.kind).toBe('not-found');
    const s = await b.uci.section('network', 'nope');
    expect(!s.ok && s.error.kind).toBe('not-found');
  });

  async function redirectNamed(name: string) {
    const fw = await b.uci.get('firewall');
    if (!fw.ok) return fw;
    return { ok: true as const, data: Object.values(fw.data).find((s) => s.name === name)!['.name'] };
  }
});
