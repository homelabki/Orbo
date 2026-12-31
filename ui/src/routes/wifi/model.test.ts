import { describe, expect, it } from 'vitest';
import type { ChangeOp, UciConfig } from '$api';
import { initialConfigs } from '../../mock/fixtures';
import { freshAnonName, replay, stageOps } from '../../mock/uci';
import { encodeQr } from '$lib/qr';
import { wifiPayload } from '../setup/wifi/qr';
import {
  htmodeFor,
  netErrors,
  netOps,
  radioOps,
  readNets,
  readRadios,
  removeNetOps,
  toggleOps,
  widthsFor,
  type Configs,
  type WifiNet,
} from './model';

const cfg = (): Configs => initialConfigs();
let n = 0;
function run(c: Configs, ops: ChangeOp[]): Configs {
  const base = c as Record<string, UciConfig>;
  const r = stageOps(base, ops, (config, type) => freshAnonName(base[config], type, n++));
  if (!r.ok) throw new Error(JSON.stringify(r.fields));
  return replay(base, [{ ops: r.ops }]) as Configs;
}

describe('reading the demo Wi-Fi', () => {
  it('groups access points into Home, Guest and IoT', () => {
    const nets = readNets(cfg());
    expect(nets.map((x) => [x.ssid, x.network, x.bands, x.encryption, x.enabled])).toEqual([
      ['Orbo-Home', 'lan', ['2g', '5g', '6g'], 'sae-mixed', true],
      ['Orbo-Guest', 'guest', ['2g', '5g'], 'sae-mixed', true],
      ['Orbo-IoT', 'iot', ['2g'], 'psk2', true],
    ]);
    expect(nets[0]!.key_).toBe('maple-harbor-7319');
  });

  it('reads the radios with their width', () => {
    expect(readRadios(cfg()).map((r) => [r.section, r.band, r.channel, r.width])).toEqual([
      ['radio0', '2g', '6', 20],
      ['radio1', '5g', '44', 80],
      ['radio2', '6g', '37', 160],
    ]);
  });
});

describe('ops', () => {
  it('turns a network off and on on every band', () => {
    const c = cfg();
    const guest = readNets(c)[1]!;
    const off = run(c, toggleOps(c, guest, false));
    expect(readNets(off)[1]!.enabled).toBe(false);
    expect(off.wireless?.guest_5g?.disabled).toBe('1');
    const back = run(off, toggleOps(off, readNets(off)[1]!, true));
    expect(back.wireless?.guest_5g?.disabled).toBeUndefined();
  });

  it('changes the password and keeps WPA3 on 6 GHz', () => {
    const c = cfg();
    const home = readNets(c)[0]!;
    const v = {
      ssid: 'Orbo-Home',
      network: 'lan',
      encryption: 'psk2' as const,
      key: 'new-password-1',
      bands: home.bands,
      hidden: false,
    };
    const after = run(c, netOps(c, v, home));
    expect(after.wireless?.home_2g).toMatchObject({ encryption: 'psk2', key: 'new-password-1' });
    expect(after.wireless?.home_6g).toMatchObject({ encryption: 'sae', key: 'new-password-1' });
    expect(readNets(after)[0]!.encryption).toBe('psk2');
  });

  it('adds and drops bands, adds and removes a network', () => {
    const c = cfg();
    const guest = readNets(c)[1]!;
    const only2 = run(
      c,
      netOps(
        c,
        {
          ssid: 'Orbo-Guest',
          network: 'guest',
          encryption: 'sae-mixed',
          key: 'abcdefgh',
          bands: ['2g'],
          hidden: true,
        },
        guest,
      ),
    );
    expect(only2.wireless?.guest_5g).toBeUndefined();
    expect(only2.wireless?.guest_2g?.hidden).toBe('1');
    const v = {
      ssid: 'Orbo-Work',
      network: 'lan',
      encryption: 'sae' as const,
      key: 'work-work-work',
      bands: ['5g' as const, '6g' as const],
      hidden: false,
    };
    expect(netErrors(v, c)).toEqual({});
    const added = run(c, netOps(c, v));
    const work = readNets(added).find((x) => x.ssid === 'Orbo-Work')!;
    expect(work.ifaces.map((i) => i.section)).toEqual(['lan_5g', 'lan_6g']);
    expect(readNets(run(added, removeNetOps(added, work))).some((x) => x.ssid === 'Orbo-Work')).toBe(false);
  });

  it('sets a channel and a width', () => {
    const c = cfg();
    const r = readRadios(c)[1]!;
    expect(radioOps(c, r, '44', 80)).toEqual([]);
    expect(radioOps(c, r, 'auto', 160)).toEqual([
      { op: 'set', config: 'wireless', section: 'radio1', values: { channel: 'auto', htmode: 'HE160' } },
    ]);
    expect(widthsFor(readRadios(c)[0]!)).toEqual([20, 40]);
    expect(htmodeFor({ band: '2g', htmode: 'HT20' }, 40)).toBe('HT40');
  });
});

it('checks names, passwords and bands', () => {
  const c = cfg();
  const base = {
    ssid: 'X',
    network: 'guest',
    encryption: 'sae-mixed' as const,
    key: 'abcdefgh',
    bands: ['2g' as const],
    hidden: false,
  };
  expect(netErrors({ ...base, ssid: '' }, c).ssid?.code).toBe('required');
  expect(netErrors({ ...base, ssid: 'x'.repeat(33) }, c).ssid?.code).toBe('too-long');
  expect(netErrors({ ...base, ssid: 'Orbo-Home' }, c).ssid?.code).toBe('taken');
  expect(netErrors({ ...base, key: 'short' }, c).key?.code).toBe('too-short');
  expect(netErrors({ ...base, bands: [] }, c).bands?.code).toBe('no-band');
  expect(netErrors({ ...base, encryption: 'none', bands: ['6g'] }, c).bands?.code).toBe('open-6g');
});

it('builds the QR payload locally', () => {
  const p = wifiPayload('Orbo-Home', 'sae-mixed', 'maple-harbor-7319');
  expect(p).toBe('WIFI:T:WPA;S:Orbo-Home;P:maple-harbor-7319;;');
  expect(encodeQr(p)!.size).toBeGreaterThan(20);
});

// mesh (#250)
describe('fast roaming', () => {
  const settings = (c: Configs) => {
    const home = readNets(c)[0]!;
    return {
      home,
      v: {
        ssid: home.ssid,
        network: home.network,
        encryption: home.encryption,
        key: home.key_,
        bands: home.bands,
        hidden: home.hidden,
      },
    };
  };

  it('turns 802.11r and k on every band, 802.11v only with a wpad that has it', () => {
    const c = cfg();
    const { home, v } = settings(c);
    expect(home.roaming).toBe(false);
    const ops = netOps(c, { ...v, roaming: true }, home, { ft: true, wnm: false });
    expect(ops).toHaveLength(3);
    for (const op of ops)
      expect(op).toMatchObject({
        op: 'set',
        config: 'wireless',
        values: { ieee80211r: '1', ft_over_ds: '0', ieee80211k: '1' },
      });
    // WPA3: the wifi scripts set up the key holders, so no local key generation.
    expect(ops.every((o) => o.op === 'set' && !('bss_transition' in o.values))).toBe(true);
    expect(ops.every((o) => o.op === 'set' && !('ft_psk_generate_local' in o.values))).toBe(true);
    const wpa2 = netOps(c, { ...v, encryption: 'psk2', roaming: true }, home);
    expect(wpa2.find((o) => o.op === 'set' && o.section === 'home_2g')).toMatchObject({
      values: { ft_psk_generate_local: '1' },
    });
    expect(wpa2.find((o) => o.op === 'set' && o.section === 'home_6g')).not.toMatchObject({
      values: { ft_psk_generate_local: '1' },
    });
    const on = run(c, ops);
    expect(readNets(on)[0]!.roaming).toBe(true);

    // The mesh wpad was installed since: saving again adds 802.11v.
    const again = netOps(on, { ...v, roaming: true }, readNets(on)[0], { ft: true, wnm: true });
    expect(again.map((o) => o.op === 'set' && o.values)).toEqual([
      { bss_transition: '1' },
      { bss_transition: '1' },
      { bss_transition: '1' },
    ]);
  });

  it('turns it off, and leaves it alone when not asked', () => {
    const c = run(cfg(), netOps(cfg(), { ...settings(cfg()).v, roaming: true }, readNets(cfg())[0]));
    const { home, v } = settings(c);
    expect(netOps(c, v, home)).toEqual([]);
    const off = run(c, netOps(c, { ...v, roaming: false }, home));
    expect(readNets(off)[0]!.roaming).toBe(false);
    expect(off.wireless!.home_5g!.ieee80211r).toBeUndefined();
    expect(off.wireless!.home_5g!.ieee80211k).toBeUndefined();
    expect(netOps(off, { ...v, roaming: false }, readNets(off)[0])).toEqual([]);
  });

  it('needs a password', () => {
    const { v } = settings(cfg());
    expect(netErrors({ ...v, encryption: 'none', bands: ['2g'], roaming: true }, cfg()).roaming).toEqual({
      code: 'open',
    });
  });
});

describe('passwords per device (#392)', () => {
  const s = (type: string, name: string, v: object) => ({
    '.type': type,
    '.name': name,
    '.anonymous': false,
    ...v,
  });
  const ap = (name: string, device: string, more: object) =>
    s('wifi-iface', name, {
      device,
      mode: 'ap',
      network: 'lan',
      ssid: 'Home',
      encryption: 'psk2',
      key: 'k'.repeat(9),
      ...more,
    });
  const PSK = { wpa_psk_file: '/etc/orbo-wifi-00000000000000aa.psk' };
  const cfg = {
    wireless: {
      r2: s('wifi-device', 'r2', { band: '2g' }),
      r5: s('wifi-device', 'r5', { band: '5g' }),
      h2: ap('h2', 'r2', PSK),
      orbo_vlan_guest: s('wifi-vlan', 'orbo_vlan_guest', { iface: ['h2'] }),
    },
    orbo: { wifi_pass_1: s('wifi_pass', 'wifi_pass_1', { ssid: 'Home' }) },
  } as unknown as Configs;
  const of = (n: WifiNet, more: object) => ({
    ssid: n.ssid,
    network: n.network,
    encryption: n.encryption,
    key: n.key_,
    bands: n.bands,
    hidden: false,
    ...more,
  });

  it('a band added has them too; a new name follows', () => {
    const n = readNets(cfg)[0]!;
    expect([n.pskFile, n.away]).toEqual([PSK.wpa_psk_file, true]);
    const ops = netOps(cfg, of(n, { ssid: 'New', bands: ['2g', '5g'] }), n);
    expect(ops).toContainEqual(
      expect.objectContaining({ op: 'add', values: expect.objectContaining(PSK) as object }),
    );
    expect(ops).toContainEqual({
      op: 'set',
      config: 'orbo',
      section: 'wifi_pass_1',
      values: { ssid: 'New' },
    });
  });

  it('a wifi-vlan never stays without an access point: it would apply to all of them', () => {
    const n = readNets(cfg)[0]!;
    const gone = { op: 'delete', config: 'wireless', section: 'orbo_vlan_guest' };
    expect(netOps(cfg, of(n, { bands: ['5g'] }), n)).toContainEqual(gone);
    const ops = removeNetOps(cfg, n);
    expect(ops).toContainEqual(gone);
    expect(ops).toContainEqual({ op: 'delete', config: 'orbo', section: 'wifi_pass_1' });
  });
});
