// switch mode (#401) in the mock: the demo switch, its proposal, the wizard's switch plan and the roles.
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import type { PortRole, PortRoles } from '../api/types';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';

let clock: ManualClock;
let b: MockBackend;
const login = async () => unwrap(await b.session.login('root', 'anything'));
const roles = async () => unwrap(await b.ports.getRoles()).roles;
const vlan = async (vid: string) =>
  Object.values(unwrap(await b.uci.get('network'))).find(
    (s) => s['.type'] === 'bridge-vlan' && s.vlan === vid,
  )?.ports;

async function keep() {
  unwrap(await b.apply.apply());
  clock.advance(6000);
  unwrap(await b.apply.keep());
}

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  await login();
});
afterEach(() => b.demo.reset());

describe('a switch from the box', () => {
  beforeEach(async () => {
    b.demo.switchScenario({ ports: 28, setUp: false });
    await login();
  });

  it('is proposed switch mode, without the Internet, LAN and Wi-Fi steps', async () => {
    const s = unwrap(await b.wizard.status());
    expect(s).toMatchObject({ configured: false, switch: true, radios: [] });
    expect(s.steps).toEqual(['welcome', 'admin', 'ports', 'system', 'review']);
    expect(unwrap(await b.ports.list())).toHaveLength(28);
  });

  it('becomes one: address from the main router, no DHCP server, VLANs per port on its own bridge', async () => {
    const plan = unwrap(await b.wizard.defaults());
    plan.admin.password = 'a-long-password';
    plan.internet = { mode: 'switch', uplinks: [] };
    Object.assign(plan.ports!.roles, { lan1: 'trunk', lan9: 'guest', lan12: 'iot', lan28: 'off' });
    const v = unwrap(await b.wizard.validate(plan));
    expect(v.errors).toEqual([]);
    expect(v.reconnect).toMatchObject({ bridge: 'on', satellite: true, switch: true });
    unwrap(await b.wizard.stage(plan));
    await keep();
    expect(unwrap(await b.mesh.status()).role).toBe('switch');
    expect(await vlan('40')).toEqual(['lan1:t', 'lan9:u*']);
    expect(await vlan('30')).toEqual(['lan1:t', 'lan12:u*']);
    expect(await vlan('1')).toHaveLength(25);
    const net = unwrap(await b.uci.get('network'));
    expect(net.satellite).toMatchObject({ proto: 'dhcp', device: 'switch.1' });
    expect(net.wan).toBeUndefined();
    expect(unwrap(await b.uci.get('dhcp')).lan).toMatchObject({ ignore: '1', dhcpv4: 'disabled' });
    expect(unwrap(await b.wizard.defaults()).internet).toEqual({ mode: 'switch', uplinks: [] });
  });
});

describe('ports of a switch', () => {
  beforeEach(async () => {
    b.demo.switchScenario();
    await login();
  });

  it('lists 52 ports with the main router, counters and Home suggested', async () => {
    const list = unwrap(await b.ports.list());
    expect(list).toHaveLength(52);
    expect(list.filter((p) => p.uplink).map((p) => [p.label, p.role])).toEqual([['1', 'trunk']]);
    expect(new Set(list.map((p) => p.suggested))).toEqual(new Set(['lan']));
    expect(list[2]!.tx_bytes).toBeGreaterThan(0);
  });

  it('refuses what cuts the switch off, and rolls a move of the own port back', async () => {
    const now = await roles();
    const refused = async (r: PortRoles) => {
      const x = await b.ports.setRoles(r);
      return x.ok ? undefined : x.error.fields;
    };
    expect(await refused({ ...now, lan3: 'off' })).toEqual({ roles: 'request-port' });
    expect(await refused({ ...now, lan4: 'wan' })).toEqual({ 'roles.lan4': 'bad-value' });
    const none = Object.fromEntries(Object.keys(now).map((d) => [d, 'iot' as PortRole]));
    expect(await refused(none)).toEqual({ roles: 'no-home' });

    unwrap(await b.ports.setRoles({ ...now, lan3: 'guest' }));
    unwrap(await b.apply.apply());
    expect((await roles()).lan3).toBe('guest');
    clock.advance(70_000);
    expect(unwrap(await b.apply.status()).last).toMatchObject({ outcome: 'rolled-back' });
    // The switch runs the old roles; the change is only staged again.
    unwrap(await b.apply.discard());
    expect(await roles()).toEqual(now);
  });
});

it('the demo home can be a switch and a router again', async () => {
  const before = unwrap(await b.uci.get('network'));
  const plan = unwrap(await b.wizard.defaults());
  plan.internet = { mode: 'switch', uplinks: [] };
  plan.ports!.roles = { wan: 'trunk', lan1: 'lan', lan2: 'lan', lan3: 'trunk', lan4: 'iot', lan5: 'guest' };
  unwrap(await b.wizard.stage(plan));
  await keep();
  expect(await roles()).toEqual(plan.ports!.roles);
  expect(unwrap(await b.uci.get('network')).wan!.disabled).toBe('1');

  const back = unwrap(await b.wizard.defaults());
  back.internet = { mode: 'single', uplinks: [{ interface: 'wan', proto: 'dhcp' }] };
  back.ports!.roles = { ...back.ports!.roles, wan: 'wan', lan3: 'lan' };
  unwrap(await b.wizard.stage(back));
  await keep();
  expect(unwrap(await b.mesh.status()).role).toBe('off');
  expect(await vlan('40')).toEqual(['lan5:u*']);
  expect(unwrap(await b.uci.get('network')).lan!.ipaddr).toBe(before.lan!.ipaddr);
});
