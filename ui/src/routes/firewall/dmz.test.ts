import { describe, expect, it } from 'vitest';
import type { UciSection } from '$api';
import { initialConfigs } from '../../mock/fixtures/uci';
import { dmzOps, dmzTakes, orderBeforeDmz, readDmz } from './dmz';
import { readForwards } from './forwards';
import { readZones, type Configs } from './model';

const demo = (): Configs => initialConfigs();

function withSection(c: Configs, name: string, s: Record<string, string>): Configs {
  const fw = { ...c.firewall };
  fw[name] = { '.anonymous': false, '.type': 'redirect', '.name': name, '.index': 999, ...s } as UciSection;
  return { ...c, firewall: fw };
}

describe('DMZ', () => {
  it('has none in the demo, and port forwards are not one', () => {
    const c = demo();
    expect(readDmz(c, readZones(c))).toBeNull();
  });

  it('turns on with a new orbo_dmz redirect, LuCI style', () => {
    const c = demo();
    const z = readZones(c);
    expect(dmzOps(c, z, null, { on: true, ip: '192.168.1.38' })).toEqual([
      {
        op: 'add',
        config: 'firewall',
        type: 'redirect',
        name: 'orbo_dmz',
        values: {
          name: 'DMZ',
          src: 'wan',
          proto: 'all',
          dest: 'lan',
          dest_ip: '192.168.1.38',
          target: 'DNAT',
        },
      },
    ]);
    expect(dmzOps(c, z, null, { on: true, ip: '' })).toEqual([]);
    expect(dmzOps(c, z, null, { on: false, ip: '192.168.1.38' })).toEqual([]);
  });

  it('edits one made in LuCI in place and remembers the device when off', () => {
    const c = withSection(demo(), 'cfg_dmz', {
      src: 'wan',
      proto: 'all',
      dest_ip: '192.168.1.38',
      dest: 'lan',
      enabled: '0',
      name: 'Xbox DMZ',
    });
    const z = readZones(c);
    const d = readDmz(c, z)!;
    expect(d).toEqual({ section: 'cfg_dmz', enabled: false, destIp: '192.168.1.38', src: 'wan' });
    expect(readForwards(c, z)).toHaveLength(3);
    expect(dmzOps(c, z, d, { on: true, ip: '192.168.1.38' })).toEqual([
      { op: 'delete', config: 'firewall', section: 'cfg_dmz', options: ['enabled'] },
    ]);
    expect(dmzOps(c, z, d, { on: true, ip: '192.168.30.21' })).toEqual([
      {
        op: 'set',
        config: 'firewall',
        section: 'cfg_dmz',
        values: { dest_ip: '192.168.30.21', dest: 'iot' },
      },
      { op: 'delete', config: 'firewall', section: 'cfg_dmz', options: ['enabled'] },
    ]);
    const live = { ...d, enabled: true };
    expect(dmzOps(c, z, live, { on: false, ip: '' })).toEqual([
      { op: 'set', config: 'firewall', section: 'cfg_dmz', values: { enabled: '0' } },
    ]);
    expect(dmzOps(c, z, d, { on: false, ip: '' })).toEqual([]);
  });

  it("names the router's own services a DMZ would take", () => {
    expect(dmzTakes(demo())).toEqual(['Allow-Orbo-VPN']);
  });

  it('keeps a new port forward before the DMZ', () => {
    const c = demo();
    const z = readZones(c);
    const fwds = readForwards(c, z).map((f) => f.section);
    expect(orderBeforeDmz(c, z, fwds, 'orbo_pf_x')).toBeNull();
    const d = withSection(c, 'orbo_dmz', { src: 'wan', proto: 'all', dest_ip: '192.168.1.38' });
    expect(orderBeforeDmz(d, z, fwds, 'orbo_pf_x')).toEqual({
      op: 'order',
      config: 'firewall',
      sections: [...fwds, 'orbo_pf_x'],
    });
  });
});
