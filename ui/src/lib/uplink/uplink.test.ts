import { describe, expect, it } from 'vitest';
import en from '../../i18n/en.json';
import fr from '../../i18n/fr.json';
import {
  dhcpErrors,
  dhcpSettings,
  isMac,
  kindOf,
  normalMac,
  PROVIDER_IDS,
  protoOf,
  readSfr,
  refusedKey,
  SFR_VENDOR,
} from './uplink';

const orange = { username: 'fti/abc1234', password: 'xyz9876', macaddr: '02:11:22:aa:bb:cc' };

describe('DHCP uplink settings (#425)', () => {
  it('reads a MAC address however it is printed', () => {
    for (const v of ['02:11:22:AA:BB:CC', '02-11-22-aa-bb-cc', ' 021122AABBCC ', '0211.22aa.bbcc'])
      expect(normalMac(v)).toBe('02:11:22:aa:bb:cc');
    expect(normalMac('02:11')).toBe('02:11');
    expect(isMac('01:11:22:aa:bb:cc')).toBe(false);
    expect(isMac('00:00:00:00:00:00')).toBe(false);
  });

  it('sends only what the chosen type uses', () => {
    expect(kindOf({ proto: 'dhcp', orange })).toBe('orange');
    expect(dhcpSettings({ proto: 'dhcp', vlan: 100, orange: { ...orange, password: '' } })).toEqual({
      orange: { username: 'fti/abc1234', macaddr: '02:11:22:aa:bb:cc' },
    });
    expect(dhcpSettings({ proto: 'dhcp', vlan: 100 })).toEqual({ vlan: 100 });
    expect(dhcpSettings({ proto: 'static', vlan: 100, orange })).toEqual({});
  });

  it('asks for the password again only for another login', () => {
    const edit = { ...orange, password: undefined };
    expect(dhcpErrors({ proto: 'dhcp', orange })).toEqual({});
    expect(dhcpErrors({ proto: 'dhcp', orange: edit })).toEqual({ 'orange.password': 'required' });
    expect(dhcpErrors({ proto: 'dhcp', orange: edit }, 'fti/abc1234')).toEqual({});
    expect(dhcpErrors({ proto: 'dhcp', orange: edit }, 'fti/other')).toEqual({
      'orange.password': 'required',
    });
    expect(dhcpErrors({ proto: 'dhcp', vlan: NaN })).toEqual({ vlan: 'out-of-range' });
  });

  it('has words for every refusal', () => {
    for (const c of ['0101', '0199', '0201', '0300', '0400', '9999', undefined])
      expect(en).toHaveProperty([refusedKey(c)]);
    expect(refusedKey('0199')).toBe('uplink.refused.priority');
    expect(refusedKey('0103')).toBe('uplink.refused.line');
  });

  it('Bouygues needs the MAC address, SFR nothing', () => {
    expect(kindOf({ proto: 'dhcp', sfr: {} })).toBe('sfr');
    expect(protoOf('bouygues')).toBe('dhcp');
    expect(dhcpErrors({ proto: 'dhcp', bouygues: { macaddr: ' ' } })).toEqual({
      'bouygues.macaddr': 'required',
    });
    expect(dhcpSettings({ proto: 'dhcp', vlan: 5, bouygues: { macaddr: '02-11-22-AA-BB-CC' } })).toEqual({
      bouygues: { macaddr: '02:11:22:aa:bb:cc' },
    });
    expect(dhcpSettings({ proto: 'dhcp', sfr: { macaddr: '', vendorid: ' ' } })).toEqual({ sfr: {} });
    expect(dhcpErrors({ proto: 'dhcp', sfr: {} })).toEqual({});
    expect(dhcpErrors({ proto: 'dhcp', sfr: { macaddr: 'x', vendorid: 'box' } })).toEqual({
      'sfr.macaddr': 'bad-value',
      'sfr.vendorid': 'bad-value',
    });
    expect(dhcpErrors({ proto: 'dhcp', sfr: { vendorid: SFR_VENDOR } })).toEqual({});
  });

  it('shows the SFR box identifier only when it is not the usual one', () => {
    const s = { '.type': 'interface', '.name': 'wan', '.anonymous': false, '.index': 1 };
    expect(readSfr({ ...s, vendorid: SFR_VENDOR })).toEqual({});
    expect(readSfr({ ...s, vendorid: 'neufbox_x' }, '02:11:22:aa:bb:cc')).toEqual({
      macaddr: '02:11:22:aa:bb:cc',
      vendorid: 'neufbox_x',
    });
  });

  it('has words for every provider', () => {
    for (const p of PROVIDER_IDS)
      for (const k of ['experimental', 'keep', 'ont', 'tv'])
        for (const l of [en, fr]) {
          expect(l).toHaveProperty([`uplink.${p}.${k}`]);
          expect(l).toHaveProperty([`internet.proto.${p}`]);
          expect(l).toHaveProperty([`setup.internet.proto.${p}`]);
          expect(l).toHaveProperty([`uplink.kind.${p}`]);
        }
  });
});
