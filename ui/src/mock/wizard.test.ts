// v0.2 First run: the mock `wizard`, `ports` and `wan` namespaces (docs/api.md).
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import type { ChangeOp, WizardPlan } from '../api/types';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { WIFI_PASSWORD } from './fixtures';
import { routerFeatures } from './wizard';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'anything'));
});

const defaults = async () => unwrap(await b.wizard.defaults());

describe('wizard.status', () => {
  it('reports the demo router as set up, with 8 steps and 3 radios', async () => {
    const s = unwrap(await b.wizard.status());
    expect(s).toMatchObject({ configured: true, password_set: true, pending: false });
    expect(s.steps).toEqual(['welcome', 'admin', 'ports', 'internet', 'lan', 'wifi', 'system', 'review']);
    expect(s.radios.map((r) => r.band)).toEqual(['2g', '5g', '6g']);
  });

  it('looks like a fresh install after demo.firstRun', async () => {
    b.demo.firstRun();
    expect(unwrap(await b.wizard.status())).toMatchObject({ configured: false, password_set: false });
  });
});

describe('wizard.defaults and validate', () => {
  it('reads the demo home back as a plan that changes nothing', async () => {
    const plan = await defaults();
    expect(plan.ports?.roles).toEqual({
      wan: 'wan',
      lan1: 'wan2',
      lan2: 'lan',
      lan3: 'lan',
      lan4: 'iot',
      lan5: 'guest',
    });
    expect(plan.internet).toMatchObject({
      mode: 'dual',
      uplinks: [
        { interface: 'wan', name: 'Fiber', proto: 'dhcp' },
        { interface: 'wan2', name: 'Cable', proto: 'dhcp' },
      ],
      dual: { policy: 'failover', track_ip: ['1.1.1.1', '9.9.9.9'], interval: 5, down: 3 },
    });
    expect(plan.lan).toMatchObject({
      address: '192.168.1.1',
      mask: 24,
      dhcp: { start: '192.168.1.100', end: '192.168.1.250', leasetime: 12 },
      domain: 'home.lan',
      dns: { mode: 'encrypted' },
    });
    const home = plan.wifi?.networks.find((n) => n.network === 'lan');
    expect(home).toMatchObject({ ssid: 'Orbo-Home', key: WIFI_PASSWORD, bands: ['2g', '5g', '6g'] });
    expect(plan.wifi?.networks.map((n) => n.ssid)).toEqual(['Orbo-Home', 'Orbo-Guest', 'Orbo-IoT']);
    expect(plan.system).toEqual({
      hostname: 'orbo-home',
      zonename: 'Europe/Paris',
      update_check: false,
      theme: 'system',
    });
    expect(plan.admin.password).toBeUndefined();

    const v = unwrap(await b.wizard.validate(plan));
    expect(v).toMatchObject({ valid: true, errors: [], warnings: [], changes: [] });
    expect(v.reconnect).toBeUndefined();
  });

  it('maps errors to steps and plan fields', async () => {
    const plan = await defaults();
    plan.lan!.dhcp.end = '192.168.2.10';
    plan.wifi!.networks[0]!.key = 'short';
    plan.admin.ssh = { key_only: true, keys: [] };
    plan.system.hostname = 'not a name';
    const v = unwrap(await b.wizard.validate(plan));
    expect(v.valid).toBe(false);
    expect(v.changes).toEqual([]);
    expect(v.errors).toEqual(
      expect.arrayContaining([
        {
          step: 'lan',
          field: 'lan.dhcp.end',
          code: 'outside-subnet',
          params: { min: '192.168.1.1', max: '192.168.1.254' },
        },
        { step: 'wifi', field: 'wifi.networks.0.key', code: 'too-short' },
        { step: 'admin', field: 'admin.ssh.keys', code: 'no-key' },
        { step: 'system', field: 'system.hostname', code: 'bad-value' },
      ]),
    );
  });

  it('needs a password on a fresh install, and at least 10 characters', async () => {
    b.demo.firstRun();
    const plan = await defaults();
    let v = unwrap(await b.wizard.validate(plan));
    expect(v.errors).toContainEqual({ step: 'admin', field: 'admin.password', code: 'required' });
    plan.admin.password = 'short';
    v = unwrap(await b.wizard.validate(plan));
    expect(v.errors).toContainEqual({
      step: 'admin',
      field: 'admin.password',
      code: 'too-short',
      params: { min: 10 },
    });
    plan.admin.password = 'copper-lantern-river-42';
    expect(unwrap(await b.wizard.validate(plan)).valid).toBe(true);
  });

  it('checks SSH keys', async () => {
    const plan = await defaults();
    plan.admin.ssh = {
      key_only: true,
      keys: [
        'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKq7hX2vN0bRmWfT3pLc8yJ4sQe9uD1aZ5oG6iH0kM2E sam@laptop',
        'nope',
      ],
    };
    const v = unwrap(await b.wizard.validate(plan));
    expect(v.errors).toEqual([{ step: 'admin', field: 'admin.ssh.keys.1', code: 'bad-key' }]);
  });

  it("guards the browser's port: a warning when it leaves Home, an error when turned off", async () => {
    const plan = await defaults();
    plan.ports!.roles.lan2 = 'guest';
    let v = unwrap(await b.wizard.validate(plan));
    expect(v.valid).toBe(true);
    expect(v.warnings).toContainEqual({ step: 'ports', field: 'ports.roles.lan2', code: 'request-port' });
    plan.ports!.roles.lan2 = 'off';
    v = unwrap(await b.wizard.validate(plan));
    expect(v.errors).toContainEqual({ step: 'ports', field: 'ports.roles.lan2', code: 'request-port' });
  });

  it('previews the UCI changes and the reconnect guide', async () => {
    const plan = await defaults();
    plan.lan!.address = '192.168.8.1';
    plan.lan!.dhcp = { start: '192.168.8.100', end: '192.168.8.250', leasetime: 12 };
    plan.wifi!.networks[0]!.ssid = 'Maple House';
    const v = unwrap(await b.wizard.validate(plan));
    expect(v.valid).toBe(true);
    expect(v.changes).toContainEqual(
      expect.objectContaining({
        config: 'network',
        section: 'lan',
        option: 'ipaddr',
        value: '192.168.8.1/24',
      }),
    );
    expect(v.changes).toContainEqual(
      expect.objectContaining({
        config: 'wireless',
        section: 'home_5g',
        option: 'ssid',
        value: 'Maple House',
      }),
    );
    expect(v.changes.every((c) => c.label === 'Setup wizard')).toBe(true);
    expect(v.reconnect).toEqual({
      url: 'http://192.168.8.1:8888',
      ssid: 'Maple House',
      qr: `WIFI:T:SAE;S:Maple House;P:${WIFI_PASSWORD};;`,
    });
    // validate never stages
    expect(unwrap(await b.apply.status()).state).toBe('idle');
  });

  it('validates dual WAN details and the Wi-Fi backup', async () => {
    const plan = await defaults();
    plan.internet!.wwan = {
      radio: 'radio0',
      ssid: 'Neighbour-5G',
      hidden: false,
      encryption: 'psk2',
      key: 'garden-gate-1984',
      backup: true,
    };
    let v = unwrap(await b.wizard.validate(plan));
    expect(v.errors).toContainEqual({ step: 'internet', field: 'internet.dual.members', code: 'required' });
    plan.internet!.dual!.members.push({ interface: 'wwan', metric: 3, weight: 1 });
    plan.internet!.dual!.interval = 0;
    v = unwrap(await b.wizard.validate(plan));
    expect(v.errors).toEqual([{ step: 'internet', field: 'internet.dual.interval', code: 'out-of-range' }]);
    plan.internet!.dual!.interval = 5;
    v = unwrap(await b.wizard.validate(plan));
    expect(v.errors).toEqual([]);
    const sections = new Set(v.changes.map((c) => `${c.config}.${c.section}`));
    expect(sections).toContain('wireless.wwan');
    expect(sections).toContain('network.wwan');
    expect(sections).toContain('mwan3.wwan_m3_w1');
  });
});

describe('wizard.stage and finish', () => {
  async function changed(): Promise<WizardPlan> {
    const plan = await defaults();
    plan.admin.password = 'copper-lantern-river-42';
    plan.system.hostname = 'maple-house';
    plan.system.update_check = true;
    plan.ports!.roles.lan3 = 'guest';
    return plan;
  }

  it('stages one labelled change set into safe apply, then finishes after Keep', async () => {
    const st = unwrap(await b.wizard.stage(await changed()));
    expect(st.state).toBe('staged');
    const diff = unwrap(await b.apply.diff());
    expect(diff.length).toBeGreaterThan(0);
    expect(diff.every((c) => c.label === 'Setup wizard')).toBe(true);
    expect(unwrap(await b.wizard.status()).pending).toBe(true);

    // Not kept yet
    let f = await b.wizard.finish();
    expect(!f.ok && f.error.kind).toBe('conflict');

    unwrap(await b.apply.apply());
    clock.advance(6000);
    unwrap(await b.apply.keep());
    const s = unwrap(await b.wizard.finish());
    expect(s).toMatchObject({ configured: true, password_set: true, pending: false });
    expect(s.finished_at).toBeTypeOf('number');

    const roles = unwrap(await b.ports.getRoles()).roles;
    expect(roles.lan3).toBe('guest');
    const sys = unwrap(await b.uci.get('system'));
    expect(Object.values(sys).find((x) => x['.type'] === 'system')?.hostname).toBe('maple-house');
    expect(unwrap(await b.uci.section('orbo', 'main')).update_check).toBe('1');
    f = await b.wizard.finish();
    expect(!f.ok && f.error.kind).toBe('not-found');
  });

  it('refuses an invalid plan with fields keyed by plan path and stages nothing', async () => {
    const plan = await changed();
    plan.lan!.dhcp.leasetime = 0;
    const r = await b.wizard.stage(plan);
    expect(!r.ok && r.error).toMatchObject({
      kind: 'invalid',
      fields: { 'lan.dhcp.leasetime': 'out-of-range' },
    });
    expect(unwrap(await b.apply.status()).state).toBe('idle');
  });

  it('replaces earlier staged changes, and conflicts while confirming', async () => {
    unwrap(
      await b.apply.stage([{ op: 'set', config: 'system', section: 'ntp', values: { enabled: '0' } }], 'NTP'),
    );
    unwrap(await b.wizard.stage(await changed()));
    expect(unwrap(await b.apply.diff()).some((c) => c.label === 'NTP')).toBe(false);
    unwrap(await b.apply.apply());
    const r = await b.wizard.stage(await changed());
    expect(!r.ok && r.error.kind).toBe('conflict');
  });

  it('does not finish after a revert', async () => {
    unwrap(await b.wizard.stage(await changed()));
    unwrap(await b.apply.apply());
    unwrap(await b.apply.revert());
    const f = await b.wizard.finish();
    expect(!f.ok && f.error.kind).toBe('conflict');
  });

  it('finishes at once when the plan changes nothing in UCI', async () => {
    b.demo.firstRun();
    const plan = await defaults();
    plan.admin.password = 'copper-lantern-river-42';
    unwrap(await b.wizard.stage(plan));
    expect(unwrap(await b.apply.status()).state).toBe('idle');
    expect(unwrap(await b.wizard.finish())).toMatchObject({ configured: true, password_set: true });
  });

  it('stages a backup restore', async () => {
    let r = await b.wizard.restore(btoa('not a tarball'));
    expect(!r.ok && r.error.fields).toEqual({ archive: 'bad-value' });
    r = await b.wizard.restore(btoa('\x1f\x8b\x08\x00rest'));
    expect(unwrap(r).status.state).toBe('staged');
    expect(unwrap(await b.apply.diff())[0]?.label).toBe('Restore from backup');
  });
});

describe('ports', () => {
  it('lists the six demo ports with links, names and the request port', async () => {
    const ports = unwrap(await b.ports.list());
    expect(ports.map((p) => p.label)).toEqual(['1', '2', '3', '4', '5', '6']);
    expect(ports.map((p) => p.role)).toEqual(['wan', 'wan2', 'lan', 'lan', 'iot', 'guest']);
    expect(ports.filter((p) => p.is_request_port).map((p) => p.label)).toEqual(['3']);
    expect(ports[2]).toMatchObject({
      device: 'lan2',
      name: 'NAS',
      speed: 2500,
      duplex: 'full',
      carrier: true,
    });
    expect(ports[3]).toMatchObject({ name: 'Office switch', devices: 3, speed: 1000 });
    expect(ports[5]).toMatchObject({ carrier: false, devices: 0 });
    expect(ports[5]?.name).toBeUndefined();
    expect(ports[5]?.speed).toBeUndefined();
    expect(ports.every((p, i) => p.index === i)).toBe(true);
  });

  it('round-trips roles through setRoles and safe apply', async () => {
    const { roles, suggested } = unwrap(await b.ports.getRoles());
    expect(suggested).toEqual({
      wan: 'wan',
      lan1: 'lan',
      lan2: 'lan',
      lan3: 'lan',
      lan4: 'lan',
      lan5: 'lan',
    });
    const next = { ...roles, lan3: 'guest' as const, lan5: 'off' as const };
    expect(unwrap(await b.ports.setRoles(next)).state).toBe('staged');
    expect(unwrap(await b.ports.getRoles()).roles).toEqual(next);
    expect(unwrap(await b.apply.diff()).every((c) => c.label === 'Port roles')).toBe(true);
  });

  it('refuses roles without a WAN, unknown ports, and turning off the request port', async () => {
    const { roles } = unwrap(await b.ports.getRoles());
    let r = await b.ports.setRoles({ ...roles, wan: 'lan' });
    expect(!r.ok && r.error.fields).toEqual({ roles: 'no-wan' });
    r = await b.ports.setRoles({ ...roles, eth9: 'lan' });
    expect(!r.ok && r.error.fields).toEqual({ 'roles.eth9': 'not-found' });
    r = await b.ports.setRoles({ ...roles, lan2: 'off' });
    expect(!r.ok && r.error.fields).toEqual({ roles: 'request-port' });
  });

  it('repeater mode (#182): no WAN port once a Wi-Fi uplink is staged, mwan3 on it alone', async () => {
    const { roles } = unwrap(await b.ports.getRoles());
    const repeater = { ...roles, wan: 'lan' as const, lan1: 'lan' as const };
    unwrap(
      await b.apply.stage(
        [
          {
            op: 'add',
            config: 'wireless',
            type: 'wifi-iface',
            name: 'wwan',
            values: {
              device: 'radio0',
              mode: 'sta',
              network: 'wwan',
              ssid: 'Neighbour-5G',
              encryption: 'psk2',
            },
          },
          {
            op: 'add',
            config: 'network',
            type: 'interface',
            name: 'wwan',
            values: { proto: 'dhcp', metric: '30' },
          },
        ],
        'Repeater mode: internet from Neighbour-5G',
      ),
    );
    expect(unwrap(await b.ports.setRoles(repeater)).state).toBe('staged');
    expect(unwrap(await b.ports.getRoles()).roles).toEqual(repeater);
    const mwan3 = unwrap(await b.uci.get('mwan3'));
    expect([mwan3.wan?.enabled, mwan3.wan2?.enabled, mwan3.wwan?.enabled]).toEqual(['0', '0', '1']);
    expect(mwan3.single?.use_member).toEqual(['wwan_m1_w1']);
    expect(mwan3.default_rule_v4?.use_policy).toBe('single');
    const labels = new Set(unwrap(await b.apply.diff()).map((c) => c.label));
    expect([...labels]).toEqual(['Repeater mode: internet from Neighbour-5G', 'Port roles']);

    unwrap(await b.apply.apply());
    unwrap(await b.apply.keep());
    const s = unwrap(await b.wan.status());
    expect(s.uplinks.map((u) => [u.interface, u.up])).toEqual([['wwan', true]]);

    // The way back: a port gets the Internet role again and becomes the single mwan3 uplink.
    expect(unwrap(await b.ports.setRoles({ ...repeater, wan: 'wan' })).state).toBe('staged');
    const back = unwrap(await b.uci.get('mwan3'));
    expect([back.wan?.enabled, back.wwan?.enabled, back.single?.use_member]).toEqual([
      '1',
      '0',
      ['wan_m1_w1'],
    ]);
  });
});

// VLAN, MAC address and Orange (#425)
describe('wan.setUplink', () => {
  const orange = { username: 'fti/abc1234', password: 'xyz9876', macaddr: '02-11-22-AA-BB-CC' };

  it('checks like the router', async () => {
    let r = await b.wan.setUplink({
      interface: 'wan',
      proto: 'dhcp',
      vlan: 5000,
      macaddr: '01:00:00:00:00:01',
    });
    expect(!r.ok && r.error.fields).toEqual({ vlan: 'out-of-range', macaddr: 'bad-value' });
    r = await b.wan.setUplink({ interface: 'wan', proto: 'dhcp', orange: { username: 'me', macaddr: '' } });
    expect(!r.ok && r.error.fields).toEqual({
      'orange.username': 'bad-value',
      'orange.password': 'required',
      'orange.macaddr': 'required',
    });
  });

  it('Orange: read back without the password, kept by an edit, and gone with plain DHCP', async () => {
    const before = unwrap(await b.uci.get('network'));
    unwrap(await b.wan.setUplink({ interface: 'wan', name: 'Fiber', proto: 'dhcp', orange }));
    expect(JSON.stringify(unwrap(await b.apply.diff()))).not.toContain('90:');
    unwrap(await b.apply.apply());
    unwrap(await b.apply.keep());
    const saved = { username: 'fti/abc1234', macaddr: '02:11:22:aa:bb:cc' };
    expect(unwrap(await b.wizard.defaults()).internet?.uplinks[0]).toMatchObject({ orange: saved });
    expect(unwrap(await b.wan.status()).uplinks[0]).toMatchObject({ provider: 'orange', device: 'wan.832' });
    unwrap(await b.wan.setUplink({ interface: 'wan', name: 'Fiber', proto: 'dhcp', orange: saved }));
    expect(unwrap(await b.uci.get('network')).wan?.secretopts).toBeDefined();
    unwrap(await b.wan.setUplink({ interface: 'wan', name: 'Fiber', proto: 'dhcp' }));
    const after = unwrap(await b.uci.get('network'));
    expect(after.wan).toEqual(before.wan);
    expect(after.orbo_dev_wan).toBeUndefined();
    expect(unwrap(await b.uci.get('orbo')).provider_wan).toBeUndefined();
  });

  it('from Orange to Bouygues, SFR and back to DHCP: nothing is left of the one before (#425)', async () => {
    const before = unwrap(await b.uci.get('network'));
    const macaddr = '02:11:22:aa:bb:cc';
    const wan = { interface: 'wan', name: 'Fiber', proto: 'dhcp' } as const;
    const vendorid = 'neufbox_test';
    const now = async () => unwrap(await b.uci.get('network'));
    unwrap(await b.wan.setUplink({ ...wan, orange }));
    unwrap(await b.wan.setUplink({ ...wan, bouygues: { macaddr } }));
    expect((await now()).wan).toMatchObject({ device: 'wan.100', vendorid: 'BYGTELIAD' });
    expect((await now()).wan?.secretopts).toBeUndefined();
    expect(unwrap(await b.uci.get('orbo')).provider_wan?.login).toBeUndefined();
    unwrap(await b.wan.setUplink({ ...wan, sfr: {} }));
    expect((await now()).wan).toMatchObject({ device: 'wan' });
    expect((await now()).orbo_dev_wan).toBeUndefined();
    unwrap(await b.wan.setUplink({ ...wan, sfr: { macaddr, vendorid } }));
    unwrap(await b.apply.apply());
    unwrap(await b.apply.keep());
    expect(unwrap(await b.wizard.defaults()).internet?.uplinks[0]).toMatchObject({
      sfr: { macaddr, vendorid },
    });
    expect(unwrap(await b.wan.status()).uplinks[0]).toMatchObject({ provider: 'sfr' });
    unwrap(await b.wan.setUplink(wan));
    expect((await now()).wan).toEqual(before.wan);
    expect((await now()).orbo_dev_wan).toBeUndefined();
  });

  it('Free: refused without its package, then a tunnel under the name of the uplink, and off again (#425)', async () => {
    const wan = { interface: 'wan', name: 'Fiber', proto: 'dhcp' } as const;
    const free = { macaddr: '02:11:22:aa:bb:cc' };
    const r = await b.wan.setUplink({ ...wan, free });
    expect(!r.ok && r.error.fields).toEqual({ 'free.package': 'not-installed' });
    const job = unwrap(await b.features.install('map'));
    clock.advance(60_000);
    expect(unwrap(await b.features.job(job.id)).state).toBe('done');
    const before = unwrap(await b.uci.get('network'));
    unwrap(await b.wan.setUplink({ ...wan, free }));
    unwrap(await b.apply.apply());
    unwrap(await b.apply.keep());
    const cfg = unwrap(await b.uci.get('network'));
    expect(cfg.wan).toMatchObject({ disabled: '1', orbo_tunnel: '1', device: 'wan.836' });
    expect(cfg.wan6).toMatchObject({ iface_map: '0', reqprefix: 'auto' });
    expect(unwrap(await b.wizard.defaults()).internet?.uplinks[0]).toEqual({ ...wan, free });
    expect(unwrap(await b.wan.status()).uplinks[0]).toMatchObject({
      provider: 'free',
      tunnel: { state: 'up', shared: true, ports: [[16384, 32767]] },
    });
    unwrap(await b.wan.setUplink(wan));
    expect(unwrap(await b.uci.get('network')).wan).toEqual(before.wan);
    expect(unwrap(await b.uci.get('firewall')).orbo_tunnel_wan).toBeUndefined();
  });
});

// TV box port (#425)
describe('a port for the TV box', () => {
  const orange = { username: 'fti/abc1234', password: 'xyz9876', macaddr: '02-11-22-AA-BB-CC' };
  const kept = async () => {
    unwrap(await b.apply.apply());
    unwrap(await b.apply.keep());
  };

  it('needs a provider with a TV service, and goes with it', async () => {
    const first = unwrap(await b.ports.getRoles());
    expect(first.tv).toBeUndefined();
    let r = await b.ports.setRoles({ ...first.roles, lan4: 'tv' });
    expect(!r.ok && r.error.fields).toEqual({ 'roles.lan4': 'no-tv' });

    unwrap(await b.wan.setUplink({ interface: 'wan', name: 'Fiber', proto: 'dhcp', orange }));
    await kept();
    expect(unwrap(await b.ports.getRoles()).tv).toMatchObject({
      provider: 'orange',
      uplink: 'wan',
      serial: '',
    });
    r = await b.ports.setRoles({ ...first.roles, lan4: 'tv' }, { serial: 'no spaces' });
    expect(!r.ok && r.error.fields).toEqual({ 'tv.serial': 'bad-value' });
    unwrap(await b.ports.setRoles({ ...first.roles, lan4: 'tv' }, { serial: 'test0001' }));
    await kept();
    const now = unwrap(await b.ports.getRoles());
    expect(now.roles).toEqual({ ...first.roles, lan4: 'tv' });
    expect(now.tv?.serial).toBe('TEST0001');
    const plan = await defaults();
    expect(plan.ports).toEqual({ roles: now.roles, tv: { serial: 'TEST0001' } });
    // Saving the roles again without a serial number keeps it.
    unwrap(await b.ports.setRoles(now.roles));
    expect(unwrap(await b.apply.status()).state).toBe('idle');

    unwrap(await b.wan.setUplink({ interface: 'wan', name: 'Fiber', proto: 'dhcp' }));
    await kept();
    const after = unwrap(await b.ports.getRoles());
    expect(after).toMatchObject({ roles: { ...first.roles, lan4: 'lan' } });
    expect(after.tv).toBeUndefined();
    for (const c of ['network', 'dhcp', 'firewall', 'orbo'] as const)
      expect(JSON.stringify(unwrap(await b.uci.get(c)))).not.toContain('orbo_tv');
  });

  it('Bouygues: on the Internet line; the port stays from one provider to the other', async () => {
    const bouygues = { macaddr: '02-11-22-AA-BB-CC' };
    const wan = { interface: 'wan', name: 'Fiber', proto: 'dhcp' } as const;
    unwrap(await b.wan.setUplink({ ...wan, orange }));
    await kept();
    const { roles } = unwrap(await b.ports.getRoles());
    unwrap(await b.ports.setRoles({ ...roles, lan4: 'tv' }, { serial: 'TEST0001' }));
    await kept();
    unwrap(await b.wan.setUplink({ ...wan, bouygues }));
    await kept();
    const now = unwrap(await b.ports.getRoles());
    expect(now).toMatchObject({ roles: { lan4: 'tv' }, tv: { provider: 'bouygues', serial: '' } });
    expect(unwrap(await b.uci.get('network'))).not.toHaveProperty('orbo_tv_up');
    expect(unwrap(await b.uci.get('firewall')).orbo_tvwan_streams).toMatchObject({
      src: 'wan',
      dest: 'orbo_tv',
    });
    unwrap(await b.wan.setUplink({ ...wan, orange }));
    await kept();
    expect(unwrap(await b.ports.getRoles())).toMatchObject({
      roles: { lan4: 'tv' },
      tv: { provider: 'orange' },
    });
    expect(unwrap(await b.uci.get('network'))).toHaveProperty('orbo_tv_up');
  });

  it('in the wizard: igmpproxy is installed with the router packages', async () => {
    const plan = await defaults();
    plan.ports!.roles.lan4 = 'tv';
    let r = unwrap(await b.wizard.validate(plan));
    expect(r.errors).toContainEqual({ step: 'ports', field: 'ports.roles.lan4', code: 'no-tv' });
    plan.internet!.uplinks[0]!.orange = orange;
    r = unwrap(await b.wizard.validate(plan));
    expect(r.errors).toEqual([]);
    expect(routerFeatures(plan)).toContain('igmpproxy');
  });
});

// bridge mode (#232)
describe('wan.setBridge', () => {
  const WWAN: ChangeOp[] = [
    {
      op: 'add' as const,
      config: 'wireless',
      type: 'wifi-iface',
      name: 'wwan',
      values: { device: 'radio0', mode: 'sta', network: 'wwan', ssid: 'Box-1234', encryption: 'psk2' },
    },
    {
      op: 'add' as const,
      config: 'network',
      type: 'interface',
      name: 'wwan',
      values: { proto: 'dhcp', metric: '30' },
    },
  ];

  it('the wizard plan: bridge needs relayd, then warns and says where Orbo goes', async () => {
    const plan = await defaults();
    plan.ports = {
      roles: Object.fromEntries(Object.keys(plan.ports!.roles).map((d) => [d, 'lan' as const])),
    };
    plan.internet = {
      mode: 'wwan',
      uplinks: [],
      wwan: {
        radio: 'radio0',
        ssid: 'Box-1234',
        hidden: false,
        encryption: 'psk2',
        key: 'box-wifi-2026',
        backup: false,
        bridge: true,
      },
    };
    let v = unwrap(await b.wizard.validate(plan));
    expect(v.errors.map((e) => [e.field, e.code])).toEqual([['internet.wwan.bridge', 'not-found']]);
    const job = unwrap(await b.features.install('relayd'));
    clock.advance(60_000);
    unwrap(await b.features.job(job.id));
    v = unwrap(await b.wizard.validate(plan));
    expect(v.valid).toBe(true);
    expect(v.reconnect).toMatchObject({
      bridge: 'on',
      url: 'http://192.168.254.1:8888',
      fallback: 'http://192.168.254.1:8888',
      hostname: 'orbo-home',
    });
    expect(v.changes.some((c) => c.config === 'network' && c.section === 'relay' && c.op === 'add')).toBe(
      true,
    );
  });

  async function repeater() {
    const { roles } = unwrap(await b.ports.getRoles());
    unwrap(await b.apply.stage(WWAN, 'Repeater mode: internet from Box-1234'));
    unwrap(await b.ports.setRoles({ ...roles, wan: 'lan', lan1: 'lan' }));
    unwrap(await b.apply.apply());
    unwrap(await b.apply.keep());
  }

  it('needs relayd, a Wi-Fi uplink and no wired uplink', async () => {
    let r = await b.wan.setBridge(true);
    expect(!r.ok && r.error.fields).toEqual({ relayd: 'not-found', wwan: 'not-found', wan: 'not-allowed' });
    const job = unwrap(await b.features.install('relayd'));
    clock.advance(60_000);
    expect(unwrap(await b.features.job(job.id)).state).toBe('done');
    await repeater();
    r = await b.wan.setBridge(true, { address: '192.168.43.9', mask: 24 });
    expect(!r.ok && r.error.fields).toEqual({ 'fallback.address': 'overlap' });
  });

  it('on: relay, DHCP off, open zone, then off puts everything back', async () => {
    const job = unwrap(await b.features.install('relayd'));
    clock.advance(60_000);
    unwrap(await b.features.job(job.id));
    await repeater();
    const before = {
      network: unwrap(await b.uci.get('network')),
      dhcp: unwrap(await b.uci.get('dhcp')),
    };

    const on = unwrap(await b.wan.setBridge(true));
    expect(on).toMatchObject({ address: '192.168.43.27', fallback: '192.168.254.1', port: 8888 });
    expect(on.status.state).toBe('staged');
    const net = unwrap(await b.uci.get('network'));
    expect([net.relay?.proto, net.relay?.network, net.lan?.ipaddr]).toEqual([
      'relay',
      ['lan', 'wwan'],
      '192.168.254.1/24',
    ]);
    expect(unwrap(await b.uci.get('dhcp')).lan?.ignore).toBe('1');
    expect([...new Set(unwrap(await b.apply.diff()).map((c) => c.label))]).toEqual(['Bridge mode']);
    unwrap(await b.apply.apply(300));
    unwrap(await b.apply.keep());

    const off = unwrap(await b.wan.setBridge(false));
    expect(off.fallback).toBe(String(before.network.lan?.ipaddr).split('/')[0]);
    unwrap(await b.apply.apply(300));
    unwrap(await b.apply.keep());
    const net2 = unwrap(await b.uci.get('network'));
    expect(net2.relay).toBeUndefined();
    expect(net2.lan?.ipaddr).toBe(before.network.lan?.ipaddr);
    expect(unwrap(await b.uci.get('dhcp')).lan).toEqual(before.dhcp.lan);
    expect(unwrap(await b.uci.get('orbo')).bridge).toBeUndefined();
  });
});

describe('wan', () => {
  it('shows both uplinks, failover with Cable on standby', async () => {
    const s = unwrap(await b.wan.status());
    expect(s.policy).toBe('failover');
    expect(s.modems).toEqual([]);
    expect(s.uplinks.map((u) => [u.interface, u.name, u.port, u.mwan3])).toEqual([
      ['wan', 'Fiber', '1', 'online'],
      ['wan2', 'Cable', '2', 'standby'],
    ]);
    expect(s.uplinks[0]).toMatchObject({
      up: true,
      proto: 'dhcp',
      ipv4: { address: '84.12.53.201', gateway: '84.12.53.1' },
      ipv6_prefix: { mask: 56 },
      speed: { down: 940e6, up: 320e6 },
    });
  });

  it('reports an uplink left out of mwan3 as disabled, like the router (#199)', async () => {
    unwrap(await b.apply.stage([{ op: 'set', config: 'mwan3', section: 'wan2', values: { enabled: '0' } }]));
    unwrap(await b.apply.apply());
    unwrap(await b.apply.keep());
    const s = unwrap(await b.wan.status());
    expect(s.uplinks.map((u) => [u.interface, u.mwan3])).toEqual([
      ['wan', 'online'],
      ['wan2', 'disabled'],
    ]);
  });

  it('detects what answers on a port', async () => {
    expect(unwrap(await b.wan.detect('wan'))).toMatchObject({
      carrier: true,
      dhcp: { address: '84.12.53.201', gateway: '84.12.53.1' },
      suggested: 'dhcp',
    });
    expect(unwrap(await b.wan.detect('lan5'))).toEqual({ device: 'lan5', carrier: false });
    const r = await b.wan.detect('eth9');
    expect(!r.ok && r.error.kind).toBe('not-found');
  });

  it('scans for upstream Wi-Fi, per radio', async () => {
    expect(unwrap(await b.wan.wwanScan()).map((n) => n.ssid)).toEqual([
      'Neighbour-5G',
      'CafeLibre',
      'FreeWifi_secure',
    ]);
    expect(unwrap(await b.wan.wwanScan('radio1')).map((n) => n.ssid)).toEqual(['Neighbour-5G']);
    const r = await b.wan.wwanScan('radio9');
    expect(!r.ok && r.error.kind).toBe('not-found');
  });

  it('has no sign-in page without a Wi-Fi uplink (#185)', async () => {
    expect(unwrap(await b.wan.portalCheck())).toEqual({ state: 'not-connected' });
    const r = await b.wan.portalOpen();
    expect(!r.ok && r.error.kind).toBe('conflict');
  });
});
