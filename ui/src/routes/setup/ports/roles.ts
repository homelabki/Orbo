// Logic of the Port roles step (#24): what each role means, one Internet and one Backup internet port at
// most, which changes would cut this page off, the networks that result and the DSA / bridge-VLAN mapping
// shown under "Advanced details" (the same mapping as `orbo.ports`, docs/api.md › orbo.ports).
import {
  backend,
  type PortInfo,
  type PortRole,
  type PortRoles,
  type WizardIssue,
  type WizardPlan,
} from '$api';
import { t } from '$i18n';
import type { IconName } from '$lib/icons';

/** Roles in the order of the choices (W3) and of the network summary. */
export const ROLES: PortRole[] = ['wan', 'wan2', 'lan', 'guest', 'iot', 'off'];

export const ROLE_ICON: Record<PortRole, IconName> = {
  wan: 'internet',
  wan2: 'backup',
  lan: 'home',
  guest: 'guest',
  iot: 'smart-home',
  off: 'power',
};

/** Bridge VLAN of each LAN-side role once VLAN filtering is on. */
export const VLAN: Partial<Record<PortRole, number>> = { lan: 1, iot: 30, guest: 40 };

const UNIQUE: PortRole[] = ['wan', 'wan2'];

/** "1 Gbps", "2.5 Gbps", "100 Mbps". */
export function speedLabel(mbit: number | undefined): string {
  if (!mbit) return '';
  return mbit >= 1000
    ? t('setup.ports.speed.gbps', { n: +(mbit / 1000).toFixed(1) })
    : t('setup.ports.speed.mbps', { n: mbit });
}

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
  parts.push(p.carrier ? speedLabel(p.speed) || t('ports.linkUp') : t('ports.noLink'));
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
  return !!p?.is_request_port && role !== 'lan';
}

export interface NetworkRow {
  role: PortRole;
  /** "Port 1", "Ports 4 (new), 6". */
  ports: string;
  /** A port joins this network with the new roles. */
  changed: boolean;
}

/** The networks the roles make, in `ROLES` order, only those with a port. */
export function networks(ports: PortInfo[], roles: PortRoles): NetworkRow[] {
  const rows: NetworkRow[] = [];
  for (const role of ROLES) {
    const mine = ports.filter((p) => (roles[p.device] ?? p.role) === role);
    if (!mine.length) continue;
    const labels = mine.map((p) =>
      p.role !== role ? t('setup.ports.net.new', { label: p.label }) : p.label,
    );
    rows.push({
      role,
      ports: t(mine.length === 1 ? 'setup.ports.net.one' : 'setup.ports.net.many', {
        list: labels.join(', '),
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
  for (const p of ports.filter((x) => role(x) === 'off'))
    lines.push(`config device          option name ${q(p.device)}  option enabled '0'`);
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
  const dev = /^ports\.roles\.(.+)$/.exec(i.field)?.[1];
  const label = ports.find((p) => p.device === dev)?.label ?? dev ?? '';
  const key = `setup.ports.error.${i.code}`;
  const msg = t(key, { ...i.params, label });
  return msg === key ? t('setup.ports.error.invalid', { label }) : msg;
}
