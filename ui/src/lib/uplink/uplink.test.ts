import { describe, expect, it } from 'vitest';
import en from '../../i18n/en.json';
import fr from '../../i18n/fr.json';
import {
  dhcpErrors,
  dhcpSettings,
  inRanges,
  isMac,
  kindOf,
  normalMac,
  portRanges,
  protoOf,
  PROVIDER_IDS,
  readSfr,
  refusedKey,
  SFR_VENDOR,
  tunnelFeature,
  uplinkOff,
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

  it('Free: the MAC address, a public address when one is typed, and the package each needs (#425)', () => {
    const dhcp = { proto: 'dhcp' } as const;
    const macaddr = '02-11-22-AA-BB-CC';
    expect(kindOf({ ...dhcp, free: { macaddr } })).toBe('free');
    expect(dhcpSettings({ ...dhcp, vlan: 5, free: { macaddr, address: ' ', large: false } })).toEqual({
      free: { macaddr: '02:11:22:aa:bb:cc' },
    });
    expect(dhcpErrors({ ...dhcp, free: { macaddr: '' } })).toEqual({ 'free.macaddr': 'required' });
    expect(dhcpErrors({ ...dhcp, free: { macaddr, address: '203.0.113.77', large: true } })).toEqual({});
    for (const address of ['192.168.1.1', '100.64.3.4', '10.0.0.1', '1.2.3', '1.2.3.400', '2001:db8::1'])
      expect(dhcpErrors({ ...dhcp, free: { macaddr, address } })).toEqual({ 'free.address': 'bad-value' });
    expect(tunnelFeature({ free: { macaddr, address: ' ' } })).toBe('map');
    expect(tunnelFeature({ free: { macaddr, address: '203.0.113.77' } })).toBe('dslite');
    expect(tunnelFeature({ sfr: {} })).toBeUndefined();
  });

  it('Free: an uplink netifd must not see is not one that is off (#425)', () => {
    const s = { '.type': 'interface', '.name': 'wan', '.index': 0, '.anonymous': false, disabled: '1' };
    expect(uplinkOff(s)).toBe(true);
    expect(uplinkOff({ ...s, orbo_tunnel: '0' })).toBe(true);
    expect(uplinkOff({ ...s, orbo_tunnel: '1' })).toBe(false);
    expect(uplinkOff(undefined)).toBe(false);
  });

  it('the ports of a shared address', () => {
    expect(portRanges([[16384, 32767]])).toBe('16384–32767');
    expect(portRanges([1, 2, 3, 4, 5].map((n) => [n * 1000, n * 1000 + 9]))).toMatch(/4009, …$/);
    expect(inRanges('20000', [[16384, 32767]])).toBe(true);
    expect(inRanges('32000-33000', [[16384, 32767]])).toBe(false);
    expect(inRanges('443', [[16384, 32767]])).toBe(false);
    expect(inRanges('', [[16384, 32767]])).toBe(false);
  });
});
