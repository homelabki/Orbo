// DHCP uplink settings (#425) in the mock: the checks and ops `orbo.wan setUplink` and `orbo.wizard stage` make,
// mirroring `uplink_errors` and `uplink_ops` in router/lib/orbo/wan.uc (the source of truth, unit-tested there).
// The demo stores a made-up authentication value: it never leaves the browser.
import type { FeatureId, ProviderId, UciSection, UciValue, WanTunnel, WizardUplink } from '../api/types';
import {
  dhcpErrors,
  normalMac,
  providerOf,
  PROVIDERS,
  readFree,
  readSfr,
  SFR_VENDOR,
  tunnelFeature,
  type DhcpSettings,
} from '../lib/uplink/uplink';
import type { BridgeBuilder } from './bridge';
import type { Configs } from './uci';

type Values = Record<string, UciValue>;

const opt = (s: UciSection | undefined, o: string) =>
  typeof s?.[o] === 'string' ? (s[o] as string) : undefined;

export const splitDevice = (dev: string | undefined): { base?: string; vlan?: number } => {
  const m = /^(.+)\.(\d+)$/.exec(dev ?? '');
  return m ? { base: m[1]!, vlan: +m[2]! } : { base: dev };
};

/** The provider profile an uplink uses. */
export const providerIn = (cfg: Configs, id: string) =>
  opt(cfg.orbo?.[`provider_${id}`], 'provider') as ProviderId | undefined;

/** The Orange login of an uplink, when it uses that profile. */
const orangeLogin = (cfg: Configs, id: string) =>
  providerIn(cfg, id) === 'orange' ? opt(cfg.orbo?.[`provider_${id}`], 'login') : undefined;

/** `vlan`, `macaddr` and the provider's settings of a DHCP uplink, as `wizard defaults` gives them. */
export function readDhcp(cfg: Configs, id: string): DhcpSettings {
  const username = orangeLogin(cfg, id);
  const macaddr = opt(cfg.network?.[`orbo_dev_${id}`], 'macaddr');
  const { vlan } = splitDevice(opt(cfg.network?.[id], 'device'));
  const provider = providerIn(cfg, id);
  if (username !== undefined) return { orange: { username, macaddr: macaddr ?? '' } };
  if (provider === 'bouygues') return { bouygues: { macaddr: macaddr ?? '' } };
  if (provider === 'sfr') return { sfr: readSfr(cfg.network?.[id], macaddr) };
  if (provider === 'free') return { free: readFree(cfg.orbo?.[`provider_${id}`], macaddr) };
  return { ...(vlan === undefined ? {} : { vlan }), ...(macaddr ? { macaddr } : {}) };
}

export function errorsOf(cfg: Configs, u: WizardUplink, has?: (f: FeatureId) => boolean) {
  const e = dhcpErrors(u, orangeLogin(cfg, u.interface));
  const f = u.proto === 'dhcp' ? tunnelFeature(u) : undefined;
  if (f && has && !has(f)) e['free.package'] = 'not-installed';
  return e;
}

/** `WanStatus.tunnel` of a Free line: the demo's has the second quarter of the ports. */
export function freeTunnel(cfg: Configs, id: string, up: boolean): WanTunnel {
  const { address, large } = readFree(cfg.orbo?.[`provider_${id}`]);
  if (!up) return { state: 'waiting', shared: !address };
  return {
    state: 'up',
    shared: !address,
    ...(address ? {} : { ports: [[16384, 32767]] }),
    mtu: large ? 1500 : 1460,
  };
}

/** OpenWrt's name of a protocol: Orbo's `orbo_dhcp` and `orbo_dhcpv6` are DHCP with a secret option (#435). */
export const plainProto = (proto: string | undefined) => proto?.replace(/^orbo_(?=dhcp)/, '');

const V4 = [
  'clientid',
  'vendorid',
  'hostname',
  'broadcast',
  'reqopts',
  'defaultreqopts',
  'sendopts',
  'secretopts',
];
const V6 = [
  'clientid',
  'reqopts',
  'defaultreqopts',
  'sendopts',
  'secretopts',
  'norelease',
  'reqaddress',
  'reqprefix',
  'iface_map',
];
const none = (keys: string[]): Values => Object.fromEntries(keys.map((k) => [k, '']));

export function uplinkOps(o: BridgeBuilder, u: WizardUplink) {
  const id = u.interface;
  const six = `${id}6`;
  const old = opt(o.section('network', id), 'device');
  const orange = u.proto === 'dhcp' ? u.orange : undefined;
  const provider = u.proto === 'dhcp' ? providerOf(u) : undefined;
  const vlan = provider
    ? PROVIDERS[provider].vlan
    : u.proto === 'pppoe'
      ? u.pppoe?.vlan
      : u.proto === 'dhcp'
        ? u.vlan
        : undefined;
  const mac = provider ? u[provider]!.macaddr : u.proto === 'dhcp' ? u.macaddr : undefined;
  const { base } = splitDevice(old);
  const device = base && (vlan === undefined ? base : `${base}.${vlan}`);
  const values: Values = {
    proto: u.proto === 'modem' ? 'modemmanager' : u.proto,
    metric: id === 'wan' ? '10' : '20',
    username: '',
    password: '',
    ipaddr: '',
    gateway: '',
    dns: [],
    disabled: provider === 'free' ? '1' : '',
    orbo_tunnel: provider === 'free' ? '1' : '',
  };
  if (u.proto === 'pppoe' && u.pppoe)
    Object.assign(values, { username: u.pppoe.username, password: u.pppoe.password });
  if (u.proto === 'static' && u.static)
    Object.assign(values, {
      ipaddr: `${u.static.address}/${u.static.mask}`,
      gateway: u.static.gateway,
      dns: u.static.dns,
    });
  if (u.proto === 'modem' && u.modem)
    Object.assign(values, { device: u.modem.device, apn: u.modem.apn, pincode: u.modem.pin ?? '' });
  else if (device) values.device = device;

  const was = opt(o.section('orbo', `provider_${id}`), 'provider');
  if (was && was !== provider) {
    Object.assign(values, none(V4));
    if (o.section('network', six)) o.set('network', six, none(V6));
    if (!provider) o.remove('orbo', `provider_${id}`);
  }

  if (orange) {
    const hex = normalMac(orange.macaddr).replaceAll(':', '');
    const auth = orange.password ? '90:00' : undefined;
    o.ensure('orbo', 'provider', `provider_${id}`, { provider: 'orange', login: orange.username });
    Object.assign(values, {
      clientid: `01${hex}`,
      vendorid: 'sagem',
      hostname: '*',
      broadcast: '1',
      reqopts: '1 3 6 15 28 51 58 59 90 119 125',
      defaultreqopts: '0',
      proto: 'orbo_dhcp',
      ...(auth ? { secretopts: [auth] } : {}),
    });
    o.ensure('network', 'interface', six, {
      proto: 'orbo_dhcpv6',
      device: device ?? '',
      clientid: `00030001${hex}`,
      reqopts: '17 23 24',
      defaultreqopts: '0',
      disabled: '',
    });
  } else if (provider) {
    const hex = mac ? normalMac(mac).replaceAll(':', '') : '';
    const free = provider === 'free';
    o.ensure('orbo', 'provider', `provider_${id}`, {
      provider,
      login: '',
      address: u.free?.address ?? '',
      large: u.free?.large ? '1' : '',
    });
    if (!free)
      Object.assign(values, {
        clientid: hex && `01${hex}`,
        vendorid: provider === 'sfr' ? u.sfr?.vendorid || SFR_VENDOR : 'BYGTELIAD',
      });
    o.ensure('network', 'interface', six, {
      proto: 'dhcpv6',
      device: device ?? '',
      clientid: hex && `00030001${hex}`,
      norelease: provider === 'bouygues' ? '1' : '',
      ...(free ? { reqaddress: 'try', reqprefix: 'auto', iface_map: '0' } : {}),
      disabled: '',
    });
  } else if (device && opt(o.section('network', six), 'device') === old) o.set('network', six, { device });

  o.set('network', id, values);
  if (mac && device)
    o.ensure('network', 'device', `orbo_dev_${id}`, {
      name: device,
      type: vlan === undefined ? '' : '8021q',
      ifname: vlan === undefined ? '' : base!,
      vid: vlan === undefined ? '' : String(vlan),
      macaddr: normalMac(mac),
      egress_qos_mapping: provider === 'orange' ? ['6:6'] : provider === 'bouygues' ? ['5:5', '6:6'] : [],
      igmpversion: provider === 'bouygues' ? '2' : '',
    });
  else if (o.section('network', `orbo_dev_${id}`)) o.remove('network', `orbo_dev_${id}`);
  // The tunnel's packets, IPv4 in IPv6.
  if (provider === 'free')
    o.ensure('firewall', 'rule', `orbo_tunnel_${id}`, {
      name: 'Allow-Orbo-IPv4-Tunnel',
      src: 'wan',
      family: 'ipv6',
      proto: '4',
      target: 'ACCEPT',
    });
  else if (o.section('firewall', `orbo_tunnel_${id}`)) o.remove('firewall', `orbo_tunnel_${id}`);
  if (u.name) o.ensure('orbo', 'uplink', id, { name: u.name });
}
