// The demo router: "Orbo Demo AX3000" (hostname orbo-home), OpenWrt 25.12.0, dual WAN on ports 1
// and 2, an Upstairs mesh node. Runtime facts that are not in UCI (DHCP results, link speeds) live here.
import type { BoardInfo, Feature, FeatureId } from '../../api/types';

export const BOARD: Omit<BoardInfo, 'hostname'> = {
  kernel: '6.12.58',
  system: 'ARMv8 Processor rev 4',
  model: 'Orbo Demo AX3000',
  board_name: 'orbo,demo-ax3000',
  rootfs_type: 'squashfs',
  release: {
    distribution: 'OpenWrt',
    version: '25.12.0',
    revision: 'r29456-4a1c2e5f0b',
    target: 'mediatek/filogic',
    description: 'OpenWrt 25.12.0 r29456-4a1c2e5f0b',
  },
};

/** Router uptime when the demo starts: 12 d 4 h (Main and Mesh boards). */
export const BOOT_UPTIME = (12 * 24 + 4) * 3600 + 17 * 60;

/** Seconds the router is unreachable after `system.reboot` (Maintenance: "about 1 minute"). */
export const REBOOT_SECONDS = 60;

export const MiB = 1024 * 1024;

export const MEMORY = {
  total: 512 * MiB,
  used: 210 * MiB,
  buffered: 9 * MiB,
  cached: 61 * MiB,
  shared: 3 * MiB,
};
/** Overlay: 22.2 of 32 MB used (Packages board). */
export const ROOT = { total: 32 * MiB, used: Math.round(22.2 * MiB) };
export const TMP = { total: 248 * MiB, used: 2 * MiB };

/** Physical ports, labelled as on the case. Roles and names are what the dashboard shows. */
export interface DemoPort {
  label: string;
  device: string;
  role: 'wan' | 'wan2' | 'lan' | 'iot' | 'guest';
  /** What is plugged in, as on the Main board. */
  peer: string;
  /** netifd speed, empty when nothing is plugged in. */
  speed: string;
  /** Mean traffic of the uplinks (the LAN ports are the sum of their clients). Mbit/s down/up. */
  mean?: [number, number];
  /** Port of the device running this demo page. */
  here?: boolean;
}

export const PORTS: DemoPort[] = [
  { label: '1', device: 'wan', role: 'wan', peer: 'Fiber ONT', speed: '1000F' },
  { label: '2', device: 'lan1', role: 'wan2', peer: 'Cable modem', speed: '1000F', mean: [0.004, 0.004] },
  { label: '3', device: 'lan2', role: 'lan', peer: 'NAS', speed: '2500F', here: true },
  { label: '4', device: 'lan3', role: 'lan', peer: 'Office switch (3 devices)', speed: '1000F' },
  { label: '5', device: 'lan4', role: 'iot', peer: 'Smart-home hub', speed: '100F' },
  { label: '6', device: 'lan5', role: 'guest', peer: 'Nothing plugged in', speed: '' },
];

/** Base MAC; devices and BSSIDs count up from it. */
export const MAC_BASE = [0xe4, 0x5f, 0x01, 0xa3, 0xf0, 0x10];
export function routerMac(offset: number): string {
  const b = [...MAC_BASE];
  b[5] = (b[5]! + offset) & 0xff;
  return b.map((x) => x.toString(16).padStart(2, '0').toUpperCase()).join(':');
}

/** What the two uplinks got over DHCP (Internet board). */
export const UPLINKS = {
  wan: {
    name: 'Fiber',
    ip: '84.12.53.201',
    mask: 22,
    gateway: '84.12.53.1',
    dns: ['84.12.0.53', '84.12.1.53'],
    /** Line rate, Mbit/s down/up. */
    line: [940, 320] as [number, number],
    latency: 8,
    uptime: BOOT_UPTIME - 75,
    ip6prefix: { address: '2a01:e0a:1f2:7c40::', mask: 56 },
    ip6: '2a01:e0a:1f2:7c00::1b4',
  },
  wan2: {
    name: 'Cable',
    ip: '78.40.11.9',
    mask: 24,
    gateway: '78.40.11.1',
    dns: ['78.40.0.53'],
    line: [300, 30] as [number, number],
    latency: 14,
    uptime: (3 * 24 + 1) * 3600 + 8 * 60,
  },
} as const;

/** The Upstairs node (Mesh board). Its own clients are in CLIENTS with `node: 'upstairs'`. */
export const MESH_NODE = {
  name: 'Upstairs node',
  model: 'Netgear RBS350',
  role: 'Orbo mesh satellite',
  mac: 'A0:40:A0:7C:31:5E',
  ip: '192.168.1.2',
  signal: -58,
  /** Backhaul rate, kbit/s (866 Mbps). */
  rate: 866_700,
  band: '5g' as const,
  channel: 44,
  uptime: 6 * 24 * 3600 + 2 * 3600,
};

/** Optional features (Packages board): everything is installed except per-device history. */
export const FEATURES: (Feature & { version: string })[] = [
  {
    id: 'mwan3',
    installed: true,
    packages: ['mwan3'],
    size: 23_000,
    installed_size: 64_512,
    version: '2.11.18-r1',
  },
  {
    id: 'mesh',
    installed: true,
    packages: ['wpad-mesh-mbedtls'],
    size: 402_000,
    installed_size: 839_680,
    version: '2025.08.26-r2',
  },
  {
    id: 'usteer',
    installed: true,
    packages: ['usteer'],
    size: 21_000,
    installed_size: 53_248,
    version: '2025.05.31-r1',
  },
  {
    id: 'sqm',
    installed: true,
    packages: ['sqm-scripts'],
    size: 14_000,
    installed_size: 34_816,
    version: '1.6.0-r3',
  },
  {
    id: 'wireguard',
    installed: true,
    packages: ['wireguard-tools'],
    size: 19_000,
    installed_size: 47_104,
    version: '1.0.20250521-r1',
  },
  {
    id: 'nlbwmon',
    installed: false,
    packages: ['nlbwmon'],
    size: 94_208,
    installed_size: 188_416,
    version: '2025.07.14-r1',
  },
  // internet (#42): Dynamic DNS is optional (not a dependency of orbo).
  {
    id: 'ddns',
    installed: false,
    packages: ['ddns-scripts'],
    size: 31_000,
    installed_size: 81_920,
    version: '2.8.2-r67',
  },
];

export const FEATURE_IDS: FeatureId[] = FEATURES.map((f) => f.id);

/** Kids group for parental controls: "Pause kids: 2 devices · next pause 21:00". */
export const PARENTAL = {
  group: 'Kids',
  devices: ['3C:22:FB:90:11:AE', '54:E1:AD:6F:03:77'],
  nextPause: '21:00',
};
