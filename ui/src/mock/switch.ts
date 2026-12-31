// switch mode (#401): the mock's port VLANs, following router/lib/orbo/switchmode.uc (the source of truth,
// unit-tested there). One VLAN-aware bridge holds every port; Home keeps the VLAN `network.lan` is on.
import type { ChangeOp, PortRole, PortRoles, UciSection, UciValue, WizardIssue } from '../api/types';
import { PORTS } from './fixtures/router';
import type { Configs } from './uci';

interface Builder {
  readonly ops: ChangeOp[];
  set(config: string, section: string, values: Record<string, UciValue>): void;
}

export const ROLES: PortRole[] = ['lan', 'trunk', 'guest', 'iot', 'off'];
/** Ports a device needs, without WAN port and radio, for the setup to propose switch mode. */
const MIN_PORTS = 5;

const opt = (s: UciSection | undefined, o: string) =>
  typeof s?.[o] === 'string' ? (s[o] as string) : undefined;
const portsOf = (s: UciSection | undefined): string[] => (Array.isArray(s?.ports) ? s.ports : []);
const sections = (cfg: Configs, config: string, type: string) =>
  Object.values(cfg[config] ?? {}).filter((s) => s['.type'] === type);
const isHome = (r: PortRole | undefined) => r === 'lan' || r === 'trunk';

export const isSwitch = (cfg: Configs) => cfg.orbo?.mesh?.role === 'switch';

/** ports.uc `bridge_name`: `br-lan`, `switch` on Realtek. */
export const bridgeName = (cfg: Configs): string => {
  const dev = opt(cfg.network?.lan, 'device')?.replace(/\.\d+$/, '');
  const names = sections(cfg, 'network', 'device')
    .filter((s) => opt(s, 'type') === 'bridge')
    .map((s) => opt(s, 'name'));
  return dev && names.includes(dev) ? dev : 'br-lan';
};

function vids(cfg: Configs): Record<'lan' | 'guest' | 'iot', string> {
  return { lan: /\.(\d+)$/.exec(opt(cfg.network?.lan, 'device') ?? '')?.[1] ?? '1', guest: '40', iot: '30' };
}

export function rolesOf(cfg: Configs): PortRoles {
  const v = vids(cfg);
  const at = (vid: string) =>
    portsOf(sections(cfg, 'network', 'bridge-vlan').find((s) => opt(s, 'vlan') === vid)).map((e) =>
      e.split(':'),
    );
  const lan = at(v.lan);
  const side = (['iot', 'guest'] as const).map((r) => ({ r, ports: at(v[r]) }));
  return Object.fromEntries(
    PORTS.map(({ device }): [string, PortRole] => {
      const tagged = side.some((x) => x.ports.some(([d, f]) => d === device && f === 't'));
      if (lan.some(([d]) => d === device)) return [device, tagged ? 'trunk' : 'lan'];
      return [device, side.find((x) => x.ports.some(([d, f]) => d === device && f !== 't'))?.r ?? 'off'];
    }),
  );
}

export function checkRoles(
  roles: PortRoles | undefined,
  prefix: string,
  opts: { here?: string; uplink?: string },
): { errors: Omit<WizardIssue, 'step'>[]; warnings: Omit<WizardIssue, 'step'>[] } {
  const errors: Omit<WizardIssue, 'step'>[] = [];
  const warnings: Omit<WizardIssue, 'step'>[] = [];
  const whole = prefix.replace(/\.$/, '');
  if (!roles) return { errors: [{ field: whole, code: 'required' }], warnings };
  for (const [d, r] of Object.entries(roles))
    if (!PORTS.some((p) => p.device === d)) errors.push({ field: prefix + d, code: 'not-found' });
    else if (!ROLES.includes(r)) errors.push({ field: prefix + d, code: 'bad-value' });
  for (const p of PORTS) if (!roles[p.device]) errors.push({ field: prefix + p.device, code: 'required' });
  const used = Object.values(roles);
  if (!errors.length && !used.some(isHome)) errors.push({ field: whole, code: 'no-home' });
  const { here, uplink } = opts;
  if (here && roles[here] && !isHome(roles[here]))
    (roles[here] === 'off' ? errors : warnings).push({ field: prefix + here, code: 'request-port' });
  if (uplink && uplink !== here && roles[uplink] && !isHome(roles[uplink]))
    warnings.push({ field: prefix + uplink, code: 'uplink-port' });
  if ((used.includes('guest') || used.includes('iot')) && !used.includes('trunk'))
    warnings.push({ field: whole, code: 'no-trunk' });
  return { errors, warnings };
}

/** `setRoles` field errors, or null. */
export function validateRoles(roles: PortRoles, opts: { here?: string; uplink?: string }) {
  const f: Record<string, string> = {};
  for (const x of checkRoles(roles, 'roles.', opts).errors)
    if (x.code === 'request-port') f.roles = 'request-port';
    else f[x.field] ??= x.code;
  return Object.keys(f).length ? f : null;
}

/** The VLANs of every port, and no uplink port (`wan`, `wan2` off). */
export function vlanOps(o: Builder, cfg: Configs, roles: PortRoles) {
  const bridge = bridgeName(cfg);
  const v = vids(cfg);
  const devices = PORTS.map((p) => p.device);
  const br = sections(cfg, 'network', 'device').find((s) => opt(s, 'name') === bridge);
  // None on Realtek: the VLANs name the members.
  if (br && portsOf(br).length)
    o.set('network', br['.name'], { ports: devices.filter((d) => roles[d] !== 'off') });
  for (const r of ['lan', 'iot', 'guest'] as const) {
    const ports = devices.flatMap((d) => {
      const role = roles[d];
      if (role === r || (r === 'lan' && role === 'trunk')) return [`${d}:u*`];
      return r !== 'lan' && role === 'trunk' ? [`${d}:t`] : [];
    });
    const s = sections(cfg, 'network', 'bridge-vlan').find((x) => opt(x, 'vlan') === v[r]);
    if (s) o.set('network', s['.name'], { ports });
    else if (ports.length)
      o.ops.push({
        op: 'add',
        config: 'network',
        type: 'bridge-vlan',
        name: `orbo_vlan_${r}`,
        values: { device: bridge, vlan: v[r], ports },
      });
  }
  for (const wan of ['wan', 'wan2']) if (cfg.network?.[wan]) o.set('network', wan, { disabled: '1' });
}

/** The networks a switch carries besides Home: those the device already had. */
export const sideNets = (cfg: Configs) => ['guest', 'iot'].filter((n) => cfg.network?.[n]);

/** The port the main router is behind, on a device that is not the router. */
export const uplinkPort = () => (PORTS.find((p) => p.uplink) ?? PORTS.find((p) => p.role === 'wan'))?.device;

export function proposed(cfg: Configs): boolean {
  return (
    !PORTS.some((p) => p.role === 'wan' || p.role === 'wan2') &&
    !sections(cfg, 'wireless', 'wifi-device').length &&
    PORTS.length >= MIN_PORTS
  );
}
