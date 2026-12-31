// DHCP uplink settings (#425) in the mock: the checks and ops `orbo.wan setUplink` and `orbo.wizard stage` make,
// mirroring `uplink_errors` and `uplink_ops` in router/lib/orbo/wan.uc (the source of truth, unit-tested there).
// The demo stores a made-up authentication value: it never leaves the browser.
import type { UciSection, UciValue, WizardUplink } from '../api/types';
import { dhcpErrors, normalMac, ORANGE_VLAN } from '../lib/uplink/uplink';
import type { BridgeBuilder } from './bridge';
import type { Configs } from './uci';

type Values = Record<string, UciValue>;

const opt = (s: UciSection | undefined, o: string) =>
  typeof s?.[o] === 'string' ? (s[o] as string) : undefined;

export const splitDevice = (dev: string | undefined): { base?: string; vlan?: number } => {
  const m = /^(.+)\.(\d+)$/.exec(dev ?? '');
  return m ? { base: m[1]!, vlan: +m[2]! } : { base: dev };
};

/** The Orange login of an uplink, when it uses the profile. */
export const orangeLogin = (cfg: Configs, id: string) =>
  opt(cfg.orbo?.[`provider_${id}`], 'provider') === 'orange'
    ? opt(cfg.orbo?.[`provider_${id}`], 'login')
    : undefined;

/** `vlan`, `macaddr` and `orange` of a DHCP uplink, as `wizard defaults` gives them. */
export function readDhcp(cfg: Configs, id: string): Pick<WizardUplink, 'vlan' | 'macaddr' | 'orange'> {
  const username = orangeLogin(cfg, id);
  const macaddr = opt(cfg.network?.[`orbo_dev_${id}`], 'macaddr');
  const { vlan } = splitDevice(opt(cfg.network?.[id], 'device'));
  if (username !== undefined) return { orange: { username, macaddr: macaddr ?? '' } };
  return { ...(vlan === undefined ? {} : { vlan }), ...(macaddr ? { macaddr } : {}) };
}

export const errorsOf = (cfg: Configs, u: WizardUplink) => dhcpErrors(u, orangeLogin(cfg, u.interface));

const V4 = ['clientid', 'vendorid', 'hostname', 'broadcast', 'reqopts', 'defaultreqopts', 'sendopts'];
const V6 = ['clientid', 'reqopts', 'defaultreqopts', 'sendopts'];
const none = (keys: string[]): Values => Object.fromEntries(keys.map((k) => [k, '']));

export function uplinkOps(o: BridgeBuilder, u: WizardUplink) {
  const id = u.interface;
  const six = `${id}6`;
  const old = opt(o.section('network', id), 'device');
  const orange = u.proto === 'dhcp' ? u.orange : undefined;
  const vlan = orange
    ? ORANGE_VLAN
    : u.proto === 'pppoe'
      ? u.pppoe?.vlan
      : u.proto === 'dhcp'
        ? u.vlan
        : undefined;
  const mac = orange?.macaddr ?? (u.proto === 'dhcp' ? u.macaddr : undefined);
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
    disabled: '',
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

  if (!orange && o.section('orbo', `provider_${id}`)) {
    Object.assign(values, none(V4));
    if (o.section('network', six)) o.set('network', six, none(V6));
    o.remove('orbo', `provider_${id}`);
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
      ...(auth ? { sendopts: [auth] } : {}),
    });
    o.ensure('network', 'interface', six, {
      proto: 'dhcpv6',
      device: device ?? '',
      clientid: `00030001${hex}`,
      reqopts: '17 23 24',
      defaultreqopts: '0',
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
      egress_qos_mapping: orange ? ['6:6'] : [],
    });
  else if (o.section('network', `orbo_dev_${id}`)) o.remove('network', `orbo_dev_${id}`);
  if (u.name) o.ensure('orbo', 'uplink', id, { name: u.name });
}
