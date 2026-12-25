import { describe, expect, it } from 'vitest';
import type { ChangeOp, UciSection } from '$api';
import { initialConfigs } from '../../mock/fixtures/uci';
import { removeVlanOps } from '../lan/model';
import { readZones, type Configs } from './model';
import { castOps, readCast } from './reflector';

/** The demo without its Home → Smart home forwarding, as Orbo creates the network (ports.uc). */
function closed(): Configs {
  const c = initialConfigs() as Configs;
  const fw = Object.entries(c.firewall!).filter(
    ([, s]) => !(s['.type'] === 'forwarding' && s.src === 'lan' && s.dest === 'iot'),
  );
  return { ...c, firewall: Object.fromEntries(fw) };
}

function run(c: Configs, ops: ChangeOp[]): Configs {
  const out = JSON.parse(JSON.stringify(c)) as Configs;
  for (const op of ops) {
    if (op.op === 'add')
      (out[op.config] ??= {})[op.name!] = {
        '.anonymous': false,
        '.type': op.type,
        '.name': op.name!,
        '.index': 999,
        ...op.values,
      } as UciSection;
    else if (op.op === 'set') Object.assign(out[op.config]![op.section]!, op.values);
    else if (op.op === 'delete') delete out[op.config]![op.section];
  }
  return out;
}

const ops = (c: Configs, want: Parameters<typeof castOps>[2]) => castOps(c, readZones(c), want);
const read = (c: Configs) => readCast(c, readZones(c));
const ON = { on: true, picked: ['iot'], connect: true };

describe('casting and printers across networks (#362)', () => {
  it('is off at first and suggests Smart home, never Guest, never an uplink', () => {
    const s = read(closed());
    expect(s).toMatchObject({ on: false, picked: ['iot'], connect: true });
    expect(s.nets.map((n) => [n.id, n.linked])).toEqual([
      ['guest', false],
      ['iot', false],
    ]);
    const c = closed();
    delete c.network!.iot;
    expect(read(c).picked).toEqual([]);
  });

  it('on: the setting, mDNS in from Smart home, and Home → Smart home only', () => {
    const c = closed();
    const o = ops(c, ON);
    expect(o).toEqual([
      {
        op: 'add',
        config: 'orbo',
        type: 'mdns',
        name: 'mdns',
        values: { reflect: '1', network: ['lan', 'iot'] },
      },
      {
        op: 'add',
        config: 'firewall',
        type: 'rule',
        name: 'orbo_mdns_iot',
        values: { name: 'Allow-iot-mDNS', src: 'iot', proto: 'udp', dest_port: '5353', target: 'ACCEPT' },
      },
      {
        op: 'add',
        config: 'firewall',
        type: 'forwarding',
        name: 'orbo_mdns_iot_fwd',
        values: { src: 'lan', dest: 'iot' },
      },
    ]);
    const next = run(c, o);
    expect(read(next)).toMatchObject({ on: true, picked: ['iot'], connect: true });
    expect(ops(next, ON)).toEqual([]);
  });

  it('adds no forwarding when Home already reaches it, and leaves that one alone', () => {
    const c = initialConfigs() as Configs;
    expect(read(c).nets.find((n) => n.id === 'iot')!.linked).toBe(true);
    const next = run(c, ops(c, ON));
    expect(Object.keys(next.firewall!).filter((n) => n.startsWith('orbo_mdns_'))).toEqual(['orbo_mdns_iot']);
    const off = run(next, ops(next, { ...ON, on: false }));
    expect(off.firewall).toEqual(c.firewall);
    expect(off.orbo!.mdns).toMatchObject({ reflect: '0', network: ['lan', 'iot'] });
  });

  it('off, another network, or no connection: what is no longer needed goes', () => {
    const c = closed();
    const on = run(c, ops(c, ON));
    expect(run(on, ops(on, { ...ON, on: false })).firewall).toEqual(c.firewall);
    const own = (x: Configs) => Object.keys(x.firewall!).filter((n) => n.startsWith('orbo_mdns_'));
    expect(own(run(on, ops(on, { ...ON, connect: false })))).toEqual(['orbo_mdns_iot']);
    expect(own(run(on, ops(on, { ...ON, picked: ['guest'] })))).toEqual([
      'orbo_mdns_guest',
      'orbo_mdns_guest_fwd',
    ]);
    expect(ops(on, { ...ON, picked: [] })).toEqual([]);
    expect(ops(c, { ...ON, on: false })).toEqual([]);
  });

  it('never offers a network of a zone that faces the internet, even when it is in the list', () => {
    const c = closed();
    c.orbo!.mdns = {
      '.anonymous': false,
      '.type': 'mdns',
      '.name': 'mdns',
      '.index': 99,
      reflect: '1',
      network: ['lan', 'wan', 'iot'],
    };
    const s = read(c);
    expect(s.picked).toEqual(['iot']);
    expect(s.nets.some((n) => n.zone.internet)).toBe(false);
  });

  it('removing a VLAN takes it out; with Home alone it is off', () => {
    const c = closed();
    c.orbo!.mdns = {
      '.anonymous': false,
      '.type': 'mdns',
      '.name': 'mdns',
      '.index': 99,
      reflect: '1',
      network: ['lan', 'vlan20'],
    };
    expect(removeVlanOps(c, 20)).toContainEqual({
      op: 'set',
      config: 'orbo',
      section: 'mdns',
      values: { network: ['lan'], reflect: '0' },
    });
  });
});
