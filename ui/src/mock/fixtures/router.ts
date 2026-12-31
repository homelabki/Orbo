// The demo router: "Orbo Demo AX3000" (hostname orbo-home), OpenWrt 25.12.0, dual WAN on ports 1
// and 2. Runtime facts that are not in UCI (DHCP results, link speeds) live here.
import type { BoardInfo, Feature } from '../../api/types';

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

/** Router uptime when the demo starts: 12 d 4 h (Main board). */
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
  /** switch mode (#401): the main router is on this port. */
  uplink?: boolean;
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

/** What the Wi-Fi uplink gets from the network it joins (Internet board › Join a Wi-Fi network, #182). */
export const WWAN_UPLINK = {
  ip: '192.168.43.27',
  mask: 24,
  gateway: '192.168.43.1',
  dns: ['192.168.43.1'],
  line: [120, 40] as [number, number],
  latency: 22,
  uptime: 0,
  /** Wi-Fi uplink (#292): the station's link (5 GHz, 2×2 VHT80 at a modest signal), never speed-tested. */
  device: 'phy1-sta0',
  link: { down: 433_300_000, up: 390_000_000, signal: -61, band: '5g' },
} as const;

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
  // router packages (#403)
  {
    id: 'doh',
    installed: true,
    packages: ['https-dns-proxy'],
    size: 21_000,
    installed_size: 41_984,
    version: '2025.06.22-r1',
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
  // vpn clients (#53): the OpenVPN client is optional; the VPN board's install card says 180 KB.
  {
    id: 'openvpn',
    installed: false,
    packages: ['openvpn-mbedtls'],
    size: 96_256,
    installed_size: 184_320,
    version: '2.6.14-r1',
  },
  // upnp (#51): miniupnpd is optional; the demo home has it, as on the Firewall board.
  {
    id: 'upnp',
    installed: true,
    packages: ['miniupnpd-nftables'],
    size: 52_000,
    installed_size: 122_880,
    version: '2.3.9-r2',
  },
  // casting and printers (#362): optional, not installed, so the Firewall screen shows its install card.
  {
    id: 'reflector',
    installed: false,
    packages: ['avahi-nodbus-daemon'],
    size: 176_000,
    installed_size: 430_080,
    version: '0.9_rc5-r1',
  },
  // banip (#364): optional, not installed, so the Firewall screen shows the install step. With gawk.
  {
    id: 'banip',
    installed: false,
    packages: ['banip'],
    size: 322_000,
    installed_size: 942_080,
    version: '1.9.2-r6',
  },
  // apps (#78): netifyd is optional; the demo home has it on, so the Apps screen shows data.
  {
    id: 'netifyd',
    installed: true,
    packages: ['netifyd'],
    size: 412_000,
    installed_size: 1_196_032,
    version: '4.4.7-r1',
  },
  // storage (#77): USB drives, SMB and DLNA are optional; the demo has a drive shared over SMB and
  // no DLNA yet, so the USB & sharing screen shows both states.
  {
    id: 'storage',
    installed: true,
    packages: [
      'block-mount',
      'kmod-usb-storage',
      'kmod-fs-vfat',
      'kmod-fs-exfat',
      'kmod-fs-ext4',
      'kmod-fs-ntfs3',
    ],
    size: 362_000,
    installed_size: 583_680,
    version: '2025.10.06-r1',
  },
  {
    id: 'smb',
    installed: true,
    packages: ['ksmbd-server'],
    size: 98_304,
    installed_size: 184_320,
    version: '3.5.3-r1',
  },
  {
    id: 'dlna',
    installed: false,
    packages: ['minidlna'],
    size: 172_032,
    installed_size: 409_600,
    version: '1.3.3-r4',
  },
  // install space (#251): not installed, so the Space for apps card shows the install step.
  {
    id: 'extroot',
    installed: false,
    packages: ['e2fsprogs', 'block-mount'],
    size: 412_000,
    installed_size: 1_052_672,
    version: '1.47.3-r1',
  },
  {
    id: 'ubi',
    installed: false,
    packages: ['ubi-utils', 'block-mount'],
    size: 98_000,
    installed_size: 266_240,
    version: '2.3.0-r1',
  },
  // terminal (#202): not installed, so the Terminal screen shows its install card. Orbo's build
  // orbo-ttyd (#284): one static binary, no dependencies.
  {
    id: 'terminal',
    installed: false,
    packages: ['orbo-ttyd'],
    variant: 'small',
    size: 560_000,
    installed_size: 1_200_000,
    version: '1.7.7-r1',
  },
  // notifications (#253): msmtp not installed, so the e-mail channel shows its install card.
  {
    id: 'email',
    installed: false,
    packages: ['msmtp'],
    size: 1_490_000,
    installed_size: 3_620_000,
    version: '1.8.26-r1',
  },
  /* Free (#425): optional, one for a shared address and one for a full one. */
  {
    id: 'map',
    installed: false,
    packages: ['map'],
    size: 61_440,
    installed_size: 143_360,
    version: '7',
  },
  {
    id: 'dslite',
    installed: false,
    packages: ['ds-lite'],
    size: 27_648,
    installed_size: 61_440,
    version: '9',
  },
  /* bridge mode (#232): optional, not a dependency of orbo. */
  {
    id: 'relayd',
    installed: false,
    packages: ['relayd'],
    size: 10_240,
    installed_size: 24_576,
    version: '2024.02.26~ad0b25ad-r1',
  },
  /* mesh (#250): optional, replaces the stock wpad-basic-mbedtls (orbo never depends on a wpad variant). */
  {
    id: 'mesh',
    installed: false,
    packages: ['wpad-mesh-mbedtls'],
    size: 412_000,
    installed_size: 307_200,
    version: '2025.08.26~ced4f5c4-r1',
  },
  /* mesh networks (#367): optional, with kmod-vxlan and its tunnel modules. */
  {
    id: 'vxlan',
    installed: false,
    packages: ['vxlan'],
    size: 52_000,
    installed_size: 145_408,
    version: '7',
  },
  // backups (#255): optional tools for remote copies; none in the demo home (WebDAV needs nothing).
  {
    id: 'backup-crypt',
    installed: false,
    packages: ['ccrypt'],
    size: 20_480,
    installed_size: 40_960,
    version: '1.11-r4',
  },
  {
    id: 'backup-smb',
    installed: false,
    packages: ['cifsmount'],
    size: 133_120,
    installed_size: 389_120,
    version: '7.0-r1',
  },
  {
    id: 'backup-sftp',
    installed: false,
    packages: ['openssh-sftp-client', 'openssh-client', 'openssh-keygen'],
    size: 1_720_320,
    installed_size: 4_403_200,
    version: '10.0_p1-r1',
  },
  // tailscale (#209): optional (Orbo's slim build); the demo home has it, signed in, so the Tailscale screen
  // shows a tailnet.
  {
    id: 'tailscale',
    installed: true,
    packages: ['orbo-tailscale'],
    size: 6_150_000,
    installed_size: 6_200_000,
    variant: 'small',
    version: '1.104.6-r1',
  },
  // home assistant (#258): the MQTT client is optional; the demo home has not set Home Assistant up yet.
  {
    id: 'mqtt',
    installed: false,
    packages: ['mosquitto-client-nossl'],
    size: 40_960,
    installed_size: 102_400,
    version: '2.0.23-r1',
  },
  {
    id: 'mqtt_tls',
    installed: false,
    packages: ['mosquitto-client-ssl'],
    size: 720_000,
    installed_size: 1_650_000,
    version: '2.0.23-r1',
  },
];

/* upnp (#51): the Game console's two ports on the Firewall board (miniupnpd's lease file). */
export const UPNP_MAPPINGS = [
  { proto: 'UDP' as const, ext_port: 3074, ip: '192.168.1.38', port: 3074, description: 'Xbox' },
  { proto: 'TCP' as const, ext_port: 3075, ip: '192.168.1.38', port: 3075, description: 'Xbox' },
];

/** Kids group for parental controls: "Pause kids: 2 devices · next pause 21:00". */
export const PARENTAL = {
  group: 'Kids',
  devices: ['3C:22:FB:90:11:AE', '54:E1:AD:6F:03:77'],
  nextPause: '21:00',
};
