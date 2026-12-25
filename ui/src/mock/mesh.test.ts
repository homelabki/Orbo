// mesh (#250): `orbo.mesh` in the mock, and the satellite plan of the setup wizard.
import { beforeEach, describe, expect, it } from 'vitest';
import { unwrap } from '../api/errors';
import { createMockBackend, INSTALL_MS, type MockBackend } from './backend';
import { manualClock, type ManualClock } from './clock';
import { WIFI_PASSWORD } from './fixtures';
import { decodeCode, encodeCode } from './mesh';

let clock: ManualClock;
let b: MockBackend;

beforeEach(async () => {
  clock = manualClock();
  b = createMockBackend({ clock });
  unwrap(await b.session.login('root', 'anything'));
});

async function applyKeep() {
  unwrap(await b.apply.apply());
  clock.advance(6000);
  unwrap(await b.apply.keep());
}

async function installMesh() {
  const job = unwrap(await b.features.install('mesh'));
  clock.advance(INSTALL_MS * 2);
  expect(unwrap(await b.features.job(job.id)).state).toBe('done');
}

const CODE = encodeCode({
  v: 1,
  id: 'orbo-1a2b3c4d',
  k: 'secret-mesh-key-0123',
  b: '5g',
  c: 44,
  w: 80,
  s: 'Main-Home',
  e: 'sae-mixed',
  p: 'main-password-1',
  l: '192.168.1.1/24',
  h: 'Orbo-Main',
});

describe('mesh.status', () => {
  it('has the stock wpad (802.11r and k, no v, no mesh) and no satellites in the demo home', async () => {
    const s = unwrap(await b.mesh.status());
    expect(s.wpad).toMatchObject({
      ft: true,
      rrm: true,
      wnm: false,
      mesh: false,
      package: 'wpad-basic-mbedtls',
    });
    expect(s.role).toBe('off');
    expect(s.radios.map((r) => r.band)).toEqual(['2g', '5g', '6g']);
  });
});

describe('mesh.setHost', () => {
  it('needs the mesh wpad, then hosts the backhaul and gives a pairing code', async () => {
    let r = await b.mesh.setHost(true, 'radio1');
    expect(!r.ok && r.error.fields).toEqual({ package: 'not-found' });
    await installMesh();
    expect(unwrap(await b.mesh.status()).wpad).toMatchObject({ wnm: true, mesh: true });
    r = await b.mesh.setHost(true, 'radio2');
    expect(!r.ok && r.error.fields).toEqual({ radio: 'bad-value' });

    expect(unwrap(await b.mesh.setHost(true, 'radio1')).status.state).toBe('staged');
    expect(unwrap(await b.apply.diff()).every((c) => c.label === 'Mesh for satellites')).toBe(true);
    await applyKeep();
    const s = unwrap(await b.mesh.status());
    expect(s.role).toBe('main');
    expect(s.host).toMatchObject({ radio: 'radio1', band: '5g', channel: 44, width: 80 });
    const pair = decodeCode(s.host!.code);
    expect(pair).toMatchObject({
      b: '5g',
      c: 44,
      w: 80,
      s: 'Orbo-Home',
      p: WIFI_PASSWORD,
      l: '192.168.1.1/24',
    });
    const home = unwrap(await b.uci.section('wireless', 'home_5g'));
    expect(home).toMatchObject({ ieee80211r: '1', ft_over_ds: '0', ieee80211k: '1', bss_transition: '1' });

    unwrap(await b.mesh.setHost(false));
    await applyKeep();
    expect(unwrap(await b.mesh.status()).role).toBe('off');
    expect((await b.uci.section('wireless', 'orbo_mesh')).ok).toBe(false);
  });
});

describe('mesh.setSatellite', () => {
  it('checks the code; a cable needs no mesh wpad; off brings router mode back', async () => {
    let r = await b.mesh.setSatellite(true, 'nope', 'wired');
    expect(!r.ok && r.error.fields).toEqual({ code: 'bad-value' });
    r = await b.mesh.setSatellite(true, CODE, 'wireless');
    expect(!r.ok && r.error.fields).toEqual({ package: 'not-found' });

    const c = unwrap(await b.mesh.setSatellite(true, CODE, 'wired'));
    expect(c).toMatchObject({ fallback: '192.168.254.1', main: 'Orbo-Main', port: 8888 });
    await applyKeep();
    const s = unwrap(await b.mesh.status());
    expect(s).toMatchObject({
      role: 'satellite',
      satellite: { backhaul: 'wired', main: 'Orbo-Main', ssid: 'Main-Home' },
    });
    expect(unwrap(await b.uci.section('network', 'satellite'))).toMatchObject({ proto: 'dhcp' });
    expect(unwrap(await b.uci.section('network', 'lan')).ipaddr).toBe('192.168.254.1/24');
    expect(unwrap(await b.uci.section('wireless', 'guest_2g')).disabled).toBe('1');
    expect(Object.values(unwrap(await b.ports.getRoles()).roles).every((x) => x === 'lan')).toBe(true);

    const off = unwrap(await b.mesh.setSatellite(false));
    expect(off.fallback).toBe('192.168.1.1');
    await applyKeep();
    expect(unwrap(await b.mesh.status()).role).toBe('off');
    expect(unwrap(await b.uci.section('network', 'lan')).ipaddr).toBe('192.168.1.1/24');
    expect(unwrap(await b.uci.section('wireless', 'guest_2g')).disabled).toBeUndefined();
  });
});

describe('the setup wizard', () => {
  it('stages a satellite plan and reads it back', async () => {
    await installMesh();
    const plan = unwrap(await b.wizard.defaults());
    plan.internet = { mode: 'satellite', uplinks: [], satellite: { code: CODE, backhaul: 'wireless' } };
    const v = unwrap(await b.wizard.validate(plan));
    expect(v.errors).toEqual([]);
    expect(v.reconnect).toMatchObject({ bridge: 'on', satellite: true, main: 'Orbo-Main' });
    unwrap(await b.wizard.stage(plan));
    await applyKeep();
    expect(unwrap(await b.mesh.status()).role).toBe('satellite');
    expect(unwrap(await b.uci.section('wireless', 'orbo_mesh'))).toMatchObject({
      mesh_id: 'orbo-1a2b3c4d',
      key: 'secret-mesh-key-0123',
    });
    expect(unwrap(await b.uci.section('wireless', 'radio1')).channel).toBe('44');
    const back = unwrap(await b.wizard.defaults());
    expect(back.internet?.mode).toBe('satellite');

    const bad = unwrap(await b.wizard.defaults());
    bad.internet = { mode: 'satellite', uplinks: [], satellite: { code: 'ORBO1-nope', backhaul: 'wired' } };
    expect(unwrap(await b.wizard.validate(bad)).errors.map((e) => e.field)).toContain(
      'internet.satellite.code',
    );
  });
});

describe('access point mode (#345)', () => {
  it('stages an access point plan: DHCP from the upstream router, own Wi-Fi with roaming; back to router', async () => {
    const plan = unwrap(await b.wizard.defaults());
    plan.internet = { mode: 'ap', uplinks: [] };
    const v = unwrap(await b.wizard.validate(plan));
    expect(v.errors).toEqual([]);
    expect(v.reconnect).toMatchObject({ bridge: 'on', satellite: true, ap: true });
    expect(v.reconnect?.fallback).toContain('192.168.254.1');
    unwrap(await b.wizard.stage(plan));
    await applyKeep();
    const st = unwrap(await b.mesh.status());
    expect(st.role).toBe('ap');
    expect(st.upstream).toEqual({ address: '192.168.1.57', gateway: '192.168.1.1' });
    expect(unwrap(await b.uci.section('network', 'satellite'))).toMatchObject({ proto: 'dhcp' });
    expect(unwrap(await b.uci.section('network', 'lan')).ipaddr).toBe('192.168.254.1/24');
    expect(unwrap(await b.uci.section('dhcp', 'lan')).ignore).toBe('1');
    const home = unwrap(await b.uci.section('wireless', 'home_5g'));
    expect(home).toMatchObject({ ssid: plan.wifi!.networks[0]!.ssid, ieee80211r: '1' });
    expect(unwrap(await b.uci.section('wireless', 'guest_2g')).disabled).toBe('1');
    expect((await b.mesh.setHost(true, 'radio1')).ok).toBe(false);
    const back = unwrap(await b.wizard.defaults());
    expect(back.internet).toEqual({ mode: 'ap', uplinks: [] });
    expect(back.lan?.address).toBe('192.168.1.1');

    unwrap(await b.mesh.setSatellite(false));
    await applyKeep();
    expect(unwrap(await b.mesh.status()).role).toBe('off');
    expect(unwrap(await b.uci.section('network', 'lan')).ipaddr).toBe('192.168.1.1/24');
    expect(unwrap(await b.uci.section('wireless', 'guest_2g')).disabled).toBeUndefined();
  });

  it('serves Guest and Smart home from the cable (#353), and back to router', async () => {
    const plan = unwrap(await b.wizard.defaults());
    const address = plan.lan!.guest!.address;
    plan.internet = { mode: 'ap', uplinks: [], ap: { side: true } };
    expect(unwrap(await b.wizard.validate(plan)).errors).toEqual([]);
    unwrap(await b.wizard.stage(plan));
    await applyKeep();
    const guest = unwrap(await b.uci.section('network', 'guest'));
    expect(guest).toMatchObject({ device: 'br-lan.40', proto: 'none' });
    expect(guest.ipaddr).toBeUndefined();
    expect(unwrap(await b.uci.section('wireless', 'guest_2g')).disabled).toBeUndefined();
    const roles = unwrap(await b.ports.getRoles()).roles;
    expect(new Set(Object.values(roles))).toEqual(new Set(['lan']));
    const back = unwrap(await b.wizard.defaults());
    expect(back.internet).toEqual({ mode: 'ap', uplinks: [], ap: { side: true } });
    expect(back.lan?.guest?.address).toBe(address);

    unwrap(await b.mesh.setSatellite(false));
    await applyKeep();
    expect(unwrap(await b.uci.section('network', 'guest'))).toMatchObject({ proto: 'static' });
    expect(unwrap(await b.wizard.defaults()).lan?.guest?.address).toBe(address);
  });

  it('a satellite on a cable gets Guest from the pairing code (#353)', async () => {
    const code = encodeCode({
      ...decodeCode(CODE)!,
      n: { guest: { s: 'Main-Guest', e: 'psk2', p: 'main-guest-pass', b: ['2g'] } },
    });
    unwrap(await b.mesh.setSatellite(true, code, 'wired'));
    await applyKeep();
    expect(unwrap(await b.uci.section('network', 'guest'))).toMatchObject({
      device: 'br-lan.40',
      proto: 'none',
    });
    expect(unwrap(await b.uci.section('wireless', 'guest_2g'))).toMatchObject({ ssid: 'Main-Guest' });
    expect(unwrap(await b.uci.section('wireless', 'guest_2g')).disabled).toBeUndefined();
  });
});

describe('Guest and Smart home over the mesh link (#367)', () => {
  const install = async (id: 'mesh' | 'vxlan') => {
    unwrap(await b.features.install(id));
    clock.advance(60_000);
    unwrap(await b.features.list());
  };

  it('needs the package; on: a VXLAN each and `m` in the code; off puts everything back', async () => {
    await install('mesh');
    unwrap(await b.mesh.setHost(true, 'radio1'));
    await applyKeep();
    const network = unwrap(await b.uci.get('network'));
    const dhcp = unwrap(await b.uci.get('dhcp'));
    const r = await b.mesh.setHost(true, 'radio1', true);
    expect(!r.ok && r.error.fields).toEqual({ vxlan: 'not-found' });

    await install('vxlan');
    unwrap(await b.mesh.setHost(true, 'radio1', true));
    await applyKeep();
    const st = unwrap(await b.mesh.status());
    expect(st.side).toEqual([
      { network: 'guest', up: true },
      { network: 'iot', up: true },
    ]);
    expect(Object.keys(decodeCode(st.host!.code)!.m!)).toEqual(expect.arrayContaining(['guest']));
    expect(unwrap(await b.uci.section('network', 'orbo_vx_guest'))).toMatchObject({
      proto: 'vxlan6',
      vid: '40',
    });
    expect(unwrap(await b.wizard.defaults()).lan?.guest?.address).toBeDefined();

    unwrap(await b.mesh.setHost(true, 'radio1', false));
    await applyKeep();
    expect(unwrap(await b.uci.get('network'))).toEqual(network);
    expect(unwrap(await b.uci.get('dhcp'))).toEqual(dhcp);
    expect(unwrap(await b.mesh.status()).side).toBeUndefined();
  });

  it('a satellite serves Guest from the mesh link without an address', async () => {
    await install('mesh');
    const code = encodeCode({
      ...decodeCode(CODE)!,
      m: { guest: { s: 'Main-Guest', e: 'psk2', p: 'main-guest-pass', b: ['2g'] } },
    });
    const r = await b.mesh.setSatellite(true, code, 'wireless');
    expect(!r.ok && r.error.fields).toEqual({ vxlan: 'not-found' });
    await install('vxlan');
    unwrap(await b.mesh.setSatellite(true, code, 'wireless'));
    await applyKeep();
    expect(unwrap(await b.uci.section('network', 'guest'))).toMatchObject({
      device: 'br-guest',
      proto: 'none',
    });
    expect(unwrap(await b.uci.section('network', 'orbo_br_guest'))).toMatchObject({ name: 'br-guest' });
    expect(unwrap(await b.uci.section('wireless', 'guest_2g'))).toMatchObject({ ssid: 'Main-Guest' });
    unwrap(await b.mesh.setSatellite(false));
    await applyKeep();
    expect(unwrap(await b.uci.section('network', 'guest')).proto).toBe('static');
    expect((await b.uci.section('network', 'orbo_vx_guest')).ok).toBe(false);
  });
});
