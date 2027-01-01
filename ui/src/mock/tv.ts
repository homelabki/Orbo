// TV box port (#425) in the mock: what `orbo.ports`, `orbo.wan setUplink` and the wizard write for it, a short form of
// sync() in router/lib/orbo/tv.uc (the source of truth, unit-tested there).
import type { PortRoles, TvService, UciSection, WizardUplink } from '../api/types';
import type { BridgeBuilder } from './bridge';
import { uplinkOff } from '../lib/uplink/uplink';
import type { Configs } from './uci';

const PROFILES: Record<TvService['provider'], { vlan?: number; dns: string; domain?: string }> = {
  orange: { vlan: 840, dns: '81.253.149.10,80.10.246.3', domain: 'orange.fr' },
  // Its live channels come on the Internet line.
  bouygues: { dns: '194.158.122.10,194.158.122.15' },
};
const OWN: Record<string, string[]> = {
  network: ['orbo_tv_up', 'orbo_tv_dev', 'orbo_tv', 'orbo_tv_br'],
  dhcp: ['orbo_tv'],
  firewall: ['orbo_tv_wan', 'orbo_tv_tvwan', 'orbo_tvwan_streams', 'orbo_tv', 'orbo_tvwan'],
  orbo: ['tv'],
};

const opt = (s: UciSection | undefined, o: string) =>
  typeof s?.[o] === 'string' ? (s[o] as string) : undefined;

/** Ports of the TV bridge. */
export const portsOf = (cfg: Configs): string[] => {
  const v = cfg.network?.orbo_tv_br?.ports;
  return Array.isArray(v) ? v : [];
};

/** The uplink whose provider has a TV service, as `getRoles` gives it. */
export function service(cfg: Configs, installed: boolean): TvService | undefined {
  for (const uplink of ['wan', 'wan2'] as const) {
    const provider = opt(cfg.orbo?.[`provider_${uplink}`], 'provider');
    if ((provider === 'orange' || provider === 'bouygues') && !uplinkOff(cfg.network?.[uplink]))
      return { provider, uplink, serial: opt(cfg.orbo?.tv, 'serial') ?? '', installed };
  }
  return undefined;
}

/** The same for an uplink about to be set. */
export const planned = (u: WizardUplink | undefined): Pick<TvService, 'provider' | 'uplink'> | undefined =>
  u?.proto === 'dhcp' && (u.orange || u.bouygues)
    ? { provider: u.orange ? 'orange' : 'bouygues', uplink: u.interface }
    : undefined;

/** Field errors of the `tv` argument. */
export function errorsOf(tv: { serial?: string } | undefined): Record<string, string> {
  const s = tv?.serial ?? '';
  if (!s) return {};
  if (!/^[A-Za-z0-9-]+$/.test(s)) return { 'tv.serial': 'bad-value' };
  return s.length > 32 ? { 'tv.serial': 'too-long' } : {};
}

/** The TV network on the ports of `roles`, or nothing. `line`: the provider and its uplink. */
export function tvOps(
  o: BridgeBuilder,
  cfg: Configs,
  roles: PortRoles,
  line: Pick<TvService, 'provider' | 'uplink'> | undefined,
  serial?: string,
) {
  const ports = Object.keys(roles).filter((d) => roles[d] === 'tv');
  const port = line && Object.keys(roles).find((d) => roles[d] === line.uplink);
  if (!ports.length || !port) {
    for (const [config, names] of Object.entries(OWN)) for (const n of names) o.remove(config, n);
    return;
  }
  const { vlan, dns, domain } = PROFILES[line.provider];
  o.ensure('network', 'device', 'orbo_tv_br', {
    name: 'br-orbo-tv',
    type: 'bridge',
    igmp_snooping: '1',
    ports,
  });
  o.ensure('network', 'interface', 'orbo_tv', {
    device: 'br-orbo-tv',
    proto: 'static',
    ipaddr: '192.168.50.1/24',
  });
  if (vlan) {
    const dev = `${port}.${vlan}`;
    o.ensure('network', 'device', 'orbo_tv_dev', { name: dev, type: '8021q', ifname: port, vid: `${vlan}` });
    o.ensure('network', 'interface', 'orbo_tv_up', {
      device: dev,
      proto: 'static',
      ipaddr: '192.168.255.254/32',
    });
  } else {
    for (const n of ['orbo_tv_up', 'orbo_tv_dev']) o.remove('network', n);
    for (const n of ['orbo_tv_tvwan', 'orbo_tvwan']) o.remove('firewall', n);
  }
  o.ensure('dhcp', 'dhcp', 'orbo_tv', {
    interface: 'orbo_tv',
    start: '100',
    limit: '100',
    leasetime: '12h',
    dhcp_option: [`6,${dns}`, ...(domain ? [`15,${domain}`] : [])],
  });
  const policy = { output: 'ACCEPT' };
  o.ensure('firewall', 'zone', 'orbo_tv', {
    name: 'orbo_tv',
    network: ['orbo_tv'],
    input: 'REJECT',
    forward: 'REJECT',
    ...policy,
  });
  o.ensure('firewall', 'forwarding', 'orbo_tv_wan', { src: 'orbo_tv', dest: 'wan' });
  if (vlan) {
    o.ensure('firewall', 'zone', 'orbo_tvwan', {
      name: 'orbo_tvwan',
      network: ['orbo_tv_up'],
      input: 'DROP',
      forward: 'DROP',
      masq: '1',
      ...policy,
    });
    o.ensure('firewall', 'forwarding', 'orbo_tv_tvwan', { src: 'orbo_tv', dest: 'orbo_tvwan' });
  }
  o.ensure('firewall', 'rule', 'orbo_tvwan_streams', {
    name: 'Allow-TV-Streams',
    src: vlan ? 'orbo_tvwan' : 'wan',
    dest: 'orbo_tv',
    proto: 'udp',
    dest_ip: '224.0.0.0/4',
    family: 'ipv4',
    target: 'ACCEPT',
  });
  o.ensure('orbo', 'tv', 'tv', {
    provider: line.provider,
    ...(line.provider !== 'orange'
      ? { serial: '' }
      : serial === undefined
        ? {}
        : { serial: serial.toUpperCase() }),
  });
}
