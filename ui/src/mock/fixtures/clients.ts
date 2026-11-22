// The 25 known devices of the demo home, as on the Clients board. 24 are online: 19 on Wi-Fi
// (13 on the main router, 6 on the Upstairs node) and 5 wired. "Old tablet" is offline and blocked.
// Home 15, Guest 4, Smart home 6. Everything else (leases, hints, stations, port traffic) is derived
// from this list so the numbers agree on every screen.

export type ClientNetwork = 'lan' | 'guest' | 'iot';
export type Band = '2g' | '5g' | '6g';

export type ClientLink =
  | { kind: 'wifi'; node: 'main' | 'upstairs'; band: Band; signal: number }
  | { kind: 'wired'; /** Netifd device of the port, see PORTS. */ device: string }
  | { kind: 'offline' };

export interface DemoClient {
  name: string;
  vendor: string;
  /** DHCP hostname the device sends. */
  hostname: string;
  ip: string;
  mac: string;
  network: ClientNetwork;
  link: ClientLink;
  /** Bytes over the last 24 h (Clients board "Usage 24 h"). */
  usage24h: number;
  /** Mean speeds right now, Mbit/s, from the device's point of view. */
  down: number;
  up: number;
  icon: string;
  blocked?: boolean;
  /** Joined this week. */
  isNew?: boolean;
  /** First seen, Unix seconds. */
  firstSeen: number;
}

const GB = 1e9;
const MB = 1e6;
const day = (d: string) => Math.floor(Date.parse(d + 'T08:00:00Z') / 1000);

const wifi = (node: 'main' | 'upstairs', band: Band, signal: number): ClientLink => ({
  kind: 'wifi',
  node,
  band,
  signal,
});
const wired = (device: string): ClientLink => ({ kind: 'wired', device });

// prettier-ignore
export const CLIENTS: DemoClient[] = [
  { name: 'Living-room TV', vendor: 'Samsung', hostname: 'Samsung-TV', ip: '192.168.1.42', mac: '8C:79:F5:1A:22:41', network: 'lan', link: wifi('main', '5g', -52), usage24h: 18.4 * GB, down: 38.4, up: 0.6, icon: 'clients', firstSeen: day('2025-12-24') },
  { name: 'Work laptop', vendor: 'Apple', hostname: 'Work-MacBook-Pro', ip: '192.168.1.23', mac: 'F0:18:98:4C:9E:10', network: 'lan', link: wifi('main', '5g', -47), usage24h: 9.7 * GB, down: 96.2, up: 9.4, icon: 'clients', firstSeen: day('2026-01-05') },
  { name: 'Kids iPad', vendor: 'Apple', hostname: 'Kids-iPad', ip: '192.168.1.57', mac: '3C:22:FB:90:11:AE', network: 'lan', link: wifi('upstairs', '5g', -63), usage24h: 6.1 * GB, down: 54.1, up: 1.2, icon: 'clients', firstSeen: day('2026-08-14') },
  { name: 'NAS', vendor: 'Synology', hostname: 'nas', ip: '192.168.1.10', mac: '00:11:32:8E:4F:02', network: 'lan', link: wired('lan2'), usage24h: 4.8 * GB, down: 12.0, up: 24.8, icon: 'backup', firstSeen: day('2025-11-02') },
  { name: 'Pixel 8', vendor: 'Google', hostname: 'Pixel-8', ip: '192.168.1.61', mac: 'D4:3A:2C:6E:55:18', network: 'lan', link: wifi('main', '6g', -49), usage24h: 3.2 * GB, down: 22.3, up: 1.1, icon: 'clients', firstSeen: day('2026-03-11') },
  { name: 'Game console', vendor: 'Microsoft', hostname: 'Xbox', ip: '192.168.1.38', mac: '7C:ED:8D:4A:77:10', network: 'lan', link: wired('lan3'), usage24h: 2.9 * GB, down: 41.7, up: 2.3, icon: 'lan', firstSeen: day('2025-12-25') },
  { name: "Sam's iPhone", vendor: 'Apple', hostname: 'Sams-iPhone', ip: '192.168.1.64', mac: 'A8:5C:2C:71:0B:9E', network: 'lan', link: wifi('upstairs', '5g', -58), usage24h: 2.4 * GB, down: 9.8, up: 0.7, icon: 'clients', firstSeen: day('2026-02-19') },
  { name: 'MacBook Air', vendor: 'Apple', hostname: 'MacBook-Air', ip: '192.168.1.27', mac: '14:7D:DA:22:6C:31', network: 'lan', link: wifi('upstairs', '5g', -61), usage24h: 1.9 * GB, down: 14.6, up: 1.9, icon: 'clients', firstSeen: day('2026-04-02') },
  { name: 'Apple TV', vendor: 'Apple', hostname: 'Apple-TV', ip: '192.168.1.44', mac: '90:DD:5D:3A:18:C2', network: 'lan', link: wired('lan3'), usage24h: 1.6 * GB, down: 6.2, up: 0.1, icon: 'lan', firstSeen: day('2025-11-20') },
  { name: 'Desk PC', vendor: 'Intel', hostname: 'desk-pc', ip: '192.168.1.15', mac: 'A4:BB:6D:21:9C:03', network: 'lan', link: wired('lan3'), usage24h: 1.3 * GB, down: 5.1, up: 1.6, icon: 'lan', firstSeen: day('2025-11-02') },
  { name: 'Kids laptop', vendor: 'Lenovo', hostname: 'Kids-Laptop', ip: '192.168.1.58', mac: '54:E1:AD:6F:03:77', network: 'lan', link: wifi('upstairs', '5g', -66), usage24h: 980 * MB, down: 3.4, up: 0.4, icon: 'clients', firstSeen: day('2026-08-30') },
  { name: 'Kitchen tablet', vendor: 'Amazon', hostname: 'Kitchen-Fire', ip: '192.168.1.73', mac: '68:54:FD:0E:9B:24', network: 'lan', link: wifi('main', '2g', -62), usage24h: 410 * MB, down: 1.2, up: 0.2, icon: 'clients', firstSeen: day('2026-01-14') },
  { name: 'E-reader', vendor: 'Kobo', hostname: 'kobo', ip: '192.168.1.81', mac: '00:24:2C:5A:71:E3', network: 'lan', link: wifi('upstairs', '2g', -69), usage24h: 35 * MB, down: 0, up: 0, icon: 'clients', firstSeen: day('2026-05-09') },
  { name: 'Office printer', vendor: 'HP', hostname: 'HP-OfficeJet', ip: '192.168.1.70', mac: 'B0:5C:DA:3E:01:7F', network: 'lan', link: wifi('main', '2g', -68), usage24h: 12 * MB, down: 0, up: 0, icon: 'clients', firstSeen: day('2025-11-03') },
  { name: 'Old tablet', vendor: 'Lenovo', hostname: 'old-tablet', ip: '192.168.1.88', mac: '60:D2:62:7A:13:C4', network: 'lan', link: { kind: 'offline' }, usage24h: 0, down: 0, up: 0, icon: 'clients', blocked: true, firstSeen: day('2025-11-05') },
  { name: 'Guest phone', vendor: 'Samsung', hostname: 'Galaxy-S24', ip: '192.168.40.101', mac: '9C:2E:A1:05:6B:D2', network: 'guest', link: wifi('main', '5g', -60), usage24h: 640 * MB, down: 3.1, up: 0.5, icon: 'guest', firstSeen: day('2026-11-21') },
  { name: 'Guest laptop', vendor: 'Dell', hostname: 'guest-laptop', ip: '192.168.40.104', mac: '34:48:ED:11:9A:5C', network: 'guest', link: wifi('main', '5g', -58), usage24h: 310 * MB, down: 2.4, up: 0.6, icon: 'guest', firstSeen: day('2026-11-21') },
  { name: 'Visitor tablet', vendor: 'Samsung', hostname: 'Galaxy-Tab', ip: '192.168.40.108', mac: '5C:CB:99:20:4D:16', network: 'guest', link: wifi('main', '2g', -71), usage24h: 95 * MB, down: 0.8, up: 0.1, icon: 'guest', firstSeen: day('2026-10-31') },
  { name: 'Guest watch', vendor: 'Garmin', hostname: 'garmin-watch', ip: '192.168.40.112', mac: 'C8:3D:D4:7B:02:E9', network: 'guest', link: wifi('main', '2g', -73), usage24h: 2 * MB, down: 0, up: 0, icon: 'guest', firstSeen: day('2026-09-12') },
  { name: 'Sonos kitchen', vendor: 'Sonos', hostname: 'Sonos-Kitchen', ip: '192.168.30.31', mac: '48:A6:B8:3C:7E:0F', network: 'iot', link: wifi('main', '2g', -61), usage24h: 420 * MB, down: 0.6, up: 0.1, icon: 'smart-home', firstSeen: day('2025-12-01') },
  { name: 'Smart-home hub', vendor: 'Signify', hostname: 'hue-hub', ip: '192.168.30.5', mac: 'EC:B5:FA:0C:44:91', network: 'iot', link: wired('lan4'), usage24h: 55 * MB, down: 0.1, up: 0.1, icon: 'smart-home', firstSeen: day('2025-11-02') },
  { name: 'Doorbell camera', vendor: 'Ring', hostname: 'ring-doorbell', ip: '192.168.30.18', mac: '34:3E:A4:62:1D:08', network: 'iot', link: wifi('main', '2g', -67), usage24h: 48 * MB, down: 0.3, up: 2.2, icon: 'smart-home', firstSeen: day('2026-02-07') },
  { name: 'Robot vacuum', vendor: 'Roborock', hostname: 'roborock-s8', ip: '192.168.30.21', mac: '50:EC:50:12:8A:3D', network: 'iot', link: wifi('upstairs', '2g', -66), usage24h: 38 * MB, down: 0, up: 0, icon: 'smart-home', firstSeen: day('2026-06-18') },
  { name: 'Thermostat', vendor: 'Google', hostname: 'nest-thermostat', ip: '192.168.30.12', mac: '18:B4:30:9D:02:6A', network: 'iot', link: wifi('main', '2g', -71), usage24h: 9 * MB, down: 0, up: 0, icon: 'smart-home', firstSeen: day('2025-11-10') },
  { name: 'ESP-3F2A', vendor: 'Espressif', hostname: 'ESP-3F2A', ip: '192.168.30.44', mac: '24:6F:28:3F:2A:9B', network: 'iot', link: wifi('main', '2g', -74), usage24h: 4 * MB, down: 0, up: 0, icon: 'smart-home', isNew: true, firstSeen: day('2026-11-22') },
];

/** Mean speed for an idle device, so its counters still tick. Mbit/s. */
export const IDLE_MBPS = 0.02;
