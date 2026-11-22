// Wire types. Names follow the ubus/UCI field names so the router side can be read against them.
// Methods of the `orbo.*` ucode plugins are documented in docs/api.md; keep both in sync.

/* ── session ─────────────────────────────────────────────────────────── */

export interface Session {
  ubus_rpc_session: string;
  /** Idle timeout in seconds; every call refreshes it. */
  timeout: number;
  expires: number;
  data?: { username?: string };
}

/* ── system ──────────────────────────────────────────────────────────── */

export interface BoardInfo {
  kernel: string;
  hostname: string;
  system: string;
  model: string;
  board_name: string;
  rootfs_type?: string;
  release: { distribution: string; version: string; revision: string; target: string; description: string };
}

export interface SystemInfo {
  localtime: number;
  uptime: number;
  /** 1, 5, 15 min load averages ×65536 (as ubus returns them). */
  load: [number, number, number];
  memory: {
    total: number;
    free: number;
    shared: number;
    buffered: number;
    available?: number;
    cached?: number;
  };
  root?: { total: number; free: number; used: number; avail: number };
  tmp?: { total: number; free: number; used: number; avail: number };
  swap?: { total: number; free: number };
}

/* ── uci ─────────────────────────────────────────────────────────────── */

export type UciValue = string | string[];

export interface UciSection {
  '.anonymous': boolean;
  '.type': string;
  '.name': string;
  '.index'?: number;
  [option: string]: UciValue | boolean | number | undefined;
}

export type UciConfig = Record<string, UciSection>;

/** One staged edit. Change sets are lists of these, applied in order. */
export type ChangeOp =
  | { op: 'set'; config: string; section: string; values: Record<string, UciValue> }
  | { op: 'add'; config: string; type: string; name?: string; values?: Record<string, UciValue> }
  | { op: 'delete'; config: string; section: string; options?: string[] }
  | { op: 'order'; config: string; sections: string[] };

/** One line of `uci changes`, plus a label the UI can show. */
export interface PendingChange {
  config: string;
  /** "set" | "add" | "remove" | "list-add" | "list-del" | "rename" | "order" (rpcd names). */
  op: string;
  section: string;
  option?: string;
  value?: UciValue;
  /** Human label given when the change was staged, e.g. "Wi-Fi password for Home". */
  label?: string;
}

/* ── safe apply (orbo.apply) ─────────────────────────────────────────── */

export type HealthCheckId = 'wan' | 'lan' | 'ui' | 'dns';

export interface HealthCheck {
  id: HealthCheckId;
  status: 'pending' | 'ok' | 'fail' | 'skipped';
  /** Short machine detail, e.g. "no-carrier", "no-default-route". */
  detail?: string;
}

export type ApplyState =
  | 'idle' // nothing staged
  | 'staged' // changes staged, not applied: show the pending banner
  | 'applying' // `uci apply` running, services reloading
  | 'confirming' // applied; waiting for Keep within `seconds_left`: show the countdown
  | 'rolling-back';

export interface ApplyStatus {
  state: ApplyState;
  /** Number of pending changes (staged or being confirmed). */
  changes: number;
  /** Rollback timeout chosen at apply time, seconds. */
  timeout?: number;
  /** Seconds before the router reverts by itself. Router clock, so the countdown matches it. */
  seconds_left?: number;
  checks: HealthCheck[];
  /** Outcome of the last change set, kept until the next one ends (the router does not clear it on stage). */
  last?: {
    outcome: 'kept' | 'reverted' | 'rolled-back' | 'failed';
    /** Unix time on the router. */
    at: number;
    /** Why it was reverted or failed, e.g. "check:wan" or "timeout". */
    reason?: string;
    changes: number;
  };
}

/* ── network ─────────────────────────────────────────────────────────── */

export interface IpAddr {
  address: string;
  mask: number;
}

export interface NetworkInterface {
  interface: string;
  up: boolean;
  pending: boolean;
  available: boolean;
  autostart: boolean;
  dynamic: boolean;
  uptime?: number;
  l3_device?: string;
  device?: string;
  proto: string;
  metric?: number;
  'ipv4-address': IpAddr[];
  'ipv6-address': IpAddr[];
  'ipv6-prefix'?: (IpAddr & { assigned?: Record<string, IpAddr> })[];
  route: { target: string; mask: number; nexthop: string; source?: string }[];
  'dns-server': string[];
  'dns-search'?: string[];
  data?: Record<string, unknown>;
  errors?: { subsystem: string; code: string }[];
}

export interface DeviceStatus {
  type?: string;
  up: boolean;
  carrier: boolean;
  present?: boolean;
  speed?: string; // e.g. "1000F"
  macaddr?: string;
  mtu?: number;
  'bridge-members'?: string[];
  statistics?: {
    rx_bytes: number;
    tx_bytes: number;
    rx_packets: number;
    tx_packets: number;
    [k: string]: number;
  };
}

/* ── wireless ────────────────────────────────────────────────────────── */

export interface WirelessRadio {
  up: boolean;
  pending: boolean;
  autostart: boolean;
  disabled: boolean;
  config: {
    band?: '2g' | '5g' | '6g' | '60g';
    channel?: string | number;
    htmode?: string;
    [k: string]: unknown;
  };
  interfaces: {
    section: string;
    ifname?: string;
    config: {
      mode: 'ap' | 'sta' | 'mesh' | 'adhoc' | 'monitor';
      ssid?: string;
      encryption?: string;
      network?: string[];
      hidden?: boolean;
      mesh_id?: string;
      [k: string]: unknown;
    };
  }[];
}

export type WirelessStatus = Record<string, WirelessRadio>;

export interface IwinfoInfo {
  phy: string;
  ssid?: string;
  bssid?: string;
  mode: string;
  channel: number;
  frequency: number;
  txpower: number;
  quality?: number;
  quality_max?: number;
  signal?: number;
  noise?: number;
  bitrate?: number;
  htmode?: string;
  hwmodes?: string[];
}

export interface AssocStation {
  mac: string;
  signal: number;
  noise?: number;
  inactive: number;
  connected_time?: number;
  rx: { rate: number; packets: number; bytes?: number };
  tx: { rate: number; packets: number; bytes?: number };
}

export interface ScanResult {
  ssid?: string;
  bssid: string;
  mode: string;
  channel: number;
  signal: number;
  quality?: number;
  quality_max?: number;
  band?: number;
  encryption?: { enabled: boolean; wpa?: number[]; authentication?: string[]; ciphers?: string[] };
}

/* ── hosts (luci-rpc) ────────────────────────────────────────────────── */

export interface DhcpLease {
  expires: number | false;
  hostname?: string;
  macaddr: string;
  ipaddr?: string;
  ip6addr?: string;
  duid?: string;
}

export type HostHints = Record<string, { name?: string; ipaddrs?: string[]; ip6addrs?: string[] }>;

/* ── optional features and packages (orbo.packages) ──────────────────── */

export type FeatureId = 'mwan3' | 'mesh' | 'usteer' | 'sqm' | 'wireguard' | 'nlbwmon';

export interface Feature {
  id: FeatureId;
  installed: boolean;
  /** Packages `apk add` would install. */
  packages: string[];
  /** Download size in bytes, when the index is available. */
  size?: number;
  /** Installed size in bytes, when the index is available. */
  installed_size?: number;
}

export interface PackageJob {
  id: string;
  state: 'running' | 'done' | 'failed';
  /** 0..1 when known. */
  progress?: number;
  /** Last lines of apk output. */
  log: string[];
  error?: string;
}

/* ── traffic (#41): orbo.traffic ─────────────────────────────────────── */

/** Bytes, from the home's point of view: `down` towards the home (or the client), `up` away from it. */
export interface TrafficBytes {
  down: number;
  up: number;
}

export interface TrafficPeriod extends TrafficBytes {
  /** Bucket start (Unix seconds, router clock) and its bytes. */
  start: number;
}

export type TrafficSource = 'nft' | 'nlbwmon' | 'none';

export interface TrafficInterface {
  /** Logical interface (`wan`, `lan`, `guest`, …). */
  name: string;
  /** Netifd L3 device, when the interface is up. */
  device?: string;
  /** `wan`: has a default route (download = received). `lan`: download = sent to the network. */
  role: 'wan' | 'lan';
  /** Last 24 hours. */
  day: TrafficBytes;
  /** Last 30 days. */
  month: TrafficBytes;
}

export interface TrafficClient {
  /** MAC address (upper case) when known, else the client's IP address. Use it with `series`. */
  id: string;
  mac?: string;
  /** Last IPv4 / IPv6 address seen with traffic. */
  ip?: string;
  ip6?: string;
  day: TrafficBytes;
  month: TrafficBytes;
}

export interface TrafficSummary {
  /** Router time of the summary (Unix seconds). */
  now: number;
  /** Where per-client counters come from: Orbo's nftables counters, nlbwmon, or none (interfaces only). */
  source: TrafficSource;
  /** Oldest data held (Unix seconds); absent before the first delta. */
  since?: number;
  /** WAN throughput over the last full minute, bytes/s. */
  rate: TrafficBytes;
  /** WAN, last 24 hours. `busiest_hour` is an hourly bucket. */
  day: TrafficBytes & { busiest_hour?: TrafficPeriod };
  /** WAN, last 30 local days (today included). `days` = days with traffic; `busiest_day` never is today. */
  month: TrafficBytes & { days: number; busiest_day?: TrafficPeriod };
  interfaces: TrafficInterface[];
  /** Sorted by the last 24 hours, busiest first, at most `limit`. */
  clients: TrafficClient[];
  /** Clients with traffic in the last 30 days (before `limit`). */
  clients_total: number;
}

export type TrafficRange = '1h' | '24h' | '30d';
/** Bucket size in seconds. Interfaces and total: 60 (1h, 24h), 300 (1h, 24h), 3600 (24h, 30d), 86400 (30d). Clients: 300 (1h, 24h), 3600, 86400. */
export type TrafficStep = 60 | 300 | 3600 | 86400;

export interface TrafficQuery {
  /** `total` (default): every WAN interface together. */
  scope?: 'total' | 'interface' | 'client';
  /** Interface name or client id; required unless scope is `total`. */
  id?: string;
  /** Default `24h`. */
  range?: TrafficRange;
  /** Default: 60 for 1h (300 for clients), 3600 for 24h, 86400 for 30d. */
  step?: TrafficStep;
}

export interface TrafficSeries {
  scope: 'total' | 'interface' | 'client';
  id?: string;
  range: TrafficRange;
  step: TrafficStep;
  /** Start of the first bucket (Unix seconds). For 86400 the buckets are local days starting at local midnight. */
  start: number;
  /** Bytes per bucket, oldest first; the last bucket is still running. */
  down: number[];
  up: number[];
}

export interface TrafficSettings {
  /** Hourly history saved to flash so it survives a reboot. Off by default. */
  persist: boolean;
  /** Seconds between flash writes, 3600 or more. */
  save_interval: number;
  /** Flash file (under /etc/orbo). */
  db: string;
  /** When the flash file was last written. */
  saved_at?: number;
  source: TrafficSource;
  /** nlbwmon is installed (it then provides the per-client counters). */
  nlbwmon: boolean;
  /** The sampler's cron line is installed. */
  cron: boolean;
  /** Last sample (Unix seconds). */
  last_sample?: number;
}
