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

/* ── events (#63): the event recorder (orbo.events) ───────────────────── */

export type EventType =
  | 'dhcp'
  | 'roam'
  | 'wan-failover'
  | 'firewall-block'
  | 'apply'
  | 'update'
  | 'interface'
  | 'device'
  | 'system';

export type EventSeverity = 'info' | 'success' | 'warning' | 'error';

/** One recorded event. The UI renders `t(key, params)`; the router never sends English. */
export interface RouterEvent {
  /** `r…` stored by the router, `l<logd id>` parsed from logd. */
  id: string;
  /** Unix seconds. */
  ts: number;
  type: EventType;
  severity: EventSeverity;
  /** An `events.*` key of en.json. */
  key: string;
  params: Record<string, string | number>;
  /** The client this is about, lower case. */
  mac?: string;
  /** netifd interface. */
  iface?: string;
  /** Grouped events (e.g. 3 blocked attempts), when more than 1. */
  count?: number;
}

export interface EventFilter {
  type?: EventType | EventType[];
  /** Client MAC, any case. */
  client?: string;
  /** Unix seconds. */
  since?: number;
  /** 1–500, default 100. */
  limit?: number;
}

export interface EventList {
  /** Newest first. */
  events: RouterEvent[];
  /** More events matched than `limit`. */
  more: boolean;
}

export interface EventSummary {
  since: number;
  total: number;
  by_type: Partial<Record<EventType, number>>;
  by_severity: Partial<Record<EventSeverity, number>>;
  /** The 3 newest warnings, errors and updates (firewall blocks excepted). */
  alerts: RouterEvent[];
}
