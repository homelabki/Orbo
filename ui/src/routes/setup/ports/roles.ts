// Logic of the Port roles step (#24): what each role means, one Internet and one Backup internet port at
// most, which changes would cut this page off, the networks that result and the DSA / bridge-VLAN mapping
// shown under "Advanced details" (the same mapping as `orbo.ports`, docs/api.md › orbo.ports).
import {
  backend,
  type PortInfo,
  type PortRole,
  type PortRoles,
  type TvService,
  type WizardIssue,
  type WizardPlan,
} from '$api';
import { t } from '$i18n';
import type { Port } from '$lib/components/PortPanel.svelte';
import { linkSpeed, shortSpeed } from '$lib/units';

/** Roles in the order of the choices (W3) and of the network summary. */
export const ROLES: PortRole[] = ['wan', 'wan2', 'lan', 'guest', 'iot', 'tv', 'off'];

/** Switch mode (#401): no Internet port; a trunk carries every network. */
export const SWITCH_ROLES: PortRole[] = ['lan', 'trunk', 'guest', 'iot', 'off'];

/** On the home network: this page stays reachable through such a port. */
export const isHome = (role: PortRole | undefined) => role === 'lan' || role === 'trunk';

/**
 * Roles from the other mode, in this one: an uplink becomes a home port on a switch, a trunk on a router. A TV
 * box port (#425) too on a switch, and with `tv` false: no provider with a TV service.
 */
export function rolesForMode(roles: PortRoles, isSwitch: boolean, tv = true): PortRoles {
  const drop: PortRole[] = isSwitch ? ['wan', 'wan2', 'tv'] : tv ? ['trunk'] : ['trunk', 'tv'];
  return Object.fromEntries(Object.entries(roles).map(([d, r]) => [d, drop.includes(r) ? 'lan' : r]));
}

/** The provider of an uplink that has a TV service (#425): a port can then be the TV box's. */
export function tvProvider(internet: WizardPlan['internet']): TvService['provider'] | undefined {
  for (const u of internet?.uplinks ?? [])
    if (u.proto === 'dhcp' && (u.orange || u.bouygues)) return u.orange ? 'orange' : 'bouygues';
  return undefined;
}

/** A port as the panel draws it. */
export const panelPort = (p: PortInfo, role: PortRole = p.role): Port => ({
  label: p.label,
  role,
  link: p.carrier ? 'up' : 'down',
  speed: linkSpeed(p.speed),
  short: shortSpeed(p.speed),
  here: p.is_request_port,
  ...(p.uplink ? { marks: [{ icon: 'internet', label: t('ports.uplink') }] } : {}),
});

/** Bridge VLAN of each LAN-side role once VLAN filtering is on. */
export const VLAN: Partial<Record<PortRole, number>> = { lan: 1, iot: 30, guest: 40 };

const UNIQUE: PortRole[] = ['wan', 'wan2'];

/** What is plugged in, by use: "Fiber ONT", else "3 devices", "Plugged in" or "Not in use". */
export function portName(p: PortInfo): string {
  if (p.name) return p.name;
  if (!p.carrier) return t('setup.ports.name.unused');
  return p.devices > 0 ? t('setup.ports.devices', { count: p.devices }) : t('setup.ports.name.unknown');
}

/** "Office switch, 3 devices, 1 Gbps" (the name is left out when it already is the device count). */
export function portSummary(p: PortInfo): string {
  const parts = [portName(p)];
  if (p.name && p.devices > 0)
    parts.push(t(p.devices === 1 ? 'setup.ports.device' : 'setup.ports.devices', { count: p.devices }));
  parts.push(p.carrier ? linkSpeed(p.speed) || t('ports.linkUp') : t('ports.noLink'));
  return parts.join(', ');
}

/**
 * Give `device` the role `role`. Internet and Backup internet belong to one port each: the port that had it
 * becomes a home port, or takes the Backup role when that is what this port had (so the two swap). Returns the new
 * roles and the port that was changed as a side effect.
 */
export function assignRole(
  roles: PortRoles,
  device: string,
  role: PortRole,
): { roles: PortRoles; swapped?: string } {
  const before = roles[device] ?? 'lan';
  const next = { ...roles, [device]: role };
  if (!UNIQUE.includes(role) || before === role) return { roles: next };
  const other = Object.keys(roles).find((d) => d !== device && roles[d] === role);
  if (!other) return { roles: next };
  // Internet ↔ Backup internet swap; any other port that loses its line becomes a home port.
  next[other] = UNIQUE.includes(before) ? before : 'lan';
  return { roles: next, swapped: other };
}

/** This page would stop loading after apply: the browser's port leaves the home network. */
export function cutsConnection(p: PortInfo | undefined, role: PortRole): boolean {
  return !!p?.is_request_port && !isHome(role);
}

export interface NetworkRow {
  role: PortRole;
  /** "Port 1", "Ports 4 (new), 6". */
  ports: string;
  /** A port joins this network with the new roles. */
  changed: boolean;
}

/** A longer list of ports is written as ranges. */
const MANY = 8;

/** "1, 3–12, 15": neighbours on the panel, as a range from three on. */
export function ranges(ports: Pick<PortInfo, 'label' | 'index'>[]): string {
  const runs: (typeof ports)[] = [];
  for (const p of ports) {
    const run = runs.at(-1);
    if (run && run.at(-1)!.index === p.index - 1) run.push(p);
    else runs.push([p]);
  }
  return runs
    .flatMap((r) => (r.length > 2 ? [`${r[0]!.label}–${r.at(-1)!.label}`] : r.map((p) => p.label)))
    .join(', ');
}

/** The networks the roles make, in `ROLES` order, only those with a port. */
export function networks(ports: PortInfo[], roles: PortRoles, order: PortRole[] = ROLES): NetworkRow[] {
  const rows: NetworkRow[] = [];
  for (const role of order) {
    const mine = ports.filter((p) => (roles[p.device] ?? p.role) === role);
    if (!mine.length) continue;
    const labels = mine.map((p) =>
      p.role !== role ? t('setup.ports.net.new', { label: p.label }) : p.label,
    );
    rows.push({
      role,
      ports: t(mine.length === 1 ? 'setup.ports.net.one' : 'setup.ports.net.many', {
        list: labels.length > MANY ? ranges(mine) : labels.join(', '),
      }),
      changed: mine.some((p) => p.role !== role),
    });
  }
  return rows;
}

/** What `orbo.ports` writes for these roles, in UCI terms ("Advanced details"). */
export function mapping(ports: PortInfo[], roles: PortRoles): string {
  const role = (p: PortInfo) => roles[p.device] ?? p.role;
  const q = (s: string) => `'${s}'`;
  const lines = [
    `/etc/config/network  (DSA: ${ports.map((p) => `${t('ports.port', { label: p.label })} = ${p.device}`).join(', ')})`,
  ];
  const bridged = ports.filter((p) => VLAN[role(p)] !== undefined);
  const filtering = bridged.some((p) => role(p) !== 'lan');
  lines.push(
    `config device          option name 'br-lan'  option type 'bridge'  list ports ${bridged.map((p) => q(p.device)).join(' ') || "''"}`,
  );
  if (filtering)
    for (const r of ['lan', 'iot', 'guest'] as const) {
      const members = bridged.filter((p) => role(p) === r);
      if (!members.length && r !== 'lan') continue;
      const moved = members.filter((p) => p.role !== r && VLAN[p.role] !== undefined);
      const note = moved.length
        ? `  (${moved.map((p) => `${p.device} ${t('setup.ports.adv.was', { vlan: VLAN[p.role]! })}`).join(', ')})`
        : '';
      lines.push(
        `config bridge-vlan     option device 'br-lan'  option vlan ${q(String(VLAN[r]))}  list ports ${members.map((p) => q(`${p.device}:u*`)).join(' ') || "''"}    # ${t(`setup.ports.net.${r}`)}${note}`,
      );
    }
  for (const id of ['wan', 'wan2'] as const) {
    const p = ports.find((x) => role(x) === id);
    if (p) lines.push(`config interface ${q(id)}  option device ${q(p.device)}`);
  }
  const tv = ports.filter((p) => role(p) === 'tv'); // TV box port (#425)
  if (tv.length)
    lines.push(
      `config device          option name 'br-orbo-tv'  option type 'bridge'  list ports ${tv.map((p) => q(p.device)).join(' ')}`,
    );
  for (const p of ports.filter((x) => role(x) === 'off'))
    lines.push(`config device          option name ${q(p.device)}  option enabled '0'`);
  return lines.join('\n');
}

/** The same in switch mode (`orbo.switchmode`): one VLAN-aware bridge, trunks tagged. */
export function switchMapping(ports: PortInfo[], roles: PortRoles): string {
  const role = (p: PortInfo) => roles[p.device] ?? p.role;
  const lines = ports.length ? [`/etc/config/network  (${ports[0]!.device} … ${ports.at(-1)!.device})`] : [];
  for (const r of ['lan', 'iot', 'guest'] as const) {
    const members = ports.flatMap((p) =>
      role(p) === r || (r === 'lan' && role(p) === 'trunk')
        ? [`'${p.device}:u*'`]
        : r !== 'lan' && role(p) === 'trunk'
          ? [`'${p.device}:t'`]
          : [],
    );
    if (members.length)
      lines.push(
        `config bridge-vlan     option vlan '${VLAN[r]}'  list ports ${members.join(' ')}    # ${t(`setup.ports.net.${r}`)}`,
      );
  }
  const off = ports.filter((p) => role(p) === 'off');
  if (off.length) lines.push(`# ${t('setup.ports.net.off')}: ${off.map((p) => p.device).join(' ')}`);
  return lines.join('\n');
}

/**
 * The router's blocking problems with these roles (`wizard.validate`, issues of the `ports` step). `no-wan`
 * is left out: a router can get its internet over Wi-Fi, which the next step decides.
 */
export async function portIssues(base: WizardPlan | null, plan: Partial<WizardPlan>): Promise<WizardIssue[]> {
  if (!base) return [];
  const r = await backend.wizard.validate({ ...base, ...plan });
  if (!r.ok) return [];
  return r.data.errors.filter((i) => i.step === 'ports' && i.code !== 'no-wan');
}

/** Message for a router issue: `setup.ports.error.<code>`, else a generic one. */
export function issueMessage(i: WizardIssue, ports: PortInfo[]): string {
  // switch mode (#401): a problem of all the ports together
  if (i.code === 'no-home') return t('setup.ports.error.no-home');
  if (i.field === 'ports.tv.serial') return t('tv.error.serial'); // #425
  const dev = /^ports\.roles\.(.+)$/.exec(i.field)?.[1];
  const label = ports.find((p) => p.device === dev)?.label ?? dev ?? '';
  const key = `setup.ports.error.${i.code}`;
  const msg = t(key, { ...i.params, label });
  return msg === key ? t('setup.ports.error.invalid', { label }) : msg;
}
