// v0.2 First run: the mock `wizard`, `ports`, `wan` and `mesh` namespaces (docs/api.md).
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import type { WizardPlan } from '../api/types';
import { createMockBackend, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { DEMO_PAIRING_CODE, WIFI_PASSWORD } from './fixtures';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'anything'));
});

const defaults = async () => unwrap(await b.wizard.defaults());
const copy = <T>(x: T): T => JSON.parse(JSON.stringify(x)) as T;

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
    expect(plan.mesh).toEqual({ mode: 'router' });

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
});

describe('mesh', () => {
  it('creates a 6-digit code valid 10 minutes, spent by one join', async () => {
    const p = unwrap(await b.mesh.createPairing());
    expect(p.code).toMatch(/^\d{6}$/);
    expect(p).toMatchObject({ state: 'waiting', seconds_left: 600 });
    expect(p.expires).toBe(Math.floor(b.demo.now() / 1000) + 600);

    const nets = unwrap(await b.mesh.scan());
    expect(nets[0]).toMatchObject({ mesh_id: 'orbo-mesh', name: 'Orbo-Home mesh', band: '5g' });

    const j = unwrap(await b.mesh.join('orbo-mesh', `${p.code.slice(0, 3)} ${p.code.slice(3)}`, 'wireless'));
    expect(j).toMatchObject({
      mesh_id: 'orbo-mesh',
      main: { hostname: 'orbo-home', address: '192.168.1.1' },
    });
    expect(j.networks).toEqual(['Orbo-Home', 'Orbo-Guest', 'Orbo-IoT']);
    expect(unwrap(await b.mesh.pairing())).toMatchObject({
      state: 'paired',
      node: { hostname: 'orbo-home' },
    });
  });

  it('expires codes and refuses wrong ones', async () => {
    const p = unwrap(await b.mesh.createPairing());
    const wrong = p.code === '000000' ? '111111' : '000000';
    let r = await b.mesh.join('orbo-mesh', wrong, 'wireless');
    expect(!r.ok && r.error.fields).toEqual({ code: 'rejected' });
    clock.advance(600_000);
    expect(unwrap(await b.mesh.pairing()).state).toBe('expired');
    r = await b.mesh.join('orbo-mesh', p.code, 'wireless');
    expect(!r.ok && r.error.fields).toEqual({ code: 'expired' });
    r = await b.mesh.join('nope', p.code, 'wireless');
    expect(!r.ok && r.error.fields).toEqual({ mesh_id: 'not-found' });
    unwrap(await b.mesh.cancelPairing());
    const gone = await b.mesh.pairing();
    expect(!gone.ok && gone.error.kind).toBe('not-found');
  });

  it('stages a mesh-node plan with the ticket from join', async () => {
    const j = unwrap(await b.mesh.join('orbo-mesh', DEMO_PAIRING_CODE, 'wireless'));
    const base = await defaults();
    const plan: WizardPlan = {
      admin: base.admin,
      system: base.system,
      mesh: { mode: 'node', mesh_id: j.mesh_id, ticket: j.ticket, backhaul: 'wireless' },
    };
    const v = unwrap(await b.wizard.validate(copy(plan)));
    expect(v.valid).toBe(true);
    expect(v.changes).toContainEqual(
      expect.objectContaining({ config: 'network', section: 'lan', option: 'proto', value: 'dhcp' }),
    );
    clock.advance(600_000);
    const late = unwrap(await b.wizard.validate(plan));
    expect(late.errors).toEqual([{ step: 'internet', field: 'mesh.ticket', code: 'expired' }]);
  });
});
