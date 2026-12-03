// bridge mode (#232) in the mock: the ops `orbo.wan setBridge` and `orbo.wizard stage` make, mirroring
// `bridge_ops` in router/lib/orbo/wan.uc (the source of truth, unit-tested there).
import type { UciSection, UciValue } from '../api/types';
import type { Configs } from './uci';

type Values = Record<string, UciValue>;

/** The op builder both mock builders offer. */
export interface BridgeBuilder {
  section(config: string, name: string): UciSection | undefined;
  set(config: string, section: string, values: Values): void;
  ensure(config: string, type: string, name: string, values: Values): void;
  remove(config: string, section: string): void;
}

export interface Cidr {
  address: string;
  mask: number;
}

export const BRIDGE_LABEL = { on: 'Bridge mode', off: 'Router mode' } as const;
const FALLBACKS: Cidr[] = [
  { address: '192.168.254.1', mask: 24 },
  { address: '10.254.254.1', mask: 24 },
];
const DHCP = ['ignore', 'dhcpv4', 'dhcpv6', 'ra', 'ndp'] as const;
const STOCK_DHCP: Record<(typeof DHCP)[number], string> = {
  ignore: '',
  dhcpv4: 'server',
  dhcpv6: 'server',
  ra: 'server',
  ndp: '',
};

const opt = (s: UciSection | undefined, o: string) =>
  typeof s?.[o] === 'string' ? (s[o] as string) : undefined;
const ipInt = (s: string) => s.split('.').reduce((n, b) => n * 256 + +b, 0);
export const overlapsCidr = (a: Cidr, b: Cidr) => {
  const m = Math.min(a.mask, b.mask);
  const size = 2 ** (32 - m);
  return Math.floor(ipInt(a.address) / size) === Math.floor(ipInt(b.address) / size);
};
const cidr = (c: Cidr) => `${c.address}/${c.mask}`;
export function parseCidr(v: string | undefined): Cidr | undefined {
  const m = /^(\d+\.\d+\.\d+\.\d+)(?:\/(\d+))?$/.exec(v ?? '');
  return m ? { address: m[1]!, mask: m[2] ? +m[2] : 24 } : undefined;
}

export const isBridge = (cfg: Configs) =>
  opt(cfg.network?.relay, 'proto') === 'relay' && opt(cfg.network?.relay, 'disabled') !== '1';

export const bridgeFallback = (wwan?: Cidr): Cidr => ({
  ...(FALLBACKS.find((c) => !wwan || !overlapsCidr(c, wwan)) ?? FALLBACKS[0]!),
});

/** The LAN address bridge mode puts back (`orbo.bridge.lan_ipaddr`). */
export const routedLan = (cfg: Configs) => parseCidr(opt(cfg.orbo?.bridge, 'lan_ipaddr'));

function zoneOps(o: BridgeBuilder, cfg: Configs, bridged: boolean) {
  const zone = Object.values(cfg.firewall ?? {}).find(
    (s) => s['.type'] === 'zone' && opt(s, 'name') === 'wwan',
  );
  if (zone)
    o.set(
      'firewall',
      zone['.name'],
      bridged
        ? { input: 'ACCEPT', forward: 'ACCEPT', masq: '', mtu_fix: '' }
        : { input: 'REJECT', forward: 'REJECT', masq: '1', mtu_fix: '1' },
    );
  if (bridged) o.ensure('firewall', 'forwarding', 'orbo_wwan_lan', { src: 'wwan', dest: 'lan' });
  else o.remove('firewall', 'orbo_wwan_lan');
}

/** Bridge mode on or off (see wan.uc `bridge_ops`). */
export function bridgeOps(
  o: BridgeBuilder,
  cfg: Configs,
  on: boolean,
  opts: { fallback?: Cidr; lan?: Cidr } = {},
) {
  const lan = cfg.network?.lan;
  const pool = cfg.dhcp?.lan;
  const mwan = cfg.mwan3?.wwan?.['.type'] === 'interface' ? cfg.mwan3.wwan : undefined;
  if (on) {
    if (!isBridge(cfg) || !cfg.orbo?.bridge) {
      const saved: Values = {
        lan_ipaddr: cidr(opts.lan ?? parseCidr(opt(lan, 'ipaddr')) ?? { address: '192.168.1.1', mask: 24 }),
        mwan3_wwan: opt(mwan, 'enabled') ?? '',
      };
      for (const k of DHCP) saved[`dhcp_${k}`] = opt(pool, k) ?? '';
      o.ensure('orbo', 'bridge', 'bridge', saved);
    } else if (opts.lan) o.set('orbo', 'bridge', { lan_ipaddr: cidr(opts.lan) });
    if (lan) o.set('network', 'lan', { ipaddr: cidr(opts.fallback ?? bridgeFallback()), netmask: '' });
    o.ensure('network', 'interface', 'relay', {
      proto: 'relay',
      network: ['lan', 'wwan'],
      forward_dhcp: '1',
      forward_bcast: '1',
    });
    if (pool)
      o.set('dhcp', 'lan', {
        ignore: '1',
        dhcpv4: 'disabled',
        dhcpv6: 'disabled',
        ra: 'disabled',
        ndp: 'disabled',
      });
    zoneOps(o, cfg, true);
    if (mwan) o.set('mwan3', 'wwan', { enabled: '0' });
    return;
  }
  if (!isBridge(cfg) && !cfg.orbo?.bridge) return;
  const saved = cfg.orbo?.bridge;
  const routed = opts.lan ?? routedLan(cfg) ?? { address: '192.168.1.1', mask: 24 };
  if (lan) o.set('network', 'lan', { ipaddr: cidr(routed), netmask: '' });
  o.remove('network', 'relay');
  if (pool)
    o.set(
      'dhcp',
      'lan',
      Object.fromEntries(DHCP.map((k) => [k, saved ? (opt(saved, `dhcp_${k}`) ?? '') : STOCK_DHCP[k]])),
    );
  zoneOps(o, cfg, false);
  if (mwan) o.set('mwan3', 'wwan', { enabled: saved ? (opt(saved, 'mwan3_wwan') ?? '') : '1' });
  o.remove('orbo', 'bridge');
}
