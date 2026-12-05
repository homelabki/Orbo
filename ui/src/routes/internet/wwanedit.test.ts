// wwan band (#286): Wi-Fi uplink › Edit reads the network in place and moves it to another radio.
import { describe, expect, it } from 'vitest';
import { initialConfigs, WWAN_SCAN } from '../../mock/fixtures';
import { replay } from '../../mock/uci';
import { wwanLink as mockLink, WWAN_MAC } from '../../mock/wwan';
import {
  build,
  clientIdOf,
  radiosOf,
  readWwan,
  wwanEditOps,
  wwanOps,
  type Configs,
  type WwanSettings,
} from './ops';

const w: WwanSettings = {
  radio: 'radio0',
  ssid: 'Neighbour-5G',
  bssid: '5C:7D:7D:2A:91:E4',
  encryption: 'psk2',
  key: 'neighbour-pass',
  name: 'Box',
};

function joined(extra: (c: Configs) => void = () => {}): Configs {
  const c = initialConfigs();
  const out = replay(c as never, [{ ops: build(c, (o) => wwanOps(o, w, null)) }]) as Configs;
  extra(out);
  return out;
}

describe('readWwan', () => {
  it('reads the network the router joins now', () => {
    expect(readWwan(joined())).toEqual(w);
    expect(readWwan(initialConfigs())).toBeNull();
  });

  it('maps cipher suffixes and older modes to what the form offers', () => {
    const c = joined((x) => (x.wireless!.wwan!.encryption = 'psk2+ccmp'));
    expect(readWwan(c)!.encryption).toBe('psk2');
    c.wireless!.wwan!.encryption = 'psk-mixed';
    expect(readWwan(c)!.encryption).toBe('psk2');
    c.wireless!.wwan!.encryption = 'none';
    expect(readWwan(c)!.key).toBeUndefined();
  });

  it('lists the radios with a band', () => {
    expect(radiosOf(initialConfigs())).toEqual([
      { radio: 'radio0', band: '2g' },
      { radio: 'radio1', band: '5g' },
      { radio: 'radio2', band: '6g' },
    ]);
  });
});

describe('wwanEditOps', () => {
  it('changes only the radio, and drops the BSSID of the other band', () => {
    const c = joined();
    expect(build(c, (o) => wwanEditOps(o, c, { ...w, radio: 'radio1' }, null, WWAN_MAC))).toEqual([
      { op: 'set', config: 'wireless', section: 'wwan', values: { device: 'radio1', bssid: '' } },
    ]);
  });

  it('keeps the BSSID while the network and the radio stay; nothing changed, no op', () => {
    const c = joined();
    expect(build(c, (o) => wwanEditOps(o, c, w, null))).toEqual([]);
    expect(build(c, (o) => wwanEditOps(o, c, { ...w, key: 'another-pass' }, null))).toEqual([
      { op: 'set', config: 'wireless', section: 'wwan', values: { key: 'another-pass' } },
    ]);
  });

  it('bridge mode: asks the box for the same lease when the radio changes', () => {
    const c = joined((x) => {
      x.network!.relay = {
        '.anonymous': false,
        '.type': 'interface',
        '.name': 'relay',
        proto: 'relay',
        network: ['lan', 'wwan'],
      };
    });
    const ops = build(c, (o) => wwanEditOps(o, c, { ...w, radio: 'radio1' }, null, WWAN_MAC));
    expect(ops).toContainEqual({
      op: 'set',
      config: 'network',
      section: 'wwan',
      values: { clientid: '01024f52424f57' },
    });
    // Same radio, no MAC known, or a client id already set: left alone.
    expect(build(c, (o) => wwanEditOps(o, c, w, null, WWAN_MAC)).some((x) => x.config === 'network')).toBe(
      false,
    );
    expect(
      build(c, (o) => wwanEditOps(o, c, { ...w, radio: 'radio1' }, null)).some((x) => x.config === 'network'),
    ).toBe(false);
    c.network!.wwan!.clientid = '01aabbccddeeff';
    expect(
      build(c, (o) => wwanEditOps(o, c, { ...w, radio: 'radio1' }, null, WWAN_MAC)).some(
        (x) => x.config === 'network',
      ),
    ).toBe(false);
  });

  it('clientIdOf', () => {
    expect(clientIdOf('AA:BB:CC:DD:EE:01')).toBe('01aabbccddee01');
    expect(clientIdOf('nope')).toBeUndefined();
    expect(clientIdOf(undefined)).toBeUndefined();
  });
});

const wwanLink = (c: Configs, scan: typeof WWAN_SCAN) => mockLink(c as never, scan);

describe('mock wwanInfo', () => {
  it('is connected on the configured radio with that band as scanned', () => {
    const l = wwanLink(joined(), WWAN_SCAN);
    expect(l).toMatchObject({
      connected: true,
      radio: 'radio0',
      band: '2g',
      channel: 6,
      signal: -61,
      macaddr: WWAN_MAC,
    });
    expect(l.radios.map((r) => [r.radio, r.band, r.ap])).toEqual([
      ['radio0', '2g', ['Orbo-Home', 'Orbo-Guest', 'Orbo-IoT']],
      ['radio1', '5g', ['Orbo-Home', 'Orbo-Guest']],
      ['radio2', '6g', ['Orbo-Home']],
    ]);
    const on5 = wwanLink(
      joined((x) => (x.wireless!.wwan!.device = 'radio1')),
      WWAN_SCAN,
    );
    expect(on5).toMatchObject({ connected: true, band: '5g', channel: 44, signal: -69 });
    expect(
      wwanLink(
        joined((x) => (x.wireless!.wwan!.device = 'radio2')),
        WWAN_SCAN,
      ).connected,
    ).toBe(false);
    expect(wwanLink(initialConfigs(), WWAN_SCAN)).toMatchObject({ connected: false });
  });
});
