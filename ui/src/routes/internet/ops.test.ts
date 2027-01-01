import { describe, expect, it } from 'vitest';
import { ddnsConfig, initialConfigs } from '../../mock/fixtures';
import { replay } from '../../mock/uci';
import { headline, duration, joinNames, linkRate } from './format';
import {
  build,
  ddnsErrors,
  ddnsOps,
  dualOps,
  hasWired,
  hasWwan,
  healthErrors,
  isRepeater,
  ipv6Ops,
  readDdns,
  readDual,
  readIpv6,
  readUplink,
  removeWwanOps,
  repeaterRoles,
  uciText,
  uplinkErrors,
  uplinkOps,
  withUplink,
  wwanErrors,
  wwanOps,
  type Configs,
} from './ops';

const cfg = (): Configs => initialConfigs();

describe('readDual', () => {
  it('reads the demo failover with Fiber first and the health checks', () => {
    expect(readDual(cfg())).toEqual({
      policy: 'failover',
      members: [
        { interface: 'wan', weight: 1 },
        { interface: 'wan2', weight: 1 },
      ],
      health: { track_ip: ['1.1.1.1', '9.9.9.9'], interval: 5, down: 3, up: 3 },
    });
  });

  it('is null with fewer than two tracked uplinks', () => {
    const c = cfg();
    delete c.mwan3!.wan2;
    expect(readDual(c)).toBeNull();
  });
});

describe('dualOps', () => {
  it('stages nothing when nothing changes', () => {
    const c = cfg();
    expect(build(c, (o) => dualOps(o, readDual(c)!))).toEqual([]);
  });

  it('switches to load balancing with new weights', () => {
    const c = cfg();
    const d = readDual(c)!;
    const ops = build(c, (o) =>
      dualOps(o, {
        ...d,
        policy: 'balance',
        members: [
          { interface: 'wan', weight: 3 },
          { interface: 'wan2', weight: 1 },
        ],
      }),
    );
    // wan_m1_w3 already exists (the failover member): reused, not added.
    expect(ops).toEqual([
      {
        op: 'set',
        config: 'mwan3',
        section: 'balanced',
        values: { use_member: ['wan_m1_w3', 'wan2_m1_w1'] },
      },
      { op: 'set', config: 'mwan3', section: 'default_rule_v4', values: { use_policy: 'balanced' } },
    ]);
  });

  it('reorders failover and reuses existing members', () => {
    const c = cfg();
    const d = readDual(c)!;
    const ops = build(c, (o) => dualOps(o, { ...d, members: [...d.members].reverse() }));
    expect(ops).toContainEqual({
      op: 'set',
      config: 'mwan3',
      section: 'failover',
      values: { use_member: ['wan2_m1_w1', 'wan_m2_w1'] },
    });
    expect(ops.find((o) => o.op === 'add' && o.name === 'wan_m2_w1')).toBeTruthy();
  });

  it('writes health checks on every tracked uplink', () => {
    const c = cfg();
    const d = readDual(c)!;
    const ops = build(c, (o) =>
      dualOps(o, { ...d, health: { track_ip: ['8.8.8.8'], interval: 10, down: 5, up: 2 } }),
    );
    const v = { track_ip: ['8.8.8.8'], interval: '10', down: '5', up: '2' };
    expect(ops).toEqual([
      { op: 'set', config: 'mwan3', section: 'wan', values: v },
      { op: 'set', config: 'mwan3', section: 'wan2', values: v },
    ]);
  });

  it('validates health checks', () => {
    expect(healthErrors({ track_ip: [], interval: 0, down: 11, up: 3 })).toEqual({
      track_ip: 'required',
      interval: 'out-of-range',
      down: 'out-of-range',
    });
    expect(healthErrors({ track_ip: ['1.1.1'], interval: 5, down: 3, up: 3 })).toEqual({
      track_ip: 'bad-value',
    });
  });
});

describe('uplinks', () => {
  it('reads and edits an uplink as PPPoE on a VLAN', () => {
    const c = cfg();
    expect(readUplink(c, 'wan')).toEqual({ name: 'Fiber', proto: 'dhcp' });
    const ops = build(c, (o) =>
      uplinkOps(o, 'wan', {
        name: 'Fiber',
        proto: 'pppoe',
        pppoe: { username: 'u', password: 'p', vlan: 835 },
      }),
    );
    expect(ops).toEqual([
      {
        op: 'set',
        config: 'network',
        section: 'wan',
        values: { proto: 'pppoe', username: 'u', password: 'p', device: 'wan.835' },
      },
    ]);
  });

  it('renames an uplink and sets a static address', () => {
    const ops = build(cfg(), (o) =>
      uplinkOps(o, 'wan2', {
        name: 'Backup',
        proto: 'static',
        static: { address: '78.40.11.9', mask: 24, gateway: '78.40.11.1', dns: ['1.1.1.1'] },
      }),
    );
    expect(ops).toEqual([
      {
        op: 'set',
        config: 'network',
        section: 'wan2',
        values: { proto: 'static', ipaddr: '78.40.11.9/24', gateway: '78.40.11.1', dns: ['1.1.1.1'] },
      },
      { op: 'set', config: 'orbo', section: 'wan2', values: { name: 'Backup' } },
    ]);
  });

  it('adds a 4G modem as a new second uplink with failover', () => {
    const c = cfg();
    delete c.network!.wan2;
    delete c.mwan3!.wan2;
    const dual = withUplink(c, readDual(c), 'wan2')!;
    const ops = build(c, (o) => {
      uplinkOps(o, 'wan2', { name: '4G', proto: 'modem', modem: { device: '/sys/usb1', apn: 'internet' } });
      dualOps(o, dual);
    });
    expect(ops[0]).toEqual({
      op: 'add',
      config: 'network',
      type: 'interface',
      name: 'wan2',
      values: { metric: '20', proto: 'modemmanager', device: '/sys/usb1', apn: 'internet' },
    });
    expect(ops.some((o) => o.op === 'add' && o.config === 'mwan3' && o.name === 'wan2')).toBe(true);
  });

  it('validates uplink settings', () => {
    expect(
      uplinkErrors({ name: '', proto: 'pppoe', pppoe: { username: '', password: '', vlan: 5000 } }),
    ).toEqual({
      'pppoe.username': 'required',
      'pppoe.password': 'required',
      'pppoe.vlan': 'out-of-range',
    });
    expect(
      uplinkErrors({
        name: '',
        proto: 'static',
        static: { address: 'x', mask: 33, gateway: '', dns: ['y'] },
      }),
    ).toEqual({
      'static.address': 'bad-value',
      'static.mask': 'out-of-range',
      'static.gateway': 'required',
      'static.dns': 'bad-value',
    });
  });
});

describe('Wi-Fi uplink', () => {
  const w = {
    radio: 'radio0',
    ssid: 'Neighbour-5G',
    encryption: 'psk2' as const,
    key: 'longenough',
    name: '',
  };

  it('joins a network as the last failover backup, and removes it again', () => {
    const c = cfg();
    const ops = build(c, (o) => wwanOps(o, w, withUplink(c, readDual(c), 'wwan')));
    expect(ops[0]).toMatchObject({
      op: 'add',
      config: 'wireless',
      name: 'wwan',
      values: { mode: 'sta', ssid: 'Neighbour-5G' },
    });
    expect(ops).toContainEqual(
      expect.objectContaining({
        op: 'set',
        section: 'failover',
        values: { use_member: ['wan_m1_w3', 'wan2_m2_w3', 'wwan_m3_w1'] },
      }),
    );
    // Once applied, removing it takes every section out again.
    const joined = replay(c as never, [{ ops }]);
    expect(readDual(joined)!.members.map((m) => m.interface)).toEqual(['wan', 'wan2', 'wwan']);
    const left = replay(joined, [{ ops: build(joined, (o) => removeWwanOps(o, readDual(joined))) }]);
    expect(left.wireless!.wwan).toBeUndefined();
    expect(left.network!.wwan).toBeUndefined();
    expect(left.firewall!.orbo_wwan).toBeUndefined();
    expect(readDual(left)!.members.map((m) => m.interface)).toEqual(['wan', 'wan2']);
    expect(Object.values(left.mwan3!).some((x) => x.interface === 'wwan')).toBe(false);
  });

  it('repeater mode (#182): Wi-Fi only, no mwan3 change from the dialog', () => {
    const c = cfg();
    expect([hasWwan(c), hasWired(c), isRepeater(c)]).toEqual([false, true, false]);
    const ops = build(c, (o) => wwanOps(o, w, null));
    expect(ops.some((op) => op.config === 'mwan3')).toBe(false);
    const joined = replay(c as never, [{ ops }]) as Configs;
    expect([hasWwan(joined), isRepeater(joined)]).toEqual([true, false]);
    // setRoles then disables the wired uplinks: the router is a repeater.
    for (const id of ['wan', 'wan2']) joined.network![id]!.disabled = '1';
    expect(isRepeater(joined)).toBe(true);
    joined.wireless!.wwan!.disabled = '1';
    expect(isRepeater(joined)).toBe(false);
  });

  it('repeaterRoles turns the Internet ports into LAN ports', () => {
    expect(repeaterRoles({ wan: 'wan', lan1: 'wan2', lan2: 'lan', lan4: 'iot', lan5: 'off' })).toEqual({
      wan: 'lan',
      lan1: 'lan',
      lan2: 'lan',
      lan4: 'iot',
      lan5: 'off',
    });
  });

  it('re-enables a disabled network.wwan', () => {
    const c = cfg();
    const joined = replay(c as never, [{ ops: build(c, (o) => wwanOps(o, w, null)) }]) as Configs;
    joined.network!.wwan!.disabled = '1';
    expect(build(joined, (o) => wwanOps(o, w, null))).toContainEqual({
      op: 'set',
      config: 'network',
      section: 'wwan',
      values: { disabled: '' },
    });
  });

  it('validates the password', () => {
    expect(wwanErrors({ ...w, key: 'short' })).toEqual({ key: 'too-short' });
    expect(wwanErrors({ ...w, encryption: 'none', key: undefined })).toEqual({});
  });
});

describe('IPv6', () => {
  it('reads the demo settings and turns IPv6 off for the home network', () => {
    const c = cfg();
    const v = readIpv6(c);
    expect(v).toEqual({ enabled: true, reqprefix: 'auto', lan: true });
    expect(build(c, (o) => ipv6Ops(o, v))).toEqual([]);
    expect(build(c, (o) => ipv6Ops(o, { ...v, lan: false, reqprefix: '56' }))).toEqual([
      { op: 'set', config: 'network', section: 'wan6', values: { reqprefix: '56' } },
      { op: 'set', config: 'network', section: 'lan', values: { ip6assign: '' } },
      { op: 'set', config: 'dhcp', section: 'lan', values: { ra: 'disabled', dhcpv6: 'disabled' } },
    ]);
  });
});

describe('Dynamic DNS', () => {
  it('ignores the disabled sample service and adds its own', () => {
    const ddns = ddnsConfig();
    expect(readDdns(ddns)).toBeNull();
    const d = {
      section: 'orbo',
      enabled: true,
      provider: 'duckdns.org',
      hostname: 'orbo-home.duckdns.org',
      username: '',
      password: 'tok',
      interface: 'wan',
    };
    expect(ddnsErrors(d)).toEqual({});
    const ops = build({ ddns }, (o) => ddnsOps(o, d));
    expect(ops).toEqual([
      {
        op: 'add',
        config: 'ddns',
        type: 'service',
        name: 'orbo',
        values: expect.objectContaining({
          enabled: '1',
          service_name: 'duckdns.org',
          username: 'NA',
          password: 'tok',
        }),
      },
    ]);
    expect(ddnsErrors({ ...d, provider: 'no-ip.com', hostname: 'nope' })).toEqual({
      hostname: 'bad-value',
      username: 'required',
    });
  });
});

describe('format', () => {
  it('link rate of the Wi-Fi uplink (#292): received / sent, or the sent rate alone', () => {
    expect(linkRate({ down: 866_700_000, up: 780_000_000, signal: -58 })).toBe('867 / 780 Mbps');
    expect(linkRate({ up: 72_200_000 })).toBe('72 Mbps');
    expect(linkRate({ up: 6_500_000 })).toBe('6.5 Mbps');
    expect(linkRate({ signal: -80 })).toBe('');
    expect(linkRate(undefined)).toBe('');
  });

  it('says what is online in plain words', () => {
    const c = cfg();
    const ov = {
      uplinks: [
        { interface: 'wan' as const, proto: 'dhcp' as const, up: true, dns: [], mwan3: 'online' as const },
        { interface: 'wan2' as const, proto: 'dhcp' as const, up: true, dns: [], mwan3: 'standby' as const },
      ],
      modems: [],
      policy: 'failover' as const,
    };
    expect(headline(ov, readDual(c), c)).toEqual({
      title: 'Online on Fiber. Cable is ready as a backup.',
      body: 'Failover is on. If Fiber stops answering, your devices move to Cable within 15 seconds.',
    });
    expect(headline({ ...ov, uplinks: [] }, null, c).title).toBe('No internet connection.');
    expect(duration(12 * 86400 + 4 * 3600 + 59)).toBe('12 d 4 h');
    expect(duration(240)).toBe('4 min');
    expect(joinNames(['Fiber', 'Cable', 'Wi-Fi'])).toBe('Fiber, Cable and Wi-Fi');
  });

  it('prints UCI sections with secrets masked', () => {
    const c = cfg();
    c.network!.wan!.password = 'secret';
    expect(uciText([c.network!.wan])).toBe(
      "config interface 'wan'\n    option device 'wan'\n    option proto 'dhcp'\n    option metric '10'\n    option password '••••••••'",
    );
  });
});

describe('DHCP extras (#425)', () => {
  it('reads the VLAN, the MAC address and Orange, and hides the authentication value', () => {
    const c = cfg();
    const base = String(c.network!.wan!.device);
    c.network!.wan!.device = `${base}.832`;
    expect(readUplink(c, 'wan')).toMatchObject({ proto: 'dhcp', vlan: 832 });
    const head = { '.type': 'device', '.name': 'x', '.anonymous': false, '.index': 90 };
    c.network!.x = { ...head, name: `${base}.832`, macaddr: '02:11:22:aa:bb:cc', orbo_uplink: 'wan' };
    expect(readUplink(c, 'wan')).toMatchObject({ vlan: 832, macaddr: '02:11:22:aa:bb:cc' });
    c.orbo!.provider_wan = { ...head, '.type': 'provider', provider: 'orange', login: 'fti/abc1234' };
    expect(readUplink(c, 'wan')).toEqual({
      name: 'Fiber',
      proto: 'dhcp',
      orange: { username: 'fti/abc1234', macaddr: '02:11:22:aa:bb:cc' },
    });
    c.network!.wan!.proto = 'orbo_dhcp';
    expect(readUplink(c, 'wan')).toMatchObject({ proto: 'dhcp', orange: { username: 'fti/abc1234' } });
    c.network!.wan!.secretopts = ['90:00aabb'];
    expect(uciText([c.network!.wan!])).not.toContain('00aabb');
  });
});
