// switch mode (#401): a second demo device, a Realtek managed switch (4 SFP+ and 24 or 48 copper ports, no WAN
// port, no radio), shown by `demo.switchScenario`. The demo home's fixtures are swapped in place: the mock reads
// PORTS, CLIENTS, BOARD and SUGGESTED_ROLES everywhere.
import type { PortRole, UciConfig, UciSection } from '../../api/types';
import { CLIENTS, type DemoClient } from './clients';
import { BOARD, PORTS, type DemoPort } from './router';
import { SUGGESTED_ROLES } from './wizard';

export interface SwitchDevice {
  ports: number;
}

const HOME = {
  ports: [...PORTS],
  clients: [...CLIENTS],
  board: { ...BOARD },
  suggested: { ...SUGGESTED_ROLES },
};

const GB = 1e9;
type Network = DemoClient['network'];

// Port, what is plugged in, vendor, network, speed in Mbit/s, mean Mbit/s down and up.
const PLUGGED: [number, string, string, Network, number, number, number][] = [
  [3, 'Desk PC', 'Intel', 'lan', 1000, 42.6, 3.1],
  [4, 'NAS', 'Synology', 'lan', 1000, 12, 61.4],
  [5, 'Printer', 'Brother', 'lan', 100, 0, 0],
  [6, 'Living-room TV', 'Samsung', 'lan', 100, 24.2, 0.4],
  [7, 'Game console', 'Microsoft', 'lan', 1000, 8.7, 1.2],
  [9, 'Guest room socket', 'Dell', 'guest', 1000, 3.4, 0.6],
  [11, 'Smart-home hub', 'Signify', 'iot', 100, 0.1, 0.1],
  [12, 'Garden camera', 'Reolink', 'iot', 100, 0.2, 4.1],
  [13, 'Door camera', 'Reolink', 'iot', 100, 0.2, 3.8],
  [14, 'Garage camera', 'Reolink', 'iot', 100, 0.2, 3.9],
  [17, 'Work laptop', 'Apple', 'lan', 1000, 5.6, 2.2],
  [18, 'Media box', 'Apple', 'lan', 1000, 2.1, 0.1],
  [21, 'Heat pump', 'Daikin', 'iot', 10, 0, 0],
];
/** Behind the access point on port 2. */
const BEHIND_AP: [string, string, Network, number, number][] = [
  ['Pixel 8', 'Google', 'lan', 6.2, 0.8],
  ['Kids iPad', 'Apple', 'lan', 14.1, 0.6],
  ['Guest phone', 'Samsung', 'guest', 1.1, 0.2],
];

/** PoE (#402): watts by port; ports 1 to 24 can give power. */
export const POE_WATTS: Record<string, number> = { lan2: 9.4, lan12: 4.6, lan13: 4.2, lan14: 5.1 };
const POE_PORTS = 24;
const POE_BUDGET = '370';

const ROLE: Record<Network, PortRole> = { lan: 'lan', guest: 'guest', iot: 'iot' };

function client(
  i: number,
  name: string,
  vendor: string,
  network: Network,
  port: number,
  down: number,
  up: number,
) {
  const subnet = { lan: 1, guest: 40, iot: 30 }[network];
  return {
    name,
    vendor,
    hostname: name.toLowerCase().replace(/[^a-z0-9]+/g, '-'),
    ip: `192.168.${subnet}.${20 + i}`,
    mac: `54:AF:97:10:22:${(0x10 + i).toString(16).toUpperCase()}`,
    network,
    link: { kind: 'wired', device: `lan${port}` },
    usage24h: (down + up) * 0.6 * GB,
    down,
    up,
    icon: network === 'guest' ? 'guest' : network === 'iot' ? 'smart-home' : 'lan',
    firstSeen: 1_764_000_000 + i * 86_400,
  } as DemoClient;
}

const DEMO = {
  clients: [
    { ...client(0, 'Hall AP', 'GL.iNet', 'lan', 2, 0, 0), orbo: 'ap' as const },
    ...PLUGGED.map(([port, name, vendor, network, , down, up], i) =>
      client(i + 1, name, vendor, network, port, down, up),
    ),
    ...BEHIND_AP.map(([name, vendor, network, down, up], i) =>
      client(i + 40, name, vendor, network, 2, down, up),
    ),
  ],
};

function ports(count: number): DemoPort[] {
  return Array.from({ length: count }, (_, i): DemoPort => {
    const n = i + 1;
    const base = { label: String(n), device: `lan${n}`, role: 'lan' as const };
    if (n === 1) return { ...base, peer: 'Main router', speed: '1000F', uplink: true };
    if (n === 2) return { ...base, peer: 'Hall AP', speed: '1000F' };
    const p = PLUGGED.find((x) => x[0] === n);
    if (!p) return { ...base, peer: 'Nothing plugged in', speed: '' };
    return { ...base, peer: p[1], speed: `${p[4]}F`, ...(n === 3 ? { here: true } : {}) };
  });
}

/** The roles the scenario starts with once set up. */
export const switchRoles = (): Record<string, PortRole> =>
  Object.fromEntries(
    PORTS.map((p, i): [string, PortRole] => [
      p.device,
      i < 2 ? 'trunk' : ROLE[PLUGGED.find((x) => x[0] === i + 1)?.[3] ?? 'lan'],
    ]),
  );

/** Show this device (`undefined`: the demo home) in every view of the mock. */
export function useDevice(d: SwitchDevice | undefined): void {
  const to = d
    ? {
        ports: ports(d.ports),
        clients: DEMO.clients,
        board: {
          ...HOME.board,
          system: d.ports > 28 ? 'Realtek RTL8393M rev 0' : 'Realtek RTL8382M rev C',
          model: `Orbo Demo GS${d.ports}`,
          board_name: `orbo,demo-gs${d.ports}`,
          release: {
            ...HOME.board.release,
            target: d.ports > 28 ? 'realtek/rtl839x' : 'realtek/rtl838x',
          },
        },
        suggested: {} as Record<string, PortRole>,
      }
    : HOME;
  PORTS.splice(0, PORTS.length, ...to.ports);
  CLIENTS.splice(0, CLIENTS.length, ...to.clients);
  Object.assign(BOARD, to.board);
  for (const k of Object.keys(SUGGESTED_ROLES)) delete SUGGESTED_ROLES[k];
  Object.assign(
    SUGGESTED_ROLES,
    d ? Object.fromEntries(to.ports.map((p) => [p.device, 'lan'])) : to.suggested,
  );
}

/** The stock config of a Realtek switch: one VLAN-aware bridge `switch`, every port in VLAN 1, no Wi-Fi. */
export function switchConfigs(home: Record<string, UciConfig>, d: SwitchDevice): Record<string, UciConfig> {
  const lans = Array.from({ length: d.ports }, (_, i) => `lan${i + 1}:u*`);
  const s = (name: string, type: string, index: number, values: Omit<UciSection, '.name' | '.type'>) =>
    ({
      [name]: { '.name': name, '.type': type, '.anonymous': false, '.index': index, ...values },
    }) as UciConfig;
  const system = JSON.parse(JSON.stringify(home.system)) as UciConfig;
  for (const x of Object.values(system)) if (x['.type'] === 'system') x.hostname = 'orbo-switch';
  const keep = Object.fromEntries(
    Object.entries(home.dhcp ?? {}).filter(
      ([k, x]) => k === 'lan' || x['.type'] === 'dnsmasq' || x['.type'] === 'odhcpd',
    ),
  );
  const orbo = home.orbo ?? {};
  return {
    network: {
      ...s('loopback', 'interface', 0, { device: 'lo', proto: 'static', ipaddr: '127.0.0.1/8' }),
      ...s('switch', 'device', 1, { name: 'switch', type: 'bridge' }),
      ...s('lan_vlan', 'bridge-vlan', 2, { device: 'switch', vlan: '1', ports: lans }),
      ...s('lan', 'interface', 3, { device: 'switch.1', proto: 'static', ipaddr: '192.168.1.1/24' }),
    },
    dhcp: keep,
    firewall: home.firewall ?? {},
    system,
    // PoE (#402): as realtek-poe writes it on the first start.
    poe: {
      ...s('cfg_poe', 'global', 0, { budget: POE_BUDGET }),
      ...Object.assign(
        {},
        ...Array.from({ length: Math.min(POE_PORTS, d.ports) }, (_, i) =>
          s(`cfg_poe${i + 1}`, 'port', i + 1, {
            id: String(i + 1),
            name: `lan${i + 1}`,
            enable: '1',
            poe_plus: '1',
          }),
        ),
      ),
    },
    orbo: orbo.main ? { main: { ...orbo.main } } : {},
  };
}
