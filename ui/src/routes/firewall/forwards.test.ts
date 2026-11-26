import { describe, expect, it } from 'vitest';
import type { UciSection } from '$api';
import { initialConfigs } from '../../mock/fixtures/uci';
import {
  addOps,
  conflict,
  conflictText,
  draftOf,
  editOps,
  parsePorts,
  portList,
  protoLabel,
  protosOf,
  readDevices,
  readForwards,
  removeOps,
  sectionName,
  toggleOps,
  validate,
  type Draft,
} from './forwards';
import { readZones, type Configs } from './model';

const demo = (): Configs => initialConfigs();
const zonesOf = (c: Configs) => readZones(c);
const byName = (c: Configs, name: string) => readForwards(c, zonesOf(c)).find((f) => f.name === name)!;
const draft = (o: Partial<Draft> = {}): Draft => ({
  name: 'Game server',
  proto: 'udp',
  ext: '27015',
  destIp: '192.168.1.38',
  destPort: '',
  enabled: true,
  ...o,
});

function withSection(c: Configs, name: string, s: Record<string, string | string[]>): Configs {
  const fw = { ...c.firewall };
  fw[name] = { '.anonymous': false, '.type': 'redirect', '.name': name, '.index': 999, ...s } as UciSection;
  return { ...c, firewall: fw };
}

describe('reading port forwards', () => {
  it('lists the demo forwards with their state, protocol and destination', () => {
    const c = demo();
    expect(
      readForwards(c, zonesOf(c)).map((f) => [
        f.name,
        f.enabled,
        protoLabel(f.protos),
        f.ext,
        f.destIp,
        f.destPort,
      ]),
    ).toEqual([
      ['Minecraft server', true, 'TCP', '25565', '192.168.1.15', '25565'],
      ['NAS photos', true, 'TCP', '443', '192.168.1.10', '5001'],
      ['Old camera', false, 'TCP', '8080', '192.168.1.90', '80'],
    ]);
  });

  it('leaves out a DMZ, other targets and redirects from a local zone', () => {
    let c = withSection(demo(), 'dmz', { src: 'wan', proto: 'all', dest_ip: '192.168.1.38', target: 'DNAT' });
    c = withSection(c, 'snat', { src: 'wan', src_dport: '1', dest_ip: '192.168.1.2', target: 'SNAT' });
    c = withSection(c, 'dns', { src: 'lan', src_dport: '53', dest_port: '5353', target: 'DNAT' });
    expect(readForwards(c, zonesOf(c))).toHaveLength(3);
  });

  it('reads fw4 protocol spellings', () => {
    const s = (proto?: string | string[]) => ({ proto }) as unknown as UciSection;
    expect(protosOf(s('tcpudp'))).toEqual(['tcp', 'udp']);
    expect(protosOf(s(['tcp', 'udp']))).toEqual(['tcp', 'udp']);
    expect(protosOf(s('tcp udp'))).toEqual(['tcp', 'udp']);
    expect(protosOf(s())).toEqual(['tcp', 'udp']);
    expect(protoLabel(['tcp', 'udp'])).toBe('TCP/UDP');
    expect(protoLabel(['icmp'])).toBe('ICMP');
  });

  it('parses ports and ranges', () => {
    expect(parsePorts('80')).toEqual([80, 80]);
    expect(parsePorts('8000-8010')).toEqual([8000, 8010]);
    expect(parsePorts('8000:8010')).toEqual([8000, 8010]);
    expect(parsePorts('0')).toBeNull();
    expect(parsePorts('65536')).toBeNull();
    expect(parsePorts('10-5')).toBeNull();
    expect(parsePorts('http')).toBeNull();
    expect(portList('53 67, 8000-8010 x')).toEqual([
      [53, 53],
      [67, 67],
      [8000, 8010],
    ]);
  });
});

describe('devices', () => {
  it('merges fixed addresses, leases and hints on local networks', () => {
    const c = demo();
    const d = readDevices(
      c,
      zonesOf(c),
      [{ expires: 100, hostname: 'Xbox', macaddr: '7C:ED:8D:4A:77:10', ipaddr: '192.168.1.38' }],
      { 'AA:BB:CC:00:00:01': { name: 'remote', ipaddrs: ['203.0.113.9'] } },
    );
    const nas = d.find((x) => x.ip === '192.168.1.10')!;
    expect(nas).toMatchObject({ name: 'nas', fixed: true, online: false });
    expect(d.find((x) => x.ip === '192.168.1.38')).toMatchObject({
      name: 'Xbox',
      online: true,
      fixed: false,
    });
    expect(d.some((x) => x.ip === '203.0.113.9')).toBe(false);
  });
});

describe('validation', () => {
  const z = zonesOf(demo());
  it('accepts a complete forward', () => {
    expect(validate(draft(), z)).toEqual({});
    expect(validate(draft({ ext: '8000-8010', destPort: '9000-9010' }), z)).toEqual({});
    expect(validate(draft({ ext: '8000-8010', destPort: '9000' }), z)).toEqual({});
  });
  it('names the field that is wrong', () => {
    expect(validate(draft({ name: ' ', ext: '', destIp: '' }), z)).toEqual({
      name: 'required',
      ext: 'required',
      destIp: 'device',
    });
    expect(validate(draft({ ext: '70000', destIp: '192.168.1', destPort: 'x' }), z)).toEqual({
      ext: 'port',
      destIp: 'ip',
      destPort: 'port',
    });
    expect(validate(draft({ destIp: '10.9.9.9' }), z).destIp).toBe('local');
    expect(validate(draft({ ext: '8000-8010', destPort: '9000-9001' }), z).destPort).toBe('range');
  });
});

describe('conflicts', () => {
  const c = demo();
  const z = zonesOf(c);
  it('refuses a port another enabled forward uses', () => {
    const k = conflict(c, z, { src: 'wan', protos: ['tcp'], ext: '440-450' });
    expect(k).toEqual({ kind: 'forward', name: 'NAS photos', proto: 'TCP', ports: '443' });
    expect(conflictText(k!)).toContain('turn “NAS photos” off');
  });
  it('ignores the forward itself, disabled ones and other protocols', () => {
    const nas = byName(c, 'NAS photos');
    expect(conflict(c, z, { src: 'wan', protos: ['tcp'], ext: '443' }, nas.section)).toBeNull();
    expect(conflict(c, z, { src: 'wan', protos: ['tcp'], ext: '8080' })).toBeNull();
    expect(conflict(c, z, { src: 'wan', protos: ['udp'], ext: '443' })).toBeNull();
  });
  it("refuses a port the router answers from the internet (the VPN server's)", () => {
    expect(conflict(c, z, { src: 'wan', protos: ['tcp', 'udp'], ext: '51820' })).toEqual({
      kind: 'service',
      name: 'Allow-Orbo-VPN',
      proto: 'UDP',
      ports: '51820',
    });
    expect(conflict(c, z, { src: 'wan', protos: ['tcp'], ext: '51820' })).toBeNull();
    expect(conflict(c, z, { src: 'wan', protos: ['udp'], ext: '68' })?.name).toBe('Allow-DHCP-Renew');
  });
});

describe('ops', () => {
  it('adds an orbo_pf_ section from the internet with DNAT', () => {
    const c = demo();
    expect(addOps(c, zonesOf(c), draft({ proto: 'tcpudp', enabled: false }))).toEqual([
      {
        op: 'add',
        config: 'firewall',
        type: 'redirect',
        name: 'orbo_pf_game_server',
        values: {
          name: 'Game server',
          proto: ['tcp', 'udp'],
          src_dport: '27015',
          dest: 'lan',
          dest_ip: '192.168.1.38',
          dest_port: '27015',
          src: 'wan',
          target: 'DNAT',
          enabled: '0',
        },
      },
    ]);
    const taken = withSection(c, 'orbo_pf_game_server', {});
    expect(sectionName(taken, 'Game server')).toBe('orbo_pf_game_server_2');
    expect(sectionName(c, '!!!')).toBe('orbo_pf_forward');
  });

  it('edits only what changed and keeps the options LuCI wrote', () => {
    let c = withSection(demo(), 'luci_fw', {
      name: 'Camera',
      src: 'wan',
      src_dport: '8443',
      dest_ip: '192.168.1.90',
      reflection: '0',
      src_ip: '198.51.100.7',
    });
    const z = zonesOf(c);
    const f = byName(c, 'Camera');
    expect(f).toMatchObject({ proto: 'tcpudp', destPort: '8443' });
    expect(editOps(c, z, f, draftOf(f))).toEqual([]);
    expect(editOps(c, z, f, { ...draftOf(f), destIp: '192.168.1.91', proto: 'tcp' })).toEqual([
      {
        op: 'set',
        config: 'firewall',
        section: 'luci_fw',
        values: { proto: 'tcp', dest_ip: '192.168.1.91' },
      },
    ]);
    c = withSection(c, 'icmp_fw', {
      name: 'Odd',
      src: 'wan',
      proto: 'icmp',
      src_dport: '1',
      dest_ip: '192.168.1.9',
    });
    const odd = byName(c, 'Odd');
    expect(odd.proto).toBeNull();
    expect(editOps(c, zonesOf(c), odd, { ...draftOf(odd), name: 'Odd one' })).toEqual([
      { op: 'set', config: 'firewall', section: 'icmp_fw', values: { name: 'Odd one' } },
    ]);
  });

  it('turns forwards on and off as LuCI does, and deletes them', () => {
    const c = demo();
    const cam = byName(c, 'Old camera');
    const mc = byName(c, 'Minecraft server');
    expect(toggleOps(cam, true)).toEqual([
      { op: 'delete', config: 'firewall', section: cam.section, options: ['enabled'] },
    ]);
    expect(toggleOps(mc, false)).toEqual([
      { op: 'set', config: 'firewall', section: mc.section, values: { enabled: '0' } },
    ]);
    expect(toggleOps(mc, true)).toEqual([]);
    expect(editOps(c, zonesOf(c), cam, { ...draftOf(cam), enabled: true })).toEqual(toggleOps(cam, true));
    expect(removeOps(mc)).toEqual([{ op: 'delete', config: 'firewall', section: mc.section }]);
  });
});
