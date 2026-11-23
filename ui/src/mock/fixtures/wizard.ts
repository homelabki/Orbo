// v0.2 First run: demo data of the setup wizard boards (W1–W8, W4b, W4c) that is not in UCI.
import type { MeshNetwork, PortRole, TimeZone, WwanScanResult } from '../../api/types';

/** Board default layout of the demo router ("Reset to suggested roles"): port 1 is WAN, the rest LAN. */
export const SUGGESTED_ROLES: Record<string, PortRole> = {
  wan: 'wan',
  lan1: 'lan',
  lan2: 'lan',
  lan3: 'lan',
  lan4: 'lan',
  lan5: 'lan',
};

/** Upstream Wi-Fi in range (W4b "Backup over Wi-Fi"). */
export const WWAN_SCAN: WwanScanResult[] = [
  {
    ssid: 'Neighbour-5G',
    bssid: '5C:7D:7D:2A:91:E4',
    bands: ['2g', '5g'],
    channel: 6,
    signal: -61,
    quality: 72,
    encryption: 'psk2',
    radio: 'radio0',
  },
  {
    ssid: 'CafeLibre',
    bssid: '0E:18:D6:44:0B:71',
    bands: ['2g'],
    channel: 1,
    signal: -72,
    quality: 45,
    encryption: 'none',
    radio: 'radio0',
  },
  {
    ssid: 'FreeWifi_secure',
    bssid: '00:24:D4:9E:3C:02',
    bands: ['2g'],
    channel: 11,
    signal: -80,
    quality: 22,
    encryption: 'wpa2-eap',
    radio: 'radio0',
  },
];

/** Meshes the demo router hears (W4c). `mesh_id` matches `wireless.mesh0.mesh_id`. */
export const MESH_NETWORKS: MeshNetwork[] = [
  {
    mesh_id: 'orbo-mesh',
    name: 'Orbo-Home mesh',
    main: { hostname: 'orbo-home', address: '192.168.1.1' },
    band: '5g',
    signal: -58,
    quality: 74,
  },
];

/** The code on the W4c board ("482 913"): `mesh.join` always accepts it in the demo. */
export const DEMO_PAIRING_CODE = '482913';
/** Pairing codes and tickets live 10 minutes. */
export const PAIRING_SECONDS = 600;
/** SSIDs a node receives from the main router (W4c banner). */
export const MESH_SSIDS = ['Orbo-Home', 'Orbo-Guest', 'Orbo-IoT'];

/** Time zones of the W7 list, with their POSIX TZ strings. */
export const TIMEZONES: TimeZone[] = [
  { name: 'America/New_York', tz: 'EST5EDT,M3.2.0,M11.1.0' },
  { name: 'Europe/Berlin', tz: 'CET-1CEST,M3.5.0,M10.5.0/3' },
  { name: 'Europe/Brussels', tz: 'CET-1CEST,M3.5.0,M10.5.0/3' },
  { name: 'Europe/London', tz: 'GMT0BST,M3.5.0/1,M10.5.0' },
  { name: 'Europe/Paris', tz: 'CET-1CEST,M3.5.0,M10.5.0/3' },
  { name: 'Europe/Zurich', tz: 'CET-1CEST,M3.5.0,M10.5.0/3' },
  { name: 'UTC', tz: 'UTC0' },
];
