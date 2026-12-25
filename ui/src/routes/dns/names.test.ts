import { describe, expect, it } from 'vitest';
import type { Client, DhcpLease, UciSection } from '$api';
import type { Configs } from './model';
import {
  addressOf,
  fixedDevices,
  givenNames,
  isBroken,
  localNames,
  preview,
  removeName,
  saveName,
  slug,
  targets,
  type NameForm,
} from './names';

let index = 0;
const sec = (type: string, name: string, v: Record<string, string | string[]> = {}): UciSection =>
  ({ '.type': type, '.name': name, '.anonymous': false, '.index': index++, ...v }) as UciSection;

const config = (extra: UciSection[] = [], main: Record<string, string | string[]> = {}): Configs => ({
  system: { s: sec('system', 's', { hostname: 'Orbo' }) },
  dhcp: Object.fromEntries(
    [
      sec('dnsmasq', 'd', { domain: 'lan', local: '/lan/', expandhosts: '1', ...main }),
      sec('host', 'h1', { name: 'nas', mac: '00:11:22:33:44:55', ip: '192.168.1.10' }),
      sec('host', 'h2', { name: 'cam', mac: '00:11:22:33:44:56', ip: '192.168.1.11' }),
      sec('host', 'h3', { mac: '00:11:22:33:44:57', ip: '192.168.1.12' }),
      ...extra,
    ].map((s) => [s['.name'], s]),
  ),
});
const LEASES: DhcpLease[] = [
  { expires: 1, macaddr: '00:11:22:33:44:55', hostname: 'nas', ipaddr: '192.168.1.10' },
  { expires: 1, macaddr: '00:11:22:33:44:99', hostname: 'Tablet', ipaddr: '192.168.1.150' },
];
const save = (cfg: Configs, form: Partial<NameForm>, section?: string) =>
  saveName(
    cfg,
    givenNames(cfg, LEASES),
    { name: 'printer', kind: 'address', value: '192.168.1.20', ...form },
    section ? localNames(cfg).find((n) => n.section === section)! : null,
  );
const code = (r: ReturnType<typeof save>) => (r.ok ? 'ok' : `${r.error.field}:${r.error.code}`);

describe('addresses', () => {
  it('takes IPv4 and IPv6 a device can have, in their usual form', () => {
    expect(addressOf(' 192.168.1.20 ')).toBe('192.168.1.20');
    expect(addressOf('FD00:0:0::0010')).toBe('fd00::10');
    for (const bad of ['', '192.168.1', '192.168.1.256', '192.168.01.2', '0.0.0.0', '127.0.0.1', '224.0.0.1'])
      expect(addressOf(bad), bad).toBeNull();
    for (const bad of [
      '::',
      '::1',
      'fe80::1',
      'ff02::1',
      '::ffff:1.2.3.4',
      'fd00::1/64',
      'fd00::g',
      '1:2',
      'a]:b',
    ])
      expect(addressOf(bad), bad).toBeNull();
  });
});

describe('adding a name', () => {
  it('writes a domain section, short so it follows the local domain', () => {
    expect(save(config(), {})).toEqual({
      ok: true,
      ops: [
        {
          op: 'add',
          config: 'dhcp',
          type: 'domain',
          name: 'orbo_name_printer',
          values: { name: 'printer', ip: '192.168.1.20' },
        },
      ],
    });
  });

  it('writes the full name when dnsmasq does not expand names, or the name has dots', () => {
    const plain = save(config([], { expandhosts: '0' }), {});
    expect(plain.ok && plain.ops[0]).toMatchObject({ values: { name: 'printer.lan' } });
    const sub = save(config(), { name: 'Photos.NAS.lan.' });
    expect(sub.ok && sub.ops[0]).toMatchObject({
      name: 'orbo_name_photos_nas',
      values: { name: 'photos.nas.lan' },
    });
  });

  it('writes an alias with full names', () => {
    const r = save(config(), { name: 'files', kind: 'alias', value: 'nas.lan' });
    expect(r.ok && r.ops[0]).toMatchObject({
      type: 'cname',
      values: { cname: 'files.lan', target: 'nas.lan' },
    });
  });

  it('refuses bad names and addresses', () => {
    for (const name of ['', 'a b', '-nas', 'nas-', 'n_as', 'é', 'x'.repeat(64)])
      expect(code(save(config(), { name })), name).toBe('name:name');
    expect(code(save(config(), { name: 'google.com' }))).toBe('name:dots');
    expect(code(save(config(), { value: 'nope' }))).toBe('value:address');
    expect(preview('NAS', config())).toBe('nas.lan');
    expect(preview('google.com', config())).toBeNull();
  });

  it("never takes the router's own name", () => {
    expect(code(save(config(), { name: 'orbo' }))).toBe('name:router');
    expect(code(save(config(), { name: 'orbo.lan', value: 'fd00::1' }))).toBe('name:router');
    expect(code(save(config(), { name: 'localhost' }))).toBe('name:router');
  });

  it('refuses duplicates and clashes, one IPv4 and one IPv6 address per name', () => {
    const cfg = config([sec('domain', 'c1', { name: 'printer', ip: '192.168.1.20' })]);
    expect(code(save(cfg, { value: '192.168.1.21' }))).toBe('name:exists');
    expect(code(save(cfg, { value: 'fd00::20' }))).toBe('ok');
    expect(code(save(cfg, { kind: 'alias', value: 'nas.lan' }))).toBe('name:exists');
    expect(code(save(cfg, { name: 'tablet' }))).toBe('name:taken');
    expect(code(save(cfg, { name: 'nas', value: '192.168.1.10' }))).toBe('name:works');
    // "cam" has a fixed address but no lease: dnsmasq does not answer it, so naming it helps.
    expect(code(save(cfg, { name: 'cam', value: '192.168.1.11' }))).toBe('ok');
    expect(code(save(cfg, { name: 'cam', value: '192.168.1.99' }))).toBe('name:taken');
    const rec = config([sec('hostrecord', 'r', { name: ['wiki'], ip: '192.168.1.30' })], {
      address: ['/git.lan/10.0.0.1'],
    });
    expect(code(save(rec, { name: 'wiki' }))).toBe('name:taken');
    expect(code(save(rec, { name: 'git' }))).toBe('name:taken');
  });

  it('refuses an alias to an unknown name, to itself or to another alias', () => {
    const cfg = config([sec('cname', 'c1', { cname: 'files.lan', target: 'nas.lan' })]);
    for (const value of ['', 'nothing.lan', 'printer.lan', 'files.lan'])
      expect(code(save(cfg, { kind: 'alias', value })), value).toBe('value:target');
    expect(targets(localNames(cfg), givenNames(cfg, LEASES))).toEqual([
      'cam.lan',
      'nas.lan',
      'orbo.lan',
      'tablet.lan',
    ]);
  });
});

describe('sections made in LuCI', () => {
  const luci = () =>
    config([
      sec('domain', 'cfg1', { name: 'web.example.org', ip: '192.168.1.40', comments: 'keep' }),
      sec('domain', 'cfg2', { name: 'a b', ip: '192.168.1.41' }),
      sec('cname', 'cfg3', { cname: '*.dev.lan', target: 'nas.lan' }),
      sec('cname', 'cfg4', { cname: 'old.lan', target: 'gone.lan' }),
      sec('cname', 'cfg5', { cname: 'www.lan', target: 'web.example.org' }),
    ]);

  it('shows them all; the ones the form cannot hold are read-only', () => {
    const cfg = luci();
    const own = localNames(cfg);
    expect(own.map((o) => [o.names.join(), o.editable])).toEqual([
      ['web.example.org', true],
      ['a.lan,b.lan', false],
      ['*.dev.lan', false],
      ['old.lan', true],
      ['www.lan', true],
    ]);
    expect(own.filter((o) => isBroken(o, own, givenNames(cfg, LEASES))).map((o) => o.section)).toEqual([
      'cfg4',
    ]);
  });

  it('writes only what changed', () => {
    const cfg = luci();
    expect(save(cfg, { name: 'web.example.org', value: '192.168.1.42' }, 'cfg1')).toEqual({
      ok: true,
      ops: [{ op: 'set', config: 'dhcp', section: 'cfg1', values: { ip: '192.168.1.42' } }],
    });
    expect(save(cfg, { name: 'web.example.org', value: '192.168.1.40' }, 'cfg1')).toEqual({
      ok: true,
      ops: [],
    });
  });

  it('a rename takes its aliases along; a name an alias needs is not removed', () => {
    const cfg = luci();
    const r = save(cfg, { name: 'web', value: '192.168.1.40' }, 'cfg1');
    expect(r.ok && r.ops).toEqual([
      { op: 'set', config: 'dhcp', section: 'cfg1', values: { name: 'web' } },
      { op: 'set', config: 'dhcp', section: 'cfg5', values: { target: 'web.lan' } },
    ]);
    const own = localNames(cfg);
    const given = givenNames(cfg, LEASES);
    expect(removeName(cfg, given, own[0]!)).toMatchObject({
      ok: false,
      error: { code: 'used', name: 'www.lan' },
    });
    expect(removeName(cfg, given, own[4]!)).toEqual({
      ok: true,
      ops: [{ op: 'delete', config: 'dhcp', section: 'cfg5' }],
    });
  });
});

describe('suggestions', () => {
  it('come from fixed addresses without a name of ours, when the name is free', () => {
    const client = (name: string, ip: string) =>
      ({ name, fixed_ip: ip, ipv4: ip, ipv6: [] }) as unknown as Client;
    const clients = [client('NAS', '192.168.1.10'), client('Télé du salon', '192.168.1.12')];
    const list = fixedDevices(config(), givenNames(config(), LEASES), clients);
    expect(list).toEqual([
      { ip: '192.168.1.10', label: 'NAS' },
      { ip: '192.168.1.11', label: 'cam', suggest: 'cam' },
      { ip: '192.168.1.12', label: 'Télé du salon', suggest: 'tele-du-salon' },
    ]);
    expect(slug("Sam's iPhone!")).toBe('sams-iphone');
  });
});
