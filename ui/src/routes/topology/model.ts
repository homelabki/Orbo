// Topology (#37): the network as a tree. Internet → uplinks → this router → Ethernet ports (with what is
// plugged in and the wired devices behind each) and the router's Wi-Fi bands (with their devices by
// network). No mesh nodes (#138). Pure, no Svelte.
import type { Client, PortInfo, WanOverview, WanStatus, WifiBand, WirelessStatus } from '$api';
import { t } from '$i18n';
import type { Role } from '$lib/components/RoleTag.svelte';
import { shownUplinks } from '$lib/uplinks';

export type Net = 'lan' | 'guest' | 'iot' | 'other';
export type LinkStyle = 'active' | 'standby' | 'down' | 'idle' | 'wired' | 'wifi';
export type Filter = 'all' | 'wired' | 'wifi';

export interface Device {
  mac: string;
  name: string;
  net: Net;
  ip?: string;
}

export interface UplinkNode {
  kind: 'uplink';
  id: string;
  name: string;
  role: Role;
  port?: string;
  style: LinkStyle;
  state: 'online' | 'standby' | 'offline' | 'disabled';
  /** Wired uplink whose port has no cable (carrier down). */
  noCable: boolean;
  uplink: WanStatus;
}

export interface PortNode {
  kind: 'port';
  id: string;
  label: string;
  name: string;
  role: Role;
  speed?: number;
  /** Devices the bridge sees behind it (a switch shows several). */
  seen: number;
  devices: Device[];
  here: boolean;
}

export interface BandNode {
  kind: 'band';
  id: string;
  band: WifiBand;
  channel?: number | string;
  ssids: string[];
  devices: Device[];
}

export interface Topology {
  /** Every uplink (the Internet panel lists them all). */
  uplinks: UplinkNode[];
  /** The uplinks the map draws as Internet links: `shownUplinks` (`$lib/uplinks`). The Internet panel lists all. */
  links: UplinkNode[];
  ports: PortNode[];
  /** LAN-side ports with nothing plugged in. */
  emptyPorts: number;
  bands: BandNode[];
  /** Online devices placed nowhere above (connection unknown). */
  other: Device[];
  online: number;
  wired: number;
  wifi: number;
  total: number;
}

const netOf = (c: Client): Net =>
  c.network === 'lan' || c.network === 'guest' || c.network === 'iot' ? c.network : 'other';

export const netRole = (n: Net): Role => (n === 'other' ? 'off' : n);
export const netLabel = (n: Net) => t(`topology.net.${n}`);

function uplinkState(u: WanStatus): UplinkNode['state'] {
  if (u.mwan3 === 'disabled') return 'disabled';
  if (!u.up || u.mwan3 === 'offline') return 'offline';
  return u.mwan3 === 'standby' ? 'standby' : 'online';
}

const byName = (a: Device, b: Device) =>
  a.name.localeCompare(b.name, undefined, { sensitivity: 'base', numeric: true });

export function build(input: {
  wan?: WanOverview;
  ports?: PortInfo[];
  clients?: Client[];
  wireless?: WirelessStatus;
  /** Live channel per radio (`iwinfo info`), when known. */
  channels?: Record<string, number>;
}): Topology {
  const clients = input.clients ?? [];
  const online = clients.filter((c) => c.online);
  const dev = (c: Client): Device => ({
    mac: c.mac,
    name: c.name,
    net: netOf(c),
    ...(c.ipv4 ? { ip: c.ipv4 } : {}),
  });

  const shown = input.wan ? shownUplinks(input.wan) : [];
  const uplinks: UplinkNode[] = (input.wan?.uplinks ?? []).map((u) => {
    const state = uplinkState(u);
    const port = (input.ports ?? []).find((p) => p.device === u.device || (!!u.port && p.label === u.port));
    return {
      kind: 'uplink',
      id: `uplink:${u.interface}`,
      name: u.name || t(`internet.uplink.${u.interface}`),
      role: u.interface === 'wan2' ? 'wan2' : 'wan',
      ...(u.port ? { port: u.port } : {}),
      style:
        state === 'online'
          ? 'active'
          : state === 'standby'
            ? 'standby'
            : state === 'disabled'
              ? 'idle'
              : 'down',
      state,
      noCable: !!port && !port.carrier && state !== 'online',
      uplink: u,
    };
  });

  const placed = new Set<string>();
  const lanPorts = (input.ports ?? []).filter((p) => p.role !== 'wan' && p.role !== 'wan2');
  const ports: PortNode[] = lanPorts
    .filter((p) => p.carrier)
    .map((p) => {
      const devices = online
        .filter((c) => c.connection.type === 'wired' && c.connection.device === p.device)
        .map(dev)
        .sort(byName);
      devices.forEach((d) => placed.add(d.mac));
      return {
        kind: 'port',
        id: `port:${p.device}`,
        label: p.label,
        name: p.name || (devices.length === 1 ? devices[0]!.name : t('topology.port.plugged')),
        role: p.role,
        ...(p.speed ? { speed: p.speed } : {}),
        seen: Math.max(p.devices, devices.length),
        devices,
        here: p.is_request_port,
      };
    });

  const bands: BandNode[] = [];
  for (const [radio, r] of Object.entries(input.wireless ?? {})) {
    const band = r.config.band;
    if (!band || band === '60g' || r.disabled) continue;
    const aps = r.interfaces.filter((i) => i.config.mode === 'ap');
    const ifnames = new Set(aps.map((i) => i.ifname).filter(Boolean));
    const devices = online
      .filter(
        (c) =>
          c.connection.type === 'wifi' &&
          (c.connection.ifname ? ifnames.has(c.connection.ifname) : c.connection.band === band),
      )
      .map(dev)
      .sort(byName);
    devices.forEach((d) => placed.add(d.mac));
    const ch = input.channels?.[radio] ?? r.config.channel;
    bands.push({
      kind: 'band',
      id: `band:${radio}`,
      band,
      ...(ch !== undefined && ch !== 'auto' ? { channel: ch } : {}),
      ssids: [...new Set(aps.map((i) => i.config.ssid).filter((s): s is string => !!s))],
      devices,
    });
  }
  const order: WifiBand[] = ['2g', '5g', '6g'];
  bands.sort((a, b) => order.indexOf(a.band) - order.indexOf(b.band));

  const other = online
    .filter((c) => !placed.has(c.mac))
    .map(dev)
    .sort(byName);
  return {
    uplinks,
    // One link outside dual WAN, the same rule as the dashboard (`$lib/uplinks`, #199, #217).
    links: uplinks.filter((n) => shown.includes(n.uplink)),
    ports,
    emptyPorts: lanPorts.filter((p) => !p.carrier).length,
    bands,
    other,
    online: online.length,
    wired: online.filter((c) => c.connection.type === 'wired').length,
    wifi: online.filter((c) => c.connection.type === 'wifi').length,
    total: clients.length,
  };
}

/** Devices of one branch grouped by network, Home first. */
export function byNet(devices: Device[]): { net: Net; devices: Device[] }[] {
  const order: Net[] = ['lan', 'guest', 'iot', 'other'];
  return order
    .map((net) => ({ net, devices: devices.filter((d) => d.net === net) }))
    .filter((g) => g.devices.length);
}

export const bandLabel = (b: WifiBand) => t(`topology.band.${b}`);

/** "1 Gbps", "2.5 Gbps", "100 Mbps". */
export function linkSpeed(mbit: number | undefined): string {
  if (!mbit) return '';
  return mbit >= 1000
    ? t('topology.gbps', { n: +(mbit / 1000).toFixed(1) })
    : t('topology.mbps', { n: mbit });
}

export const devicesText = (n: number) => (n === 1 ? t('topology.devOne') : t('topology.devs', { n }));

/** Headline: "2 uplinks, 3 Wi-Fi bands and 25 devices". */
export function headline(tp: Topology): string {
  return t('topology.headline', {
    uplinks: tp.links.length === 1 ? t('topology.uplinkOne') : t('topology.uplinks', { n: tp.links.length }),
    bands: tp.bands.length === 1 ? t('topology.bandOne') : t('topology.bands', { n: tp.bands.length }),
    devices: devicesText(tp.online),
  });
}

/** Ids of the nodes in reading order, for arrow-key navigation. */
export function nodeOrder(tp: Topology, filter: Filter): string[] {
  return [
    'internet',
    ...tp.links.map((u) => u.id),
    'router',
    ...(filter === 'wifi' ? [] : tp.ports.map((p) => p.id)),
    ...(filter === 'wired' ? [] : tp.bands.map((b) => b.id)),
  ];
}

/** Next node for an arrow / Home / End key, or null for other keys. */
export function step(order: string[], current: string, key: string): string | null {
  const i = order.indexOf(current);
  if (key === 'Home') return order[0] ?? null;
  if (key === 'End') return order.at(-1) ?? null;
  if (key === 'ArrowRight' || key === 'ArrowDown') return order[Math.min(order.length - 1, i + 1)] ?? null;
  if (key === 'ArrowLeft' || key === 'ArrowUp') return order[Math.max(0, i - 1)] ?? null;
  return null;
}
