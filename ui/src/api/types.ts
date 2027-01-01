// Wire types. Names follow the ubus/UCI field names so the router side can be read against them.
// Methods of the `orbo.*` ucode plugins are documented in docs/api.md; keep both in sync.

/* ── session ─────────────────────────────────────────────────────────── */

export interface Session {
  ubus_rpc_session: string;
  /** Idle timeout in seconds; every call refreshes it. */
  timeout: number;
  expires: number;
  data?: { username?: string };
  /** accounts (#257): what rpcd granted this session (also `session.acl()`). */
  acls?: SessionAcl;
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
    /** Labels of the change set ("Internet", "DNS"), each once, at most 5, when they were given. */
    labels?: string[];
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
      mode: 'ap' | 'sta' | 'adhoc' | 'monitor';
      ssid?: string;
      encryption?: string;
      network?: string[];
      hidden?: boolean;
      [k: string]: unknown;
    };
    /** Wi-Fi passwords (#392): interfaces of the devices whose password leads to another network. */
    vlans?: { ifname?: string }[];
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

/**
 * One neighbouring network. The shape of rpcd's `iwinfo scan` results, also used (normalized) by
 * `orbo.wifi scan`: the plugin adds `mhz`, `width` and `sec` and drops the raw ht/vht operation blocks.
 */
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
  /** wifi scan (#45): frequency of the primary channel, MHz. */
  mhz?: number;
  /** wifi scan (#45): channel width the network announces, MHz (20, 40, 80, 160). */
  width?: number;
  /** wifi scan (#45): 40 MHz secondary channel above (1) or below (-1) the primary. */
  sec?: 1 | -1;
}

/* ── wifi scan (#45): scan and channel advisor (orbo.wifi) ───────────── */

/**
 * Why a radio was not scanned: `dfs` (a 5 GHz radio on a radar channel: scanning could drop every
 * client), `down` (radio off or not up), `no-interface` (no Wi-Fi network on it), `no-info`
 * (iwinfo could not tell its channel), `scan-failed` (the driver refused or timed out).
 */
export type WifiScanSkip = 'dfs' | 'down' | 'no-interface' | 'no-info' | 'scan-failed';

/** One radio in `orbo.wifi scan`. `results` come from the cache when `cached` is true. */
export interface WifiRadioScan {
  /** UCI section of the radio, e.g. "radio1". */
  radio: string;
  band?: '2g' | '5g' | '6g' | '60g';
  /** Operating channel and width (MHz) right now. Absent when the radio is down. */
  channel?: number;
  width?: number;
  country?: string;
  cached: boolean;
  skipped?: WifiScanSkip;
  /** Unix time of the scan the results come from. Absent when there has never been one. */
  scanned_at?: number;
  /** Seconds since that scan. */
  age?: number;
  /** Older than the 5-minute cache (only possible with `skipped`). */
  stale?: boolean;
  results: ScanResult[];
}

/** One channel in the advisor. Lower `load` is better; `score` is 100 for an empty channel. */
export interface WifiChannelScore {
  channel: number;
  /** Networks whose primary channel is this one (the bar chart). */
  networks: number;
  /** Networks overlapping this channel at the radio's width. */
  overlapping: number;
  load: number;
  score: number;
  dfs: boolean;
  /** May be recommended (2.4 GHz: 1, 6, 11; 6 GHz: preferred scanning channels; block allowed at this width). */
  candidate: boolean;
  current?: true;
  recommended?: true;
}

export type WifiAdviceReason =
  | 'least-crowded' // keep: the current channel is the best
  | 'within-margin' // keep: another is slightly better, not worth a reconnect
  | 'less-crowded' // switch: `recommended` is clearly better
  | 'not-recommended' // switch: the current channel overlaps others (e.g. 2.4 GHz channel 3)
  | 'no-candidate'; // keep: nothing allowed at this width

/** One radio in `orbo.wifi advise`: the scan view without `results`, plus the scores. */
export interface WifiAdvice extends Omit<WifiRadioScan, 'results'> {
  /** Neighbours the advice is based on. */
  networks: number;
  /** Absent when there are no results to score (skipped and never scanned). */
  action?: 'keep' | 'switch';
  reason?: WifiAdviceReason;
  recommended?: number;
  /** Every allowed channel of the band, in order. Empty without results. */
  channels: WifiChannelScore[];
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

export type FeatureId =
  | 'mwan3'
  | 'sqm'
  | 'wireguard'
  | /* router packages (#403) */ 'doh'
  | /* TV box port (#425) */ 'igmpproxy'
  | /* Free: IPv4 in IPv6, shared and full address (#425) */ 'map'
  | 'dslite'
  | 'nlbwmon'
  | /* internet (#42) */ 'ddns'
  | /* vpn clients (#53) */ 'openvpn'
  | /* upnp (#51) */ 'upnp'
  | /* casting and printers (#362) */ 'reflector'
  | /* apps (#78) */ 'netifyd'
  | /* banip (#364) */ 'banip'
  | /* storage (#77) */ 'storage'
  | 'smb'
  | 'dlna'
  | /* install space (#251) */ 'extroot'
  | 'ubi'
  | /* terminal (#202) */ 'terminal'
  | /* notifications (#253) */ 'email'
  | /* bridge mode (#232) */ 'relayd'
  | /* mesh (#250) */ 'mesh'
  | /* mesh networks (#367) */ 'vxlan'
  | /* tailscale (#209) */ 'tailscale'
  | /* backups (#255) */ 'backup-crypt'
  | 'backup-smb'
  | 'backup-sftp'
  | /* home assistant (#258) */ 'mqtt'
  | 'mqtt_tls';

export interface Feature {
  id: FeatureId;
  installed: boolean;
  /** Packages `apk add` would install. */
  packages: string[];
  /** Download size in bytes, when the index is available. */
  size?: number;
  /** Installed size in bytes, when the index is available. */
  installed_size?: number;
  /**
   * tailscale (#209): which Tailscale: `small` is Orbo's build `orbo-tailscale` (what install adds),
   * `stock` the OpenWrt package `tailscale` when that one is installed.
   */
  variant?: 'stock' | 'small';
  /** `false`: apk cannot find the package in the configured feeds (not published there yet). */
  available?: false;
  /* terminal ttyd (#310) */
  /**
   * The stock package is the one installed (`variant: 'stock'`) and `install` adds Orbo's own build
   * next to it (the Terminal: orbo-ttyd next to OpenWrt's ttyd): its packages, size and availability.
   */
  own?: { packages: string[]; installed_size?: number; available?: false };
  /** The stock package is known not to run on this router (OpenWrt's ttyd with libwebsockets 5, #271). */
  stock_broken?: true;
}

export interface PackageJob {
  id: string;
  state: 'running' | 'done' | 'failed';
  /** 0..1 when known. */
  progress?: number;
  /** Last lines of apk output. */
  log: string[];
  error?: string;
  /* packages (#68) */
  action?: PackageAction;
  /** Packages named in the job (empty for `update` and "upgrade everything"). */
  packages?: string[];
  /** Unix seconds. */
  started?: number;
}

/* ── packages (#68): apk package management (orbo.packages) ───────────── */

export type PackageAction = 'install' | 'add' | 'remove' | 'upgrade' | 'update';
export type PackageFilter = 'installed' | 'upgradable' | 'available';

export interface PackageFeed {
  /** `core` (target feed), `base`, `packages`, `luci`, …, or `orbo`. */
  name: string;
  url: string;
  orbo: boolean;
}

export interface PackagesStatus {
  installed: number;
  /** Added after flashing (absent on images without /rom). */
  user?: number;
  upgradable: number;
  flash: { total: number; used: number; free: number } | null;
  feeds: PackageFeed[];
  orbo_feed: boolean;
  /** When the package lists were fetched (Unix seconds). */
  lists_at?: number;
  /** The running or last job. */
  job?: PackageJob;
}

export interface PackageInfo {
  name: string;
  version: string;
  installed: boolean;
  description?: string;
  installed_size?: number;
  /** Set when an upgrade is available. */
  new_version?: string;
  /** Added by the user after flashing. */
  user?: boolean;
  /** Why it cannot be removed. */
  blocked?: 'in-use' | 'required' | 'dependency';
}

export interface PackageList {
  total: number;
  packages: PackageInfo[];
}

/* self-update (#225): Orbo against its feed (orbo.packages self) */

export interface OrboSelf {
  /** Orbo's version in apk's database (`1.0.1-r1`), `""` when apk did not install it. */
  installed: string;
  /** A newer version apk would upgrade to. */
  available?: string;
  /** A feed list has the Orbo feed. */
  feed: boolean;
  /** `/etc/apk/keys/orbo.pem` is there. */
  key: boolean;
  /** SHA-256 of that key's DER form (hex). */
  fingerprint?: string;
  /** When the package lists were fetched (Unix seconds). */
  lists_at?: number;
  /** The running or last package job. */
  job?: PackageJob;
}

/* install space (#210) */
/** What to install: a feature's packages, or packages by name. */
export type InstallTarget = { feature: FeatureId } | { packages: string[] };

/** `orbo.packages estimate`: the space an install would take on the flash (`df /overlay`). */
export interface InstallEstimate {
  /** Packages apk would add, new dependencies included (empty when all are installed). */
  install: string[];
  /** Bytes the install adds (installed sizes from the feed index); absent when unknown. */
  needed?: number;
  /** Flash in bytes; absent when unknown. */
  total?: number;
  used?: number;
  free?: number;
  /** used/total in % now and after the install, rounded down. */
  percent_now?: number;
  percent_after?: number;
  /** False when the router would refuse the install (`no-space`: free below needed + 10%). */
  fits: boolean;
}
/* /install space (#210) */

/* router packages (#403) */
/**
 * `orbo.packages wanted`: the packages a router should have (dual WAN, smart queue, WireGuard, encrypted DNS)
 * and does not yet. The router installs them on its own once there is Internet.
 */
export interface WantedPackages {
  /** Features still missing; empty with `none`. */
  features: FeatureId[];
  state: 'none' | 'waiting' | 'installing' | 'offline' | 'failed';
  /** `setup`: chosen in the wizard; `upgrade`: put back after an upgrade or a new firmware image. */
  reason?: 'setup' | 'upgrade';
  /** With `failed`. `dns`: installed, but the encrypted DNS does not answer yet. */
  error?: 'no-space' | 'not-found' | 'install' | 'dns';
  message?: string;
  /** With `failed`: the next automatic try (Unix seconds). */
  retry_at?: number;
  job?: PackageJob;
}
/* /router packages (#403) */

/* ── clients (#40): client inventory (orbo.clients) ──────────────────── */

export type ClientConnection =
  | {
      type: 'wifi';
      band?: WifiBand;
      ifname?: string;
      ssid?: string;
      /** dBm */
      signal?: number;
      /** Link rates, kbit/s. */
      rx_rate?: number;
      tx_rate?: number;
      rx_bytes?: number;
      tx_bytes?: number;
      /** Seconds. */
      connected_time?: number;
    }
  | { type: 'wired'; /** Bridge port, e.g. "lan2". */ device: string }
  | { type: 'unknown' };

export type ClientSource = 'dhcp' | 'neigh' | 'hints' | 'wifi' | 'static';

export interface Client {
  /** "AA:BB:CC:DD:EE:FF" */
  mac: string;
  /** Orbo name, else static lease name, DHCP host name, host hint, vendor, MAC. */
  name: string;
  custom_name?: string;
  hostname?: string;
  vendor?: string;
  /** Locally administered ("private") address: never has a vendor. */
  random_mac: boolean;
  ipv4?: string;
  ipv6: string[];
  /** netifd interface, e.g. "lan", "guest", "iot". */
  network?: string;
  online: boolean;
  connection: ClientConnection;
  /** DHCP lease, seconds left; -1 = infinite. */
  lease_expires?: number;
  fixed_ip?: string;
  blocked: boolean;
  /** Speed limits, kbit/s. */
  limits?: { down?: number; up?: number };
  /** Unix time. */
  first_seen?: number;
  sources: ClientSource[];
  /** access points (#346): set when the client is recognised as an access point. */
  ap?: ClientAp;
  /** access points (#346): the user's mark (`setAccessPoint`); absent = automatic. */
  ap_mark?: boolean;
  /** device approval (#358): kept off the Internet until approved; absent otherwise. */
  waiting?: true;
}

/**
 * access points (#346): why a client is an access point. `orbo`: another Orbo (its umdns announcement,
 * TXT app=orbo, or a mesh peer), with its role when it says; `vendor`: a maker of dedicated APs
 * (Aruba, Ubiquiti, Ruckus, Meraki, EnGenius, Cambium); `user`: marked on its page.
 */
export interface ClientAp {
  kind: 'orbo' | 'vendor' | 'user';
  role?: 'router' | 'satellite' | 'ap' | 'switch';
  /** How it reaches this router, when known. */
  link?: 'wired' | 'mesh';
}

/** `orbo.clients get`: the client and the UCI sections behind it. */
export interface ClientDetail extends Client {
  sections: { host?: string; block?: string[]; limit?: string };
}

export interface WakeResult {
  sent: true;
  mac: string;
  network: string;
  /** Broadcast address the magic packet went to. */
  address: string;
  port: number;
}

/* ── events (#63): the event recorder (orbo.events) ───────────────────── */

export type EventType =
  'dhcp' | 'wan-failover' | 'firewall-block' | 'apply' | 'update' | 'interface' | 'device' | 'system';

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

// v0.2 First run ─────────────────────────────────────────────────────────
// Setup wizard (#21–#35): `orbo.wizard`, `orbo.ports`, `orbo.wan`. The wizard collects
// one `WizardPlan` in the browser and hands it to the router once, at the review step.

/** Wizard steps, in order. */
export type WizardStepId = 'welcome' | 'admin' | 'ports' | 'internet' | 'lan' | 'wifi' | 'system' | 'review';

export type WifiBand = '2g' | '5g' | '6g';
/** `sae-mixed` = WPA3/WPA2 (recommended), `sae` = WPA3 only, `psk2` = WPA2 only, `none` = open. */
export type WifiEncryption = 'sae-mixed' | 'sae' | 'psk2' | 'none';

/* ── ports (orbo.ports) ──────────────────────────────────────────────── */

/**
 * What a port is for. `wan2` is the second uplink (dual WAN); `off` leaves the port unused. `trunk` (switch mode
 * #401, which has no `wan`): Home untagged with Guest and Smart home tagged, for the main router and access points.
 */
export type PortRole = 'wan' | 'wan2' | 'lan' | 'guest' | 'iot' | 'off' | 'trunk' | /* TV box (#425) */ 'tv';

/** The provider of an uplink has a TV service: a port can take the role `tv` (#425, experimental). */
export interface TvService {
  provider: 'orange' | 'bouygues';
  uplink: 'wan' | 'wan2';
  /** Orange: serial number of the Livebox, told to the TV box; '' when not given. */
  serial: string;
  /** igmpproxy is there. The router installs it by itself once a TV port is kept and there is Internet. */
  installed: boolean;
}

/** One physical Ethernet port, as on the case (from `/etc/board.json` and netifd). */
export interface PortInfo {
  /** Netifd/DSA device, e.g. "wan", "lan1". The key of `PortRoles`. */
  device: string;
  /** Label printed on the case, e.g. "1", "WAN", "LAN 2". */
  label: string;
  /**
   * Position on the panel, 0-based, left to right as seen from the back: the user's order
   * (`orbo.main.port_order`, #212) when set, else board order. `ports.list` returns the ports in this order.
   */
  index: number;
  /** Role in the current config (committed plus this session's staged changes). */
  role: PortRole;
  /** Role the board's default layout suggests ("Reset to suggested roles"). */
  suggested: PortRole;
  /** Label by use: what is plugged in, e.g. "Fiber ONT", "NAS", "Office switch". Absent when unknown. */
  name?: string;
  /** Cable plugged in and link up. */
  carrier: boolean;
  /** Link speed in Mbit/s (10, 100, 1000, 2500, 10000), only while `carrier`. */
  speed?: number;
  duplex?: 'full' | 'half';
  /** Devices seen behind this port (bridge FDB), e.g. 3 behind a switch. */
  devices: number;
  /** The browser's request came in on this port ("You are here"). At most one port has it. */
  is_request_port: boolean;
  /* switch mode (#401) */
  /** Behind another router (access point, satellite, switch): the main router is on this port. */
  uplink?: boolean;
  /** Counters of the port as this device sees them: `rx` comes from the plugged device, `tx` goes to it. */
  rx_bytes?: number;
  tx_bytes?: number;
}

/** Role per port, keyed by `PortInfo.device`. Every port of the board is listed. */
export type PortRoles = Record<string, PortRole>;

/* ── internet (orbo.wan) ─────────────────────────────────────────────── */

/** Uplink interfaces the wizard manages: the two WAN-role ports and the Wi-Fi uplink. */
export type UplinkId = 'wan' | 'wan2' | 'wwan';

export type UplinkProto = 'dhcp' | 'pppoe' | 'static' | 'modem';

/** Live state of one configured uplink (W4 "answered on DHCP", W4b priorities, Internet board). */
export interface WanStatus {
  interface: UplinkId;
  /** Name by use, e.g. "Fiber", "Cable". Absent when none was given. */
  name?: string;
  /** Netifd device, e.g. "wan", "lan1", "phy0-sta0". */
  device?: string;
  /** `PortInfo.label` of the port, for wired uplinks. */
  port?: string;
  proto: UplinkProto;
  up: boolean;
  /** Seconds since the interface came up. */
  uptime?: number;
  ipv4?: { address: string; mask: number; gateway?: string };
  /** Delegated IPv6 prefix, e.g. { address: "2a01:e0a:1f2:7c40::", mask: 56 }. */
  ipv6_prefix?: IpAddr;
  dns: string[];
  /** mwan3 tracking state. `standby`: online but unused by a failover policy. Absent without mwan3. */
  mwan3?: 'online' | 'offline' | 'standby' | 'disabled';
  /** Last measured throughput, bit/s, when known (W4b "940 / 320 Mbps"). */
  speed?: { down: number; up: number };
  /** Wi-Fi uplink link rate (#292). */
  link?: WanLink;
  /** Provider profile in use (#425). */
  provider?: ProviderId;
  /** The provider refused the line (#425). `code`: what it answered, e.g. "0201", when it could be read. */
  refused?: { code?: string };
  /** The IPv4 tunnel of a Free line (#425). */
  tunnel?: WanTunnel;
}

/**
 * Free (#425). `state`: `waiting` for the line or the tunnel, `no-package` (what makes the tunnel is not installed),
 * `no-prefix` (no IPv6 prefix), `no-rule` (the line does not describe a shared address). `ports`: of a shared
 * address, first and last. `mtu`: bytes of an IPv4 packet.
 */
export interface WanTunnel {
  state: 'up' | 'waiting' | 'no-package' | 'no-prefix' | 'no-rule';
  shared: boolean;
  ports?: [number, number][];
  mtu?: number;
}

/**
 * Wi-Fi uplink (#292): the station's link to the access point (`iwinfo assoclist` / `info`), absent when
 * not associated. Rates in bit/s: `down` the rate the access point sends at (rx), `up` the router's (tx).
 * A link rate, not a measured speed.
 */
export interface WanLink {
  down?: number;
  up?: number;
  /** dBm. */
  signal?: number;
  band?: WifiBand;
}

/** A cellular modem the router can drive. The 4G option is offered only when one is detected. */
export interface ModemInfo {
  /** Value for `WizardUplink.modem.device`, e.g. "/sys/devices/platform/soc/11200000.usb/usb2/2-1". */
  device: string;
  model?: string;
  /** The SIM needs a PIN. */
  pin_required?: boolean;
}

/** `orbo.wan status`. */
export interface WanOverview {
  uplinks: WanStatus[];
  modems: ModemInfo[];
  /** Policy of the default mwan3 rule, when mwan3 is configured. */
  policy?: 'failover' | 'balance';
}

/* ── connection quality (#254) ─────────────────────────────────────── */

/**
 * Role of an uplink during one minute: carrying traffic, mwan3's backup, or down (netifd down, or
 * mwan3 marked it offline).
 */
export type QualityState = 'up' | 'standby' | 'down';

/** One minute of an uplink (`orbo.wan quality`). Figures are absent when nothing was measured. */
export interface QualitySample {
  /** Start of the minute, Unix seconds. */
  t: number;
  state: QualityState;
  /** Median round trip to the targets, ms. */
  ms?: number;
  /** Mean change between consecutive replies, ms. */
  jitter?: number;
  /** Lost pings to the targets, percent (0-100). */
  loss?: number;
  /** Median round trip to the uplink's gateway, ms (local link vs. the provider). */
  gw?: number;
  gw_loss?: number;
}

export interface UplinkQuality {
  interface: UplinkId;
  /** Addresses pinged. */
  targets: string[];
  /** Gateway pinged as well, when there is one. */
  gateway?: string;
  /** Up to 24 hours, one per minute, oldest first. Minutes without a run have no sample. */
  samples: QualitySample[];
}

/** Latency, jitter and loss over 24 hours (`orbo.wan quality`), kept in the router's RAM. */
export interface ConnectionQuality {
  /** `orbo.quality.enabled`. Off: nothing is pinged, `uplinks` is empty. */
  enabled: boolean;
  /** Seconds between samples (60). */
  interval: number;
  /** Pings per target and sample. */
  count: number;
  /** Every uplink with samples. Outside dual WAN only the uplink in use was measured each minute. */
  uplinks: UplinkQuality[];
  /** Time of the newest sample. */
  updated?: number;
}

/* ── live view (#308) ──────────────────────────────────────────────── */

/** One uplink in a live round (`orbo.wan qualityLive`): one ping per target. */
export interface QualityLivePoint {
  interface: UplinkId;
  state: QualityState;
  targets: string[];
  /** Median round trip of the replies, ms. Absent when every ping was lost or nothing was pinged. */
  ms?: number;
  /** Lost pings, percent. Absent when nothing was pinged (the uplink is down). */
  loss?: number;
}

/** The last live round (`orbo.wan qualityLive`); calling it starts the next one. */
export interface QualityLive {
  enabled: boolean;
  /** Seconds between calls the UI should make (2). */
  interval: number;
  /** When the round started, Unix seconds. Absent when there is none yet. */
  t?: number;
  uplinks: QualityLivePoint[];
}

/** What answered on a port when the router probed it (`orbo.wan detect`). Probing changes no config. */
export interface WanDetect {
  device: string;
  carrier: boolean;
  /** A DHCP server answered (W4 "Fiber ONT answered on DHCP: 84.12.53.201"). */
  dhcp?: { address: string; mask: number; gateway?: string; dns: string[]; ipv6_prefix?: IpAddr };
  /** A PPPoE access concentrator answered (PADO). */
  pppoe?: { ac?: string };
  /** `dhcp` if DHCP answered, else `pppoe` if PPPoE did. */
  suggested?: 'dhcp' | 'pppoe';
}

/** One upstream Wi-Fi the router can join as an uplink (`orbo.wan wwanScan`), one row per SSID. */
export interface WwanScanResult {
  /** Absent for a hidden network (then one row per BSSID). */
  ssid?: string;
  /** Strongest BSSID of this SSID. */
  bssid: string;
  /** Bands it was seen on, e.g. ["2g", "5g"] (W4b "WPA2 · 2.4 + 5 GHz"). */
  bands: WifiBand[];
  channel: number;
  /** dBm of the strongest BSSID. */
  signal: number;
  /** 0–100, for the signal meter. */
  quality: number;
  encryption: WifiEncryption | 'wpa2-eap' | 'wpa3-eap' | 'wep';
  /** Radio that heard it best: the value for `WizardWwan.radio`. */
  radio: string;
  /** wwan band (#286): the strongest BSSID per band it was heard on (2.4, 5, 6 GHz order). */
  seen?: WwanSeen[];
}

/* wwan band (#286) */
/** One band an upstream SSID was heard on, with the radio that heard it. */
export interface WwanSeen {
  band: WifiBand;
  /** Radio section, the value for `wireless.wwan.device`. */
  radio: string;
  bssid: string;
  channel: number;
  signal: number;
  quality: number;
}

/** A radio as the Wi-Fi uplink sees it (`orbo.wan wwanInfo`). */
export interface WwanRadio {
  radio: string;
  band: WifiBand;
  /** Fixed channel; absent for auto. The Wi-Fi uplink overrides it on its radio. */
  channel?: number;
  /** SSIDs of the enabled access points on this radio: they follow the upstream channel. */
  ap: string[];
}

/** The Wi-Fi uplink now (`orbo.wan wwanInfo`). Live fields only when `connected`. */
export interface WwanLink {
  connected: boolean;
  /** `wireless.wwan.device`; absent without a Wi-Fi uplink. */
  radio?: string;
  band?: WifiBand;
  ssid?: string;
  bssid?: string;
  channel?: number;
  /** dBm. */
  signal?: number;
  /** 0–100. */
  quality?: number;
  /** MAC address of the station, e.g. "AA:BB:CC:DD:EE:01". */
  macaddr?: string;
  radios: WwanRadio[];
}
/* /wwan band (#286) */

/** Is there a captive portal (sign-in page) on the Wi-Fi uplink? (`orbo.wan portalCheck`, #185). */
export interface PortalCheck {
  state: 'online' | 'portal' | 'offline' | 'not-connected';
  /** `portal`: the page to open (http or https). */
  url?: string;
  /** `offline`: the hotspot's DNS did not answer, the check server did not, or it answered an error. */
  reason?: 'dns' | 'no-answer' | 'server-error';
}

/* sign-in check (#291) */
/**
 * `orbo.wan portalWatch`: whether the Wi-Fi uplink fails its health checks now, and the last check for a
 * sign-in page the router ran by itself (when the failure started, then at most every 30 minutes).
 */
export interface PortalWatch {
  /** Connected, but the health checks get no reply (mwan3, or two minutes of lost pings). */
  failing: boolean;
  /** Network of the Wi-Fi uplink. */
  ssid?: string;
  /** Unix seconds the failure started. */
  since?: number;
  /** The last automatic check of this network. */
  check?: PortalCheck & { at: number };
}
/* /sign-in check (#291) */

/** Direct access through the Wi-Fi uplink for the device using Orbo (`orbo.wan portalOpen`). */
export interface PortalAccess {
  /** Address of the device that got access. */
  client: string;
  /** Seconds until it ends by itself. */
  seconds: number;
  /** The router's LAN address: its name may not resolve on that device meanwhile. */
  router?: string;
}

/* bridge mode (#232) */
/** `orbo.wan setBridge`: the change set staged (or the status when nothing changed) and where Orbo will be. */
export interface BridgeChange {
  status: ApplyStatus;
  /** The router's name, as the upstream box lists it among its devices. */
  hostname: string;
  /** Orbo's HTTP port. */
  port: number;
  /**
   * Bridge on: Orbo's own address on the LAN ports (for a computer set to a fixed address in that
   * subnet). Bridge off: the router's LAN address again.
   */
  fallback: string;
  /** Bridge on: the router's address on the box's network now (the Wi-Fi uplink's lease), when joined. */
  address?: string;
}

/* ── wizard plan (orbo.wizard) ───────────────────────────────────────── */

/** Step "Admin password". */
export interface WizardAdmin {
  /** New root password (Orbo, LuCI and SSH), ≥ 10 characters. Absent: keep the current one (only allowed when one is set). */
  password?: string;
  ssh: {
    /** SSH with keys only: dropbear `PasswordAuth` and `RootPasswordAuth` off. Needs at least one key. */
    key_only: boolean;
    /** OpenSSH public keys, one per entry. Replaces `/etc/dropbear/authorized_keys` when not empty. */
    keys: string[];
  };
}

/** Step "Port roles". */
export interface WizardPorts {
  roles: PortRoles;
  /** With a `tv` port (#425): serial number of the provider's own router, optional. */
  tv?: { serial?: string };
}

export interface WizardStatic {
  /** e.g. "84.12.53.201" */
  address: string;
  /** Prefix length, 1–32. */
  mask: number;
  gateway: string;
  dns: string[];
}

/** One wired (or 4G) uplink. Its `interface` needs a port with that role, `modem` a detected modem. */
export interface WizardUplink {
  interface: 'wan' | 'wan2';
  /** Name by use shown everywhere, e.g. "Fiber" (≤ 32 characters). */
  name?: string;
  proto: UplinkProto;
  /** `vlan`: 802.1Q VLAN ID, 1–4094, when the ISP needs one. */
  pppoe?: { username: string; password: string; vlan?: number };
  static?: WizardStatic;
  modem?: { device: string; apn: string; pin?: string; username?: string; password?: string };
  /** `dhcp` (#425): 802.1Q VLAN ID, 1–4094, and the MAC address to use instead of the port's. */
  vlan?: number;
  macaddr?: string;
  /**
   * `dhcp`: the experimental Orange (France) profile (#425), in the Livebox's place; `vlan` and `macaddr` are
   * then not used. `password` is never given back: absent, the router keeps what it made from the last one
   * (only while `username` stays the same). `macaddr`: the Livebox's.
   */
  orange?: { username: string; password?: string; macaddr: string };
  /**
   * `dhcp`: the experimental Bouygues Telecom and SFR / RED profiles (#425), like `orange` (one of the three).
   * `macaddr`: the box's. `vendorid`: what the box says it is (`neufbox…`), absent for the usual one.
   */
  bouygues?: { macaddr: string };
  sfr?: { macaddr?: string; vendorid?: string };
  /**
   * `dhcp`: the experimental Free profile (#425), like `orange`: IPv4 comes in a tunnel over IPv6. `address`: the full
   * IPv4 address Free gave, absent for a shared one (feature `map`; with an address, `dslite`). `large`: 1500 bytes
   * in the tunnel, when the hardware can carry 1540.
   */
  free?: { macaddr: string; address?: string; large?: boolean };
}

/** The provider profiles (#425), each with its settings under the same name in `WizardUplink`. */
export type ProviderId = 'orange' | 'bouygues' | 'sfr' | 'free';

/** Upstream Wi-Fi as the uplink (mode `wwan`) or as the last backup in dual mode. */
export interface WizardWwan {
  /** Radio section, e.g. "radio0". */
  radio: string;
  ssid: string;
  /** Pin one access point. */
  bssid?: string;
  /** The network does not broadcast its name (typed in by hand). */
  hidden: boolean;
  encryption: WifiEncryption;
  key?: string;
  /** Dual mode: join only when every wired uplink is down ("Use as third backup"). */
  backup: boolean;
  /**
   * bridge mode (#232), `wwan` mode only: relay the upstream Wi-Fi to the LAN ports (relayd), so wired
   * devices get addresses from the upstream box. Needs relayd installed.
   */
  bridge?: boolean;
}

/** One mwan3 member. Lower `metric` is used first; members with the same metric share by `weight`. */
export interface WizardMember {
  interface: UplinkId;
  /** 1 = first. */
  metric: number;
  /** 1–1000: load-balancing share, e.g. 3 and 1 for 3:1. */
  weight: number;
}

/** Dual WAN through mwan3 (W4b). */
export interface WizardDual {
  policy: 'failover' | 'balance';
  /** One per uplink, `wwan` included when `wwan.backup`. */
  members: WizardMember[];
  /** Ping targets, 1–4, e.g. ["1.1.1.1", "9.9.9.9"]. */
  track_ip: string[];
  /** Seconds between checks, 1–60. */
  interval: number;
  /** Missed checks before switching, 1–10. */
  down: number;
}

/** Step "Internet". */
export interface WizardInternet {
  /**
   * `single`: one wired uplink; `dual`: two (mwan3); `wwan`: upstream Wi-Fi only; `satellite` (mesh #250):
   * a satellite of another Orbo router, no uplink of its own (every port LAN, no Local network and Wi-Fi steps).
   * `ap` (#345): an access point behind any router on a cable: every port LAN, DHCP from that router, no
   * Local network step; the Wi-Fi step stays (its own Home Wi-Fi, fast roaming on, Guest and Smart home off
   * unless `ap.side`).
   * `switch` (#401): a managed switch behind the main router, a network per port (`trunk` ports to the router and
   * access points); no Internet and Local network steps, a Wi-Fi step only with radios.
   */
  mode: 'single' | 'dual' | 'wwan' | 'satellite' | 'ap' | 'switch';
  /** One per WAN-role port: `single` 1, `dual` 2, `wwan` 0. */
  uplinks: WizardUplink[];
  /** Required in `dual` mode. */
  dual?: WizardDual;
  /** Required in `wwan` mode; optional backup in `dual` mode. */
  wwan?: WizardWwan;
  /** mesh (#250): required in `satellite` mode. */
  satellite?: MeshSatellitePlan;
  /**
   * `ap` mode (#353): `side`: the cable brings the main router's Guest and Smart home networks (tagged VLANs
   * 40 and 30), so the plan's Guest and Smart home Wi-Fi are served here too.
   */
  ap?: { side?: boolean };
}

export interface WizardSubnet {
  /** Router address, e.g. "192.168.1.1". */
  address: string;
  /** Prefix length; the UI offers 24, 23 and 22. */
  mask: number;
}

export type WizardDns =
  | { mode: 'encrypted' } // DNS over HTTPS, Quad9 + Cloudflare
  | { mode: 'provider' } // the servers the uplink hands out
  | { mode: 'custom'; servers: string[] }; // 1–2 addresses

/** Step "LAN": the Home network, plus the subnets of Guests and Smart home when a port or Wi-Fi uses them. */
export interface WizardLan extends WizardSubnet {
  dhcp: {
    /** First and last address handed out, inside the subnet, e.g. "192.168.1.100" – "192.168.1.250". */
    start: string;
    end: string;
    /** Lease time in hours, 1–168. */
    leasetime: number;
  };
  /** Local domain, e.g. "home.lan". */
  domain: string;
  dns: WizardDns;
  /** Absent: keep the current one, or 192.168.40.1/24 for a new guest network. */
  guest?: WizardSubnet;
  /** Absent: keep the current one, or 192.168.30.1/24 for a new smart-home network. */
  iot?: WizardSubnet;
}

/** One Wi-Fi network: an SSID on one or more bands. */
export interface WizardWifiNetwork {
  /** The network it serves. */
  network: 'lan' | 'guest' | 'iot';
  enabled: boolean;
  ssid: string;
  /** 8–63 characters or 64 hex digits; not used with `none`. */
  key?: string;
  encryption: WifiEncryption;
  /** Bands it is on, all among the detected radios. 6 GHz always uses WPA3 (`sae`). */
  bands: WifiBand[];
  /** "One name on all bands" off: the SSID per band (bands not listed use `ssid`). */
  band_ssids?: Partial<Record<WifiBand, string>>;
  hidden?: boolean;
}

/** Step "Wi-Fi". */
export interface WizardWifi {
  /** ISO 3166-1 alpha-2, e.g. "FR". Sets the allowed channels on every radio. */
  country: string;
  /** At most one per `network`. A network left out is removed. */
  networks: WizardWifiNetwork[];
}

/** Step "System". */
export interface WizardSystem {
  /** RFC 1123 label, e.g. "orbo-home". */
  hostname: string;
  /** IANA zone, e.g. "Europe/Paris". The router derives `system.timezone` (POSIX TZ) from it. */
  zonename: string;
  /** Daily release check against downloads.openwrt.org. Off by default. */
  update_check: boolean;
  theme: 'system' | 'light' | 'dark';
}

/** Everything the wizard collected, one section per step. */
export interface WizardPlan {
  admin: WizardAdmin;
  ports?: WizardPorts;
  internet?: WizardInternet;
  lan?: WizardLan;
  wifi?: WizardWifi;
  system: WizardSystem;
  /**
   * router packages (#403): `false` leaves out those no answer needs (a small flash). Default: a router gets
   * all four, another role none.
   */
  router_packages?: boolean;
}

/** One problem with a plan: the step to send the user back to and the field to mark. */
export interface WizardIssue {
  step: WizardStepId;
  /** Path in the plan, e.g. "lan.dhcp.end", "wifi.networks.0.key", "ports.roles.lan2". */
  field: string;
  /** i18n key suffix, e.g. "out-of-range", "too-short", "request-port", "reconnect". */
  code: string;
  /** Values for the message, e.g. { min: "192.168.1.2" }. */
  params?: Record<string, string | number>;
}

/** `orbo.wizard validate`: what staging the plan would do, without staging anything. */
export interface WizardValidation {
  valid: boolean;
  /** Blocking: `stage` refuses the plan while there is one. */
  errors: WizardIssue[];
  /** Not blocking, shown on the step and on the review. */
  warnings: WizardIssue[];
  /** The UCI changes `stage` would make ("Advanced details", "Show all changes"). Empty when invalid. */
  changes: PendingChange[];
  /** Set when this page will be lost after apply (W8b reconnect guide). */
  reconnect?: {
    /** New address of the UI, e.g. "http://192.168.1.1:8888". */
    url: string;
    /** Wi-Fi to join when the main SSID or its password changes. */
    ssid?: string;
    /** `WIFI:T:SAE;S:…;P:…;;` payload for the QR code of `ssid`. */
    qr?: string;
    /* bridge mode (#232) */
    /** Bridge mode turns on or off: the computer needs a new address (`url` is where Orbo will be). */
    bridge?: 'on' | 'off';
    /** Bridge on: Orbo's fallback address on the LAN ports, e.g. "http://192.168.254.1:8888". */
    fallback?: string;
    /** The router's name in the upstream box's device list. */
    hostname?: string;
    /* mesh (#250) */
    /** Satellite mode turns on (`bridge: "on"`) or off: the guide speaks of the main router, not the box. */
    satellite?: boolean;
    /** Satellite on: the main router's name (its device list has this router). */
    main?: string;
    /** access point mode (#345) turns on (`bridge: "on"`, `satellite: true`): the guide speaks of the upstream router. */
    ap?: boolean;
    /** switch mode (#401) turns on (`bridge: "on"`, `satellite: true`): as `ap`. */
    switch?: boolean;
  };
}

/** `orbo.wizard status`: whether to run the wizard, and what this router has. */
export interface WizardStatus {
  /** Set up already (the wizard finished, or `orbo.main.configured`): the wizard offers "Skip". */
  configured: boolean;
  /** root has a password. False on a fresh install, where the wizard opens on first access. */
  password_set: boolean;
  /** Steps this router offers, in order (e.g. no `wifi` without radios). */
  steps: WizardStepId[];
  /**
   * Detected radios (W1 "3 radios detected"). `ap_sta`: whether the radio can join an upstream Wi-Fi and
   * serve an access point at once (from the driver); absent when the router could not tell.
   */
  radios: { radio: string; band: WifiBand; ap_sta?: boolean }[];
  /** A wizard change set is staged or waiting for Keep; `finish` is due after Keep. */
  pending: boolean;
  /** Unix time the wizard last finished. */
  finished_at?: number;
  /** switch mode (#401) is on, or proposed: a device with many ports, no WAN port and no radio. */
  switch?: boolean;
}

/** A time zone from the router's zoneinfo table, e.g. { name: "Europe/Paris", tz: "CET-1CEST,M3.5.0,M10.5.0/3" }. */
export interface TimeZone {
  name: string;
  tz: string;
}

/** `orbo.wizard restore`: a backup archive staged as one change set. */
export interface WizardRestore {
  /** Configs found in the archive and staged, e.g. ["network", "wireless"]. */
  configs: string[];
  /** Archive entries not restored (configs Orbo does not write), e.g. ["etc/config/luci"]. */
  skipped: string[];
  status: ApplyStatus;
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
  /** Speed now (#316), bytes/s over the router's last sample; absent when that sample is stale or older routers. */
  rate?: TrafficBytes;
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

/* ── dns (#56): orbo.dns ────────────────────────────────────────────── */

/** DNS-over-HTTPS providers Orbo knows; anything else is `custom`. */
export type DohProviderId = 'quad9' | 'cloudflare' | 'google' | 'custom';

/** One https-dns-proxy instance (primary on 127.0.0.1#5053, secondary on #5054). */
export interface DohProvider {
  id: DohProviderId;
  name: string;
  url: string;
  /** Plain DNS servers used once to resolve the provider's host name. */
  bootstrap: string[];
  port: number;
}

/** Where dnsmasq forwards: the ISP's servers, the user's servers, or DNS-over-HTTPS. */
export type DnsUpstreamMode = 'provider' | 'custom' | 'encrypted';

export interface DnsUpstream {
  mode: DnsUpstreamMode;
  /** `custom` only. Conditional forwarding entries (`/domain/ip`) are not listed. */
  servers: string[];
  /** https-dns-proxy instances, by port (empty unless DoH is on). */
  doh: DohProvider[];
  /** https-dns-proxy is installed (optional, #403). */
  doh_available: boolean;
  /** Encrypted DNS was chosen and starts once https-dns-proxy is installed (#403). */
  doh_pending?: true;
  /** At least one instance runs. */
  doh_running: boolean;
}

/** `setUpstream` argument. */
export interface DnsUpstreamSet {
  mode: DnsUpstreamMode;
  /** `custom`: 1–4 IPv4 addresses, `ip#port` allowed. */
  servers?: string[];
  /** `encrypted`: 1–2 providers, primary first (default Quad9 then Cloudflare). */
  doh?: ({ id: Exclude<DohProviderId, 'custom'> } | { id: 'custom'; url: string; bootstrap: string[] })[];
}

/** `off`: neither filtering nor a group uses it; `pending`: not downloaded yet. */
export type BlocklistStatus = 'ok' | 'pending' | 'error' | 'off';

export interface Blocklist {
  /** UCI section name (`dnsl_…`). */
  id: string;
  name: string;
  url: string;
  enabled: boolean;
  /** Domains in the last good download. */
  domains: number;
  status: BlocklistStatus;
  /** `download-failed`, `too-large`, `empty`, `no-space`; the previous download stays in use. */
  error?: string;
  /** Last good download (Unix seconds). */
  updated_at?: number;
  /** Last attempt (Unix seconds). */
  checked_at?: number;
  /** The list alone went over `max_domains`. */
  capped?: boolean;
}

/** `setLists` entry; leave `id` out to add a list. */
export interface BlocklistSet {
  id?: string;
  name: string;
  url: string;
  enabled?: boolean;
}

/** Extra lists for devices parental controls tag `tag` (#58). */
export interface DnsGroup {
  tag: string;
  lists: string[];
  /** Domains in the group's compiled file. */
  domains: number;
}

export type DnsSchedule = 'daily' | 'weekly' | 'manual';

/** Today's counters (router local day). */
export interface DnsStats {
  /** YYYY-MM-DD */
  day: string;
  /** Lookups dnsmasq handled today (forwarded + answered locally, cache and blocked included). */
  queries: number;
  /** Blocked lookups today, from the query log; null while the query log is off. */
  blocked: number | null;
  /** When `blocked` started counting (the query log was turned on today). */
  blocked_since?: number;
  /** First sample today. */
  since?: number;
  /** `none`: dnsmasq answers no metrics. */
  source: 'dnsmasq' | 'none';
}

export interface DnsStatus {
  filtering: boolean;
  schedule: DnsSchedule;
  /** "HH:MM", router local time (Mondays for `weekly`). */
  update_at: string;
  lists: Blocklist[];
  allow: string[];
  groups: DnsGroup[];
  /** Domains dnsmasq blocks now (all enabled lists, deduplicated, allowlist removed). */
  domains: number;
  /** `max_domains` was reached: some domains are not blocked. */
  capped: boolean;
  max_domains: number;
  query_log: boolean;
  rebind_protection: boolean;
  upstream: DnsUpstream;
  stats: DnsStats;
  /** A download is running. */
  updating: boolean;
  /** "Update now" waits for the next minute's run. */
  queued: boolean;
  last_update?: number;
  next_update?: number;
  /** The job's cron line is installed. */
  cron: boolean;
}

/** `setFiltering` argument: only the keys given change. */
export interface DnsFilteringSet {
  enabled?: boolean;
  schedule?: DnsSchedule;
  update_at?: string;
  /** Replaces the allowlist. */
  allow?: string[];
  query_log?: boolean;
  rebind_protection?: boolean;
}

export interface DnsLogEntry {
  /** Unix seconds. */
  t: number;
  /** Client address. */
  client: string;
  /** Record type (A, AAAA, HTTPS, …). */
  type: string;
  domain: string;
  /** `cached`: answered from dnsmasq's cache; `local`: a local name. */
  result: 'blocked' | 'allowed' | 'cached' | 'local';
}

/* ── DNS statistics (#294) ─────────────────────────────────────────── */

export type DnsRange = '24h' | '7d';

export interface DnsBucket {
  /** Start of the hour (24h) or of the local day (7d), Unix seconds. */
  t: number;
  allowed: number;
  blocked: number;
}

export interface DnsCount {
  domain: string;
  count: number;
}

/** One device's figures (`orbo.dns stats` with `client`): today, chart over the last 24 h. */
export interface DnsDeviceInsights {
  client: string;
  lookups: number;
  blocked: number;
  last?: { t: number; domain: string };
  buckets: DnsBucket[];
  top_domains: DnsCount[];
  top_blocked: DnsCount[];
}

/** `orbo.dns stats`: what the query log adds up to, kept in RAM for 7 days while the log is on. */
export interface DnsInsights {
  enabled: boolean;
  range: DnsRange;
  /** 24 hourly buckets (24h) or 7 daily ones (7d), oldest first. */
  buckets: DnsBucket[];
  /** Over the chart's period. */
  lookups: number;
  blocked: number;
  cached: number;
  /** Over today (24h) or the 7 days (7d). */
  devices: number;
  top_domains: DnsCount[];
  top_blocked: (DnsCount & { client?: string })[];
  top_clients: { client: string; count: number; blocked: number }[];
  device?: DnsDeviceInsights;
}

export interface DnsLog {
  /** The query log is on (entries stay until the router restarts or the log is turned off). */
  enabled: boolean;
  /** Newest first. */
  entries: DnsLogEntry[];
  /** Today, most blocked first (10 at most); `client` blocked most often. */
  top_blocked: { domain: string; count: number; client?: string }[];
}

/* ── parental (#58): orbo.parental ──────────────────────────────────── */

export type ParentalDay = 'sun' | 'mon' | 'tue' | 'wed' | 'thu' | 'fri' | 'sat';

/** DNS filtering for a group, enforced by the DNS plugin (#56) through the group's dnsmasq tag. */
export type ParentalFilter = 'off' | 'adult';

/** What is enforced for a group or device right now. Times are Unix seconds. */
export interface ParentalState {
  blocked: boolean;
  reason?: 'pause' | 'schedule';
  /** Schedule id, when `reason` is `schedule`. */
  schedule?: string;
  /** When the block ends; absent while blocked: until resumed (or a schedule that never ends). */
  until?: number;
  /** Next schedule start after the current block (absent: no enabled schedule). */
  next_pause?: number;
}

export interface ParentalSchedule {
  id: string;
  group: string;
  name: string;
  enabled: boolean;
  /** Days the offline window starts on. */
  days: ParentalDay[];
  /** `HH:MM`, router local time. A stop not after the start ends the next day. */
  start: string;
  stop: string;
}

export interface ParentalGroup {
  id: string;
  name: string;
  enabled: boolean;
  /** Upper case, colon separated. */
  macs: string[];
  filter: ParentalFilter;
  /** The dnsmasq tag #56 gives the group's devices (`orbo_parental_<id>`). */
  dns_tag: string;
  paused: boolean;
  pause_until?: number;
  schedules: ParentalSchedule[];
  state: ParentalState;
}

/** A device paused on its own ("Pause one device without changing the group"). */
export interface ParentalDevice {
  mac: string;
  name?: string;
  paused: boolean;
  pause_until?: number;
  /** Ids of the groups it is in. */
  groups: string[];
  state: ParentalState;
}

export interface ParentalDnsHook {
  group: string;
  tag: string;
  filter: ParentalFilter;
  macs: string[];
}

export interface ParentalStatus {
  /** Router clock (Unix seconds). */
  now: number;
  /** POSIX TZ string the schedules are evaluated in. */
  timezone: string;
  groups: ParentalGroup[];
  devices: ParentalDevice[];
  /** MACs without internet now. */
  blocked: string[];
  dns: ParentalDnsHook[];
  /** Orbo's parental lines in the crontab. */
  cron: number;
  /** Last sync (Unix seconds). */
  synced_at?: number;
  /** Last sync could not load the nftables table. */
  error?: string;
}

export interface ParentalGroupInput {
  /** Absent: a new group. */
  id?: string;
  name: string;
  macs: string[];
  enabled?: boolean;
  filter?: ParentalFilter;
}

export interface ParentalScheduleInput {
  /** Absent: a new schedule. */
  id?: string;
  group: string;
  name: string;
  days: ParentalDay[];
  start: string;
  stop: string;
  enabled?: boolean;
}

/** A group (by id) or one device (by MAC). */
export type ParentalTarget = { group: string; mac?: never } | { mac: string; group?: never };

/* ── vpn (#54): WireGuard server, peers and VPN clients (orbo.vpn) ──────── */

/** What a server peer may reach: everything through home, or the home network only. */
export type VpnAccess = 'full' | 'lan';

/** Live tunnel data from `wg show`. `connected` = a handshake in the last 180 s. */
export interface VpnLive {
  connected: boolean;
  /** Unix seconds; absent when the peer never connected. */
  last_handshake?: number;
  rx_bytes: number;
  tx_bytes: number;
  /** Where the other side is seen from, while connected ("203.0.113.9:4500"). */
  remote?: string;
}

/** The home WireGuard server (`wg0`). Never carries its private key. */
export interface VpnServer {
  interface: string;
  enabled: boolean;
  /** netifd has the interface up. */
  up: boolean;
  port: number;
  /** The router's address in the VPN network ("10.8.0.1"). */
  address: string;
  /** "10.8.0.0/24". */
  subnet: string;
  /** Host name peer configs dial (DDNS), when set. */
  endpoint?: string;
  /** Current WAN address, used when no endpoint is set. */
  wan_address?: string;
  public_key?: string;
}

/** A device allowed to connect to the server. `id` is its UCI section. */
export interface VpnPeer extends VpnLive {
  id: string;
  name: string;
  /** Its VPN address ("10.8.0.2"). */
  address: string;
  access: VpnAccess;
  enabled: boolean;
  public_key: string;
}

/** `orbo.vpn addPeer`: the device's wg-quick config, shown ONCE (QR code and download). */
export interface VpnPeerCreated {
  peer: VpnPeer;
  config: string;
  status: ApplyStatus;
}

/** A home device routed through a VPN client. */
export interface VpnClientDevice {
  /** Upper case. */
  mac: string;
  /** Its (pinned) IPv4 address, which the policy rules match. */
  ip: string;
  /** Block its internet when the tunnel is down (only while the client is on). */
  kill_switch: boolean;
}

/** A VPN provider connection imported from a wg-quick file (`orbo_vpnc<n>`). */
export interface VpnClient extends VpnLive {
  id: string;
  name: string;
  enabled: boolean;
  up: boolean;
  /** "vpn.office.example:51820". */
  endpoint: string | null;
  /** Tunnel addresses from the file. */
  addresses: string[];
  devices: VpnClientDevice[];
}

export interface VpnClientImport {
  client: VpnClient;
  /** wg-quick-only keys that were ignored (PostUp, Table, …). */
  ignored: string[];
  status: ApplyStatus;
}

export interface VpnStatus {
  /** Null until the server is set up. */
  server: VpnServer | null;
  peers: VpnPeer[];
  clients: VpnClient[];
}

export interface VpnServerSettings {
  enabled: boolean;
  port?: number;
  /** Router address in CIDR form ("10.8.0.1/24"). */
  subnet?: string;
  /** DDNS name or address; "" clears it. */
  endpoint?: string;
}

/** `updateClient` device entry; `ip` defaults to the static or current DHCP lease. */
export interface VpnClientDeviceInput {
  mac: string;
  ip?: string;
  kill_switch?: boolean;
}

/* speedtest (#61) */

export type SpeedtestState = 'idle' | 'running' | 'done' | 'failed' | 'cancelled';
export type SpeedtestPhase = 'starting' | 'latency' | 'download' | 'upload';
export type SpeedtestError = 'unreachable' | 'no-tls' | 'no-wan' | 'interrupted' | 'internal';
/** Bufferbloat grade from the extra latency under load: A < 30 ms, B < 60, C < 200, D < 400, F. */
export type BufferbloatGrade = 'A' | 'B' | 'C' | 'D' | 'F';

/** One finished speed test. Speeds in bit/s, latencies in ms (medians). */
export interface SpeedtestResult {
  /** Start (Unix seconds). */
  ts: number;
  /** netifd interface (line) it ran on, e.g. `wan`, and its device. */
  iface: string;
  device?: string;
  /** Host name of the server. */
  server?: string;
  /** sqm-scripts shaped this line during the test (speeds are then the shaped ones). */
  sqm: boolean;
  /** Seconds per direction. */
  duration?: number;
  down_bps: number;
  up_bps: number;
  /** Data the test used, both directions. */
  bytes: number;
  /** Missing when the ping host did not answer (with the loaded ones, `bloat_ms` and `grade`). */
  idle_ms?: number;
  jitter_ms?: number;
  loaded_down_ms?: number;
  loaded_up_ms?: number;
  /** The worse of the two loaded latencies. */
  loaded_ms?: number;
  /** `loaded_ms - idle_ms`, never negative. */
  bloat_ms?: number;
  grade?: BufferbloatGrade;
  /** Run by the schedule (#397). */
  scheduled?: boolean;
}

export interface SpeedtestEstimate {
  /** Bytes a run will use. */
  bytes: number;
  /** `last`: from the last result; `limit`: no result yet, the configured upper bound. */
  basis: 'last' | 'limit';
}

export interface SpeedtestStatus {
  state: SpeedtestState;
  /** 0–100. */
  progress: number;
  /** Only while running. */
  phase?: SpeedtestPhase;
  started?: number;
  finished?: number;
  iface?: string;
  /** The run was started by the schedule (#397). */
  scheduled?: boolean;
  /** Measured so far in this run. */
  live?: { idle_ms?: number; down_bps?: number; up_bps?: number };
  error?: SpeedtestError;
  /** Newest result. */
  last?: SpeedtestResult;
  /** Host name of the server the test contacts. */
  server: string;
  estimate: SpeedtestEstimate;
}

export interface SpeedtestLine {
  iface: string;
  device: string;
  /** Carries the router's own traffic (lowest-metric default route); others need mwan3. */
  primary: boolean;
}

export interface SpeedtestSettings {
  /** Results also kept on flash. Off by default. */
  persist: boolean;
  db: string;
  saved_at?: number;
  download_url: string;
  upload_url: string;
  ping_host: string;
  server: string;
  /** Seconds per direction. */
  duration: number;
  streams: number;
  /** At most this many MB per direction. */
  limit_mb: number;
  lines: SpeedtestLine[];
  mwan3: boolean;
}

/* ── scheduled speed tests (#397) ────────────────────────────────────── */

/**
 * What a scheduled test said about the line: `ok`, `low` (clearly under the promise, nothing on the router
 * explains it), `unsure` (under it, but the router may be the limit: `reason`), `unrated` (no promised speed
 * given), `failed`, `skipped`.
 */
export type SpeedVerdict = 'ok' | 'low' | 'unsure' | 'unrated' | 'failed' | 'skipped';

export interface SpeedScheduleLast {
  ts: number;
  verdict: SpeedVerdict;
  /**
   * unsure: `sqm`, `link`, `cpu`, `test-limit`, `wifi`, `in-use`; skipped: `allowance`, `allowance-left`, `down`,
   * `mwan3`, `running`, `in-use`, `clock`, `cancelled`; failed: a `SpeedtestError`.
   */
  reason?: string;
  /** The directions that are under the promise. */
  low?: ('down' | 'up')[];
  down_bps?: number;
  up_bps?: number;
}

export interface SpeedScheduleLine {
  iface: string;
  /** The line has an Internet connection now. */
  up: boolean;
  /** The router can test it: the main line, or any line with mwan3. */
  testable: boolean;
  enabled: boolean;
  /** What the provider promises, kbit/s; 0 = not given. */
  down_kbit: number;
  up_kbit: number;
  /** Has a data allowance (#363): skipped unless `allow_metered`. */
  metered: boolean;
  allow_metered: boolean;
  /** Bytes a test should take. */
  estimate: number;
  /** Low results in a row (at most `alert_after`). */
  low: number;
  /** When the alert was given, until the line is well again. */
  alerted?: number;
  last?: SpeedScheduleLast;
}

export interface SpeedSchedule {
  enabled: boolean;
  frequency: 'daily' | 'weekly';
  /** For `weekly`. */
  day: ParentalDay;
  /** HH:MM, the router's local time. */
  time: string;
  /** Host name of the server the tests contact. */
  server: string;
  /** Under this percentage of the promise a result is low. */
  low_pct: number;
  /** Low results in a row before the alert. */
  alert_after: number;
  lines: SpeedScheduleLine[];
}

export interface SpeedScheduleInput extends Pick<SpeedSchedule, 'enabled' | 'frequency' | 'day' | 'time'> {
  /** Lines left out keep their settings. */
  lines: Pick<SpeedScheduleLine, 'iface' | 'enabled' | 'down_kbit' | 'up_kbit' | 'allow_metered'>[];
}

/* ── upnp (#51): UPnP / NAT-PMP mappings (orbo.upnp) ─────────────────── */

/** A port a device opened through UPnP or NAT-PMP (a line of miniupnpd's lease file). */
export interface UpnpMapping {
  proto: 'TCP' | 'UDP';
  /** Port on the internet side. */
  ext_port: number;
  /** The device's address and port. */
  ip: string;
  port: number;
  /** What the device called it, e.g. "Xbox". */
  description: string;
  /** Unix seconds; absent when it does not expire. */
  expires?: number;
}

export interface UpnpStatus {
  /** miniupnpd (package miniupnpd-nftables) is installed. */
  installed: boolean;
  /** `upnpd` is enabled in the committed config. */
  enabled: boolean;
  running: boolean;
  /** Mappings in force (empty while miniupnpd is not running). */
  mappings: UpnpMapping[];
  /** `clear` only: how many mappings it removed. */
  cleared?: number;
}

/* ── casting and printers across networks (#362): orbo.reflector ─────── */

export interface ReflectorStatus {
  /** avahi-daemon (package avahi-nodbus-daemon) is installed. */
  installed: boolean;
  /** `orbo.mdns.reflect` is 1 in the committed config. */
  enabled: boolean;
  running: boolean;
  /** Networks it reflects between (those that face the internet are never in it). */
  networks: string[];
}

/* ── what is open (#396): orbo.exposure ─────────────────────────────── */

export interface ExposureStatus {
  /** fw4's rules are loaded in the kernel; `unknown` when nft did not answer. */
  firewall: 'on' | 'off' | 'unknown';
  /** Firewall files with rules Orbo does not read (nftables snippets, includes), at most 20. */
  custom: string[];
}

/* ── system (#66): backup, uploads, sysupgrade, scheduled reboot (orbo.system) ── */

export type RebootDay = 'daily' | 'sun' | 'mon' | 'tue' | 'wed' | 'thu' | 'fri' | 'sat';

export interface RebootSchedule {
  enabled: boolean;
  day: RebootDay;
  /** `HH:MM`, router local time. */
  time: string;
  /** Next restart (Unix seconds), when enabled. */
  next?: number;
}

export interface FirmwareCheck {
  ok: boolean;
  /** Why `sysupgrade -T` refuses the image (empty when it passes). */
  messages: string[];
}

export interface SystemUpload {
  kind: 'backup' | 'firmware';
  state: 'receiving' | 'complete' | 'flashing';
  size: number;
  received: number;
  /** Set once complete. */
  sha256?: string;
  /** Firmware only, after `firmwareCheck`. */
  check?: FirmwareCheck;
  /** firmware (#252): built by the Attended Sysupgrade server (`orbo.firmware`), not uploaded. */
  source?: 'asu';
}

/** temperature (#365): one sensor of the router, in degrees Celsius. */
export interface TemperatureSensor {
  id: string;
  /** The kernel's name (`cpu-thermal`, `ath11k_hwmon`, …). */
  name: string;
  kind: 'cpu' | 'wifi' | 'sfp' | 'disk' | 'other';
  c: number;
  /** The sensor's own critical threshold, when it gives one. */
  crit?: number;
  /** Against `crit` only: always `ok` without one. `warm` within 10 degrees of it. */
  level: 'ok' | 'warm' | 'critical';
}

export interface SystemStatus {
  /** Largest upload RAM allows now (bytes). */
  upload_max: number;
  /** Largest `uploadChunk` data, in base64 characters. */
  chunk_max: number;
  /** Largest backup that can be restored (bytes). */
  backup_max: number;
  upload: SystemUpload | null;
  reboot: RebootSchedule;
  /** luci (#201): whether LuCI is installed, and its ports from `uhttpd.main`. */
  luci: LuciStatus;
}

/** luci (#201): `installed` comes from LuCI's own files (/www/cgi-bin/luci), not from uhttpd. */
export interface LuciStatus {
  installed: boolean;
  /** First `uhttpd.main` `listen_http` port; null when LuCI is missing or unknown. */
  http_port: number | null;
  /** First `uhttpd.main` `listen_https` port. */
  https_port: number | null;
}

export interface SystemBackup {
  /** `backup-<hostname>-<YYYY-MM-DD>.tar.gz` */
  name: string;
  size: number;
  /** The .tar.gz, base64. */
  data: string;
}

/* ── logs (#62): the system log (logd `log read`) ──────────────────────── */

/** One logd line. */
export interface LogEntry {
  /** logd's sequence number (restarts with the router). */
  id: number;
  /** Milliseconds since the epoch. */
  time: number;
  /** syslog priority: facility * 8 + level (0 emerg … 7 debug). */
  priority: number;
  /** `kernel`, `syslog`, `klog`, … */
  source: string;
  msg: string;
}

/* ── settings (#64): orbo.admin ───────────────────────────────────────── */

export interface AdminStatus {
  password_set: boolean;
  /** Last password change (Unix seconds, day precision). */
  password_changed?: number;
  ssh: { keys: number; key_only: boolean };
}

/* ── apps (#78): per-application traffic from netifyd (orbo.apps) ───────── */

export type AppCategory = 'video' | 'music' | 'calls' | 'messaging' | 'social' | 'gaming' | 'cloud' | 'web';

/** One device's bytes for an app today. rx = downloaded by the device, tx = uploaded. */
export interface AppDevice {
  /** "AA:BB:CC:DD:EE:FF" */
  mac: string;
  rx: number;
  tx: number;
}

/** An app's bytes today. */
export interface AppUsage {
  /** netifyd's application name, e.g. `netify.youtube`; `unknown`, or `other` beyond the cap. */
  id: string;
  /** "YouTube" (English, from the router's table). */
  name: string;
  category?: AppCategory;
  rx: number;
  tx: number;
  /** Top devices (at most 20). */
  devices: AppDevice[];
}

/** One local day of per-app totals. */
export interface AppDay {
  /** `YYYY-MM-DD`, router local time. */
  day: string;
  apps: { id: string; name: string; rx: number; tx: number }[];
}

export interface AppsStatus {
  /** netifyd is installed. */
  installed: boolean;
  /** Turned on (UCI enabled and started at boot). */
  enabled: boolean;
  running: boolean;
  /** /etc/netifyd.conf has Orbo's local-only settings (no sink, no updates, no TCP socket). */
  local_only: boolean;
  /** Unix seconds: start of today's counting. Absent before anything was counted. */
  since?: number;
  /** Unix seconds: last export counted. */
  updated?: number;
  /** Today, by total (at most 50). */
  apps: AppUsage[];
  /** Last 7 days, oldest first, today last. */
  days: AppDay[];
}

/* ── banip (#364): known malicious addresses (orbo.banip) ───────────────── */

/** One of banIP's lists. */
export interface BanipList {
  /** banIP's feed name, e.g. `spamhaus`. */
  id: string;
  /** One Orbo offers and describes; `false`: chosen in LuCI. */
  known: boolean;
  selected: boolean;
  recommended: boolean;
  /** In force now. `false` while selected and active: not downloaded, or empty. */
  loaded: boolean;
  /** MB of free memory needed to load it. */
  memory: number;
  /** Packets dropped from / to its addresses since the lists were loaded. */
  inbound: number;
  outbound: number;
  /** banIP's own description, for an unknown list. */
  description?: string;
}

export interface BanipAllow {
  /** An address or network; a MAC address or a domain when added in LuCI. */
  address: string;
  kind: 'ip' | 'mac' | 'domain';
  name?: string;
}

export interface BanipStatus {
  installed: boolean;
  enabled: boolean;
  state: 'off' | 'loading' | 'active' | 'error';
  /** With `error`: no Internet interface, none of the lists could be loaded, banIP is not running. */
  reason?: 'no-wan' | 'no-list' | 'stopped';
  /** Set up in LuCI: Orbo changes only the lists and the allow list. */
  custom: boolean;
  lists: BanipList[];
  allow: BanipAllow[];
  /** Always allowed, kept up to date by Orbo: private ranges, the router, its gateway and DNS servers. */
  automatic: string[];
  /** Packets dropped since the lists were loaded. */
  blocked: number;
  /** Addresses and networks loaded. */
  entries?: number;
  /** Unix seconds: when the lists were loaded. */
  loaded_at?: number;
  /** MB. `base`: what must be available besides the lists. */
  memory?: { total: number; available: number; base: number };
}

/* ── storage (#77): USB drives and sharing (orbo.storage) ─────────────── */

/** A drive that is not the router's own (a USB stick or disk, an SD card): one partition. */
export interface StorageDrive {
  /** `/dev/sda1` */
  device: string;
  /** File-system label (`block info`). */
  label?: string;
  /** `exfat`, `vfat`, `ext4`, `ntfs`, … */
  fs?: string;
  uuid?: string;
  /** Where it is mounted, null when it is not. */
  mount: string | null;
  /** Bytes: the file system's size when mounted, else the partition's. */
  size?: number;
  /** Free bytes, when mounted. */
  free?: number;
  /** On a USB port. */
  usb: boolean;
}

export interface StorageService {
  installed: boolean;
  running: boolean;
}

export interface StorageStatus {
  drives: StorageDrive[];
  /** block-mount mounts drives when they are plugged in (`fstab` `anon_mount '1'`). */
  automount: boolean;
  /** ksmbd (package ksmbd-server). */
  smb: StorageService;
  /** minidlna. */
  dlna: StorageService;
}

/** `orbo.storage.folders` (#171): folder names under `path`, sorted, no dot folders, at most 200. */
export interface StorageFolders {
  path: string;
  folders: string[];
}

/* install space (#251): extroot on a drive or on unused flash (orbo.storage space) */

/** Where apk writes (`/overlay`). */
export interface SpaceOverlay {
  device: string;
  fs: string;
  /** Bytes (`df -kP /overlay`). */
  size: number;
  free: number;
  /** The overlay is Orbo's extroot now. */
  extroot: boolean;
}

/**
 * Orbo's extroot: `pending` set up, restart to use it; `active` in use; `missing` set up but the router
 * started without it; `stopping` turned off, in use until the restart; `manual` made by hand (left alone).
 */
export type ExtrootState = 'off' | 'pending' | 'active' | 'missing' | 'stopping' | 'manual';

export interface SpaceExtroot {
  state: ExtrootState;
  kind?: 'drive' | 'flash';
  /** `/dev/sda1`, `ubi0:orbo_extra`. */
  device?: string;
  uuid?: string;
  /** `stopExtra` can turn it off. */
  revertable: boolean;
  /** Why a drive cannot be used now. */
  blocked?: 'no-overlay' | 'no-block' | 'no-mkfs';
}

export type FlashRole = 'boot' | 'calibration' | 'firmware' | 'backup' | 'vendor' | 'unknown';

/** A `/proc/mtd` partition. Never touched by Orbo. */
export interface FlashPart {
  index: number;
  name: string;
  size: number;
  role: FlashRole;
  /** The UBI device attached to it. */
  ubi?: string;
  /** Not attached, but holds a UBI image (a backup firmware slot). */
  ubi_image?: boolean;
  in_use: boolean;
}

export interface FlashVolume {
  id: number;
  name: string;
  size: number;
  /** `orbo`: Orbo's own `orbo_extra`. */
  role: 'system' | 'orbo' | 'unknown';
  in_use: boolean;
}

export interface FlashUbi {
  /** `ubi0` */
  device: string;
  mtd: number | null;
  size: number;
  /** Free LEBs, bytes. */
  free: number;
  leb_size: number;
  /** Holds the overlay. */
  overlay: boolean;
  volumes: FlashVolume[];
}

export type FlashNote =
  | 'no-overlay'
  | 'extroot'
  | 'no-mtd'
  | 'nor'
  | 'not-ubi'
  | 'ubi-full'
  | 'ubi-small'
  | 'no-ubifs-extroot'
  | 'unknown-volume'
  | 'backup-firmware'
  | 'other-ubi';

/** The read-only flash report and the one action Orbo may offer (a new UBI volume of free LEBs). */
export interface FlashReport {
  parts: FlashPart[];
  ubi: FlashUbi[];
  verdict: 'action' | 'info' | 'none';
  notes: FlashNote[];
  offer: { ubi: string; size: number; reuse: boolean } | null;
  /** The offer needs this feature first. */
  needs?: 'ubi';
}

export interface SpaceJob {
  kind: 'drive' | 'flash';
  device: string;
  size?: number;
  state: 'running' | 'done' | 'failed';
  step: 'prepare' | 'format' | 'volume' | 'config' | 'copy' | 'done';
  error?: string;
  /** Unix seconds of the last update. */
  at: number;
}

/** `orbo.storage space`. */
export interface StorageSpace {
  overlay: SpaceOverlay | null;
  extroot: SpaceExtroot;
  flash: FlashReport;
  job: SpaceJob | null;
}

/* /install space (#251) */

/* terminal (#202) */

/** `orbo.terminal.open`: where the browser connects to the one-shot ttyd. */
export interface TerminalSession {
  /** 8890 */
  port: number;
  /** `/<32 hex>/`: the per-session secret base path. */
  path: string;
  /** ttyd speaks HTTPS (Orbo's certificate). */
  tls: boolean;
  /** The IPv4 address ttyd listens on: the LAN's, or in bridge mode the one the browser used (#284). */
  address: string;
  /** Unix time (s) by which the browser must connect, or ttyd stops. */
  expires: number;
  /** Seconds without input or output before the shell is closed. */
  idle_timeout: number;
}

/* ── tailscale (#209): Tailscale on the router (orbo.tailscale) ─────────── */

/**
 * `stopped` (tailscaled not running, or `tailscale down`), `needs-login`, `needs-approval` (an admin
 * must approve the device in the Tailscale admin console), `starting`, `running`, `unknown`.
 */
export type TailscaleState =
  'stopped' | 'needs-login' | 'needs-approval' | 'starting' | 'running' | 'unknown';

export interface TailscalePeer {
  /** Tailscale's node id. */
  id: string;
  name: string;
  /** MagicDNS name, without the final dot. */
  dns_name?: string;
  os?: string;
  ips: string[];
  online: boolean;
  /** Unix seconds; absent when Tailscale does not know (or the peer is online now). */
  last_seen?: number;
  /** The router sends its internet traffic through this peer. */
  exit_node: boolean;
  /** This peer offers itself as an exit node. */
  exit_node_option: boolean;
  rx: number;
  tx: number;
  /** Subnet routes it shares (approved), without the exit node's 0.0.0.0/0 and ::/0. */
  routes: string[];
}

/** Tailscale's own settings (`tailscale set`), not UCI. */
export interface TailscaleOptions {
  /** Offer the router as an exit node (`--advertise-exit-node`). */
  exit_node: boolean;
  /** Share the home network: advertise `lan_subnets` (`--advertise-routes`). */
  lan_routes: boolean;
  /** Use the routes other devices share (`--accept-routes`). */
  accept_routes: boolean;
}

export interface TailscaleStatus {
  /** `/usr/sbin/tailscale` exists (feature `tailscale`). */
  installed: boolean;
  /** Starts at boot (`/etc/rc.d/S??tailscale`). */
  enabled: boolean;
  /** tailscaled answers `tailscale status`. */
  running: boolean;
  state: TailscaleState;
  /** Where the status came from: tailscaled's LocalAPI socket, or the `tailscale` CLI. */
  source?: 'localapi' | 'cli';
  /** Tailscale's BackendState, as it said it. */
  backend_state?: string;
  /** While signed out: the page to open to sign in (`https://login.tailscale.com/a/…`). */
  auth_url?: string;
  /** A sign-in or sign-out started by Orbo is still running. */
  pending?: 'login' | 'logout';
  /** The last sign-in failed (its last output line), while still signed out. */
  error?: string;
  version?: string;
  /** Tailnet name (usually the account's e-mail or organisation). */
  tailnet?: string;
  hostname?: string;
  dns_name?: string;
  /** The router's Tailscale addresses (100.x.y.z, fd7a:…). */
  ips: string[];
  online: boolean;
  /** Unix seconds when the device key expires. */
  key_expiry?: number;
  /** Online first, then by name; at most 100. */
  peers: TailscalePeer[];
  /** Tailscale's warnings, as it words them (at most 10). */
  health: string[];
  /** null while tailscaled does not answer. */
  options: TailscaleOptions | null;
  /** Whether the admin console approved what the router advertises. */
  approved: { exit_node: boolean; lan_routes: boolean };
  /** IPv4 networks of the `lan` firewall zone, which `lan_routes` advertises. */
  lan_subnets: string[];
  /**
   * The firewall zone for tailscale0 (committed + staged): `orbo` (Orbo's `tailscale` zone),
   * `custom` (one set up by hand: Orbo leaves it alone), `none`.
   */
  firewall: 'orbo' | 'custom' | 'none';
}

/* ── notifications (#253): ntfy, Telegram and e-mail (orbo.notify) ───────── */

export type NotifyEvent =
  | 'device-new'
  | 'internet'
  | 'failover'
  | 'storage'
  | 'temperature'
  | 'update'
  | 'rollback'
  | 'allowance'
  | 'cable'
  | 'speed'; // data allowance (#363), cable health (#393), scheduled speed tests (#397)
export type NotifyChannelId = 'ntfy' | 'telegram' | 'email';
export type NotifyLang = 'en' | 'fr';
export type NotifySecurity = 'starttls' | 'tls' | 'none';
export type NotifyDay = 'mon' | 'tue' | 'wed' | 'thu' | 'fri' | 'sat' | 'sun';
/** Weekly summary (#398): local day and time (`HH:MM`). */
export interface NotifyWeekly {
  enabled: boolean;
  day: NotifyDay;
  time: string;
}
/** The summary exactly as it is sent (plain text). */
export interface NotifyWeeklyMessage {
  title: string;
  body: string;
}
/** Why the last send through a channel failed (`ok` when it worked). */
export type NotifyOutcome =
  'ok' | 'auth' | 'not-found' | 'rate-limited' | 'network' | 'tls' | 'rejected' | 'missing';

/** `ready`: every value needed to send is saved (on or off). Secrets are never sent back: only `*_set`. */
export interface NotifyNtfy {
  enabled: boolean;
  server: string;
  topic_set: boolean;
  token_set: boolean;
  ready: boolean;
}
export interface NotifyTelegram {
  enabled: boolean;
  chat_id: string;
  token_set: boolean;
  ready: boolean;
}
export interface NotifyEmail {
  enabled: boolean;
  host: string;
  port: number;
  security: NotifySecurity;
  user: string;
  from: string;
  /** Comma-separated addresses (at most 5). */
  to: string;
  password_set: boolean;
  ready: boolean;
  /** msmtp (optional feature `email`) is installed. */
  installed: boolean;
}

export interface NotifySettings {
  enabled: boolean;
  /** Language of the messages (the router writes them). */
  lang: NotifyLang;
  events: Record<NotifyEvent, boolean>;
  /** Local time `HH:MM`; a window whose end is not after its start crosses midnight. */
  quiet: { enabled: boolean; start: string; end: string };
  /** Messages per hour (1–60); more are grouped into the next one. */
  rate_limit: number;
  /** Flash use (percent, 50–99) that counts as almost full. */
  storage_pct: number;
  weekly: NotifyWeekly;
  channels: { ntfy: NotifyNtfy; telegram: NotifyTelegram; email: NotifyEmail };
  /** Notifications waiting (quiet hours, rate limit, a failed send). */
  queued: number;
  /** The last send (or test): when, and per channel what happened. */
  last?: {
    at: number;
    ok?: boolean;
    test?: boolean;
    channels: Partial<Record<NotifyChannelId, NotifyOutcome>>;
  };
}

/** `orbo.notify set`: every key optional. A secret left out keeps its saved value; `""` removes it. */
export interface NotifyChanges {
  enabled?: boolean;
  lang?: NotifyLang;
  events?: Partial<Record<NotifyEvent, boolean>>;
  quiet?: Partial<NotifySettings['quiet']>;
  rate_limit?: number;
  storage_pct?: number;
  weekly?: Partial<NotifyWeekly>;
  channels?: {
    ntfy?: Partial<{ enabled: boolean; server: string; topic: string; token: string }>;
    telegram?: Partial<{ enabled: boolean; token: string; chat_id: string }>;
    email?: Partial<{
      enabled: boolean;
      host: string;
      port: number;
      security: NotifySecurity;
      user: string;
      password: string;
      from: string;
      to: string;
    }>;
  };
}

/* ── backups (#255): orbo.backup, automatic configuration backups with history ── */

export type BackupSchedule = 'off' | 'daily' | 'weekly';
export type BackupRemoteType = 'none' | 'webdav' | 'smb' | 'sftp';
/** scheduled: by cron; manual: "Back up now"; apply: /etc/config just before a safe apply. */
export type BackupReason = 'scheduled' | 'manual' | 'apply';
export type BackupWhere = 'flash' | 'usb';

export interface BackupRemote {
  type: BackupRemoteType;
  /** WebDAV folder `http(s)://…`, SMB `//host/share[/folder]`, SFTP `sftp://[user@]host[:port][/folder]`. */
  url: string;
  user: string;
  /** Copies kept on the server (Orbo deletes its own older ones). */
  keep: number;
  /** Encrypt with the passphrase (ccrypt, feature `backup-crypt`). */
  encrypt: boolean;
}

export interface BackupSettings {
  schedule: BackupSchedule;
  /** For `weekly`. */
  day: Exclude<RebootDay, 'daily'>;
  /** `HH:MM`, router time. */
  time: string;
  /** A copy of /etc/config before each safe apply. */
  before_apply: boolean;
  /** Keep the history on a USB drive when one is mounted. */
  usb: boolean;
  /** Flash cap, KiB (64–1024). */
  local_max: number;
  remote: BackupRemote;
}

/** `configure` arguments: an empty or missing password or passphrase keeps the saved one. */
export interface BackupSettingsInput extends Omit<BackupSettings, 'remote'> {
  remote: BackupRemote & { password?: string; passphrase?: string; clear_password?: boolean };
}

export interface BackupEntry {
  /** `YYYYMMDD-HHMMSS` (router time). */
  id: string;
  /** Unix seconds. */
  time: number;
  reason: BackupReason;
  /** apply: the change set's labels ("Wi-Fi, DNS"). */
  label?: string;
  size: number;
  /** A whole `sysupgrade -b` archive; otherwise /etc/config only. */
  full: boolean;
  where: BackupWhere;
  /** Config files in it. */
  configs: number;
}

export interface BackupSpace {
  used: number;
  max: number;
  /** Free space on the device; null when unknown. */
  free: number | null;
}

export interface BackupStatus {
  settings: BackupSettings & { remote: BackupRemote & { password_set: boolean; passphrase_set: boolean } };
  /** Where the next copy goes. */
  where: BackupWhere;
  flash: BackupSpace;
  usb: (BackupSpace & { mount: string }) | null;
  /** Optional tools installed: ccrypt (encryption), mount.cifs (SMB), OpenSSH sftp. */
  tools: { ccrypt: boolean; cifs: boolean; sftp: boolean };
  /** SFTP: the router's public key, to add to the server's authorized_keys. */
  sftp_key: string | null;
  /** The last scheduled or manual run. */
  last: { time: number; reason: BackupReason; ok: boolean; error?: string; skipped?: string } | null;
  /** The last remote copy (`running` while one is being sent). */
  remote_last: {
    time?: number;
    ok?: boolean;
    type?: BackupRemoteType;
    name?: string;
    error?: string;
    running?: boolean;
  } | null;
  /** Unix seconds of the next scheduled copy; null when off. */
  next: number | null;
  /** Newest first. */
  backups: BackupEntry[];
}

export interface BackupTake {
  entry?: BackupEntry;
  /** Nothing changed since the newest full copy: no new copy. */
  skipped?: 'unchanged';
  status: BackupStatus;
}

export interface BackupChange {
  /** Section name, or `@type[n]` for an anonymous one. */
  section: string;
  type: string;
  change: 'added' | 'removed' | 'changed';
  /** Absent when the whole section was added or removed. */
  option?: string;
  /** Secrets read `(hidden)`. */
  before?: string | string[];
  after?: string | string[];
}

export interface BackupCompare {
  id: string;
  /** Another id, or `current`. */
  against: string;
  configs: { config: string; change: 'added' | 'removed' | 'changed'; changes: BackupChange[] }[];
  truncated: boolean;
}

/* ── firmware (#252): online upgrade keeping the installed packages (orbo.firmware) ── */

export type FirmwareState =
  | 'idle'
  | 'checking'
  | 'checked'
  | 'building'
  | 'downloading'
  | 'verifying'
  | 'ready'
  | 'failed'
  | 'cancelled';

export type FirmwareErrorCode =
  | 'unreachable'
  | 'no-tls'
  | 'server'
  | 'not-found'
  | 'no-board'
  | 'no-version'
  | 'no-profile'
  | 'no-image'
  | 'no-ram'
  | 'too-many'
  | 'no-defaults'
  | 'no-feed'
  | 'build-failed'
  | 'timeout'
  | 'sha256'
  | 'interrupted'
  | 'internal';

export interface FirmwarePlan {
  /** The version the image is built for. */
  version: string;
  /** Versions `build` accepts (a snapshot only its own build line). */
  versions: string[];
  /** The target's `version_code` (e.g. `r38717-22c74e201c`). */
  revision: string | null;
  current: { version: string | null; revision: string | null };
  /** Same revision as now: a build still moves the installed packages into the image. */
  up_to_date: boolean;
  target: string;
  /** ImageBuilder profile. */
  profile: string;
  /** Image file name. */
  image: string;
  /** Size of the stock sysupgrade image, bytes (the built one is a little larger). */
  estimate: number;
  ram_max: number;
  /** Every package the request lists (absolute). */
  packages: string[];
  /** Those not in the target's defaults: what was installed on top. */
  added: string[];
  /** Installed but not available for the target: left out. */
  missing: string[];
  renamed: { from: string; to: string | null }[];
  /** Orbo feed packages reinstalled at first boot (the server cannot build them). */
  reinstall: string[];
  /** The server runs first-boot scripts (needed when `reinstall` is not empty). */
  reinstall_auto: boolean;
  server: string;
}

export interface FirmwareImage {
  name: string;
  size: number;
  sha256: string;
  version: string;
  revision: string | null;
  hash: string | null;
  /** `sysupgrade -T`, once verified. */
  check?: FirmwareCheck;
  /** Requested packages the build manifest lacks. */
  absent?: string[];
}

export interface FirmwareStatus {
  state: FirmwareState;
  current: { version: string | null; revision: string | null; target: string | null; board: string | null };
  /** Largest image RAM can hold now, bytes. */
  ram_max: number;
  action?: 'check' | 'build';
  plan?: FirmwarePlan;
  build?: { status: 'requested' | 'queued' | 'building'; hash?: string; queue?: number; step?: string };
  progress?: { received: number; total: number };
  image?: FirmwareImage;
  error?: { code: FirmwareErrorCode; message: string; params?: Record<string, unknown> };
  started?: number;
  finished?: number;
}

/* mesh (#250) */
/**
 * What the installed wpad can do (`orbo.mesh status`). The stock `wpad-basic-mbedtls` has 802.11r and
 * 802.11k; 802.11v (BSS transition) and 802.11s mesh with SAE need the full or the mesh variant.
 */
export interface WpadFeatures {
  /** 802.11r fast transition (`hostapd -v11r`). */
  ft: boolean;
  /** 802.11k neighbour reports. */
  rrm: boolean;
  /** 802.11v BSS transition management. */
  wnm: boolean;
  /** 802.11s mesh with SAE (`wpa_supplicant -vmesh`). */
  mesh: boolean;
  /** The installed package, e.g. `wpad-basic-mbedtls`. */
  package?: string;
  variant?: 'basic' | 'mini' | 'mesh' | 'full';
}

/** A radio and what its driver says about 802.11s (absent: it could not tell). */
export interface MeshRadio {
  radio: string;
  band?: WifiBand;
  /** The driver can run a mesh point (`iw phy` "Supported interface modes"). */
  mesh?: boolean;
  /** …and a mesh point next to access points on the same radio (interface combinations). */
  mesh_ap?: boolean;
}

export interface MeshStatus {
  wpad: WpadFeatures;
  radios: MeshRadio[];
  /** The wpad Orbo installs for mesh: `wpad-mesh-mbedtls`. */
  package: string;
  /**
   * `main`: hosts the backhaul for satellites; `satellite`: one of another router; `ap` (#345): an access
   * point behind any router (set up in the wizard, ended by `setSatellite(false)`); `off`.
   */
  role: 'main' | 'satellite' | 'ap' | 'switch' | 'off';
  /** role `main`: the backhaul (an 802.11s mesh point bridged into the LAN). */
  host?: MeshHost;
  /** role `satellite`. */
  satellite?: { backhaul: MeshBackhaul; main?: string; ssid?: string; radio?: string };
  /** With a Wi-Fi backhaul configured: the mesh peers seen now (empty while the link is down). */
  peers?: MeshPeer[];
  /**
   * Roles `satellite` and `ap` (#345): the LAN address the upstream router leased (`network.satellite`)
   * and its gateway; empty while there is no lease.
   */
  upstream?: { address?: string; gateway?: string };
  /** Role `main` (#367): the `vxlan` package is installed, which Guest and Smart home over the mesh link need. */
  vxlan?: boolean;
  /** Role `main` (#367): the side networks (`guest`, `iot`) the mesh link can carry. */
  side_nets?: string[];
  /** The side networks the mesh link carries (#367), and whether their VXLAN is up. Absent when off. */
  side?: { network: string; up: boolean }[];
}

/**
 * A node at the other end of the backhaul (`iw dev <mesh> station dump`, `mpath dump`): a satellite on
 * the main router, the main router (and other satellites) on a satellite. Wired satellites are not peers.
 */
export interface MeshPeer {
  /** Its mesh interface MAC. */
  mac: string;
  /** dBm. */
  signal?: number;
  /** Mbit/s of the last frames each way. */
  rx_rate?: number;
  tx_rate?: number;
  /** Mbit/s the driver expects (802.11s airtime metric input). */
  expected?: number;
  /** Peer link state, `ESTAB` when up. */
  plink?: string;
  /** ms since its last frame. */
  inactive?: number;
  /** Seconds since the link came up. */
  connected?: number;
  /** 1: a direct link; more: reached through `via`. */
  hops: number;
  via?: string;
  metric?: number;
}

export type MeshBackhaul = 'wireless' | 'wired';

export interface MeshHost {
  radio: string;
  band: WifiBand;
  /** The fixed channel and width the satellites use too. */
  channel: number;
  width: number;
  mesh_id: string;
  /** What a satellite needs (`ORBO1-…`): the mesh id and key, channel, the Home Wi-Fi. Absent without a Home Wi-Fi password. */
  code?: string;
}

/** What the setup wizard and `setSatellite` take. */
export interface MeshSatellitePlan {
  /** The main router's pairing code (`MeshHost.code`). */
  code: string;
  backhaul: MeshBackhaul;
}

/** `setSatellite`'s reply: where Orbo will be (as `BridgeChange`). */
export interface SatelliteChange {
  status: ApplyStatus;
  hostname: string;
  port: number;
  /** On: Orbo's fallback address on the LAN ports; off: the router's LAN address again. */
  fallback: string;
  /** On: the main router's name, from the code. */
  main?: string;
}
/* /mesh (#250) */

/* wi-fi sync (#354) */
/** An access point that follows this router's Wi-Fi settings (`orbo.wifisync`). Its key is never returned. */
export interface WifiSyncPeer {
  id: string;
  name: string;
  /** Unix seconds. */
  added: number;
  /** Last heard, unix seconds (absent: not since this router started). */
  seen?: number;
  /**
   * `never`: nothing heard yet; `away`: silent for 3 minutes; `pending`: has not applied the current settings
   * yet; `failed`: they did not hold there, it went back to its earlier ones.
   */
  state: 'never' | 'away' | 'pending' | 'failed' | 'ok';
}

/** The main router this access point follows. */
export interface WifiSyncLink {
  address: string;
  /** The main router's name, from the code. */
  main?: string;
  /** `busy`: a change waits for Keep on this access point; `offline`: no valid answer (`error` says why). */
  state: 'pending' | 'ok' | 'failed' | 'busy' | 'offline';
  /** Unix seconds: up to date at, last answer at. */
  synced?: number;
  checked?: number;
  error?: 'unreachable' | 'refused' | 'bad-reply';
}

export interface WifiSyncStatus {
  /** `follower`: this router is a satellite or an access point. */
  role: 'main' | 'follower';
  link?: WifiSyncLink;
  peers?: WifiSyncPeer[];
  /** Networks (`lan`, `guest`, `iot`) whose security type or password cannot be sent. */
  unsupported?: string[];
  /** There is a Home Wi-Fi to follow. */
  ready?: boolean;
}
/* /wi-fi sync (#354) */

/* access point updates (#394) */
/** An access point that follows this router, and its Orbo (`orbo.wifisync updates`). */
export interface ApUpdatePeer {
  id: string;
  name: string;
  /** Its Orbo, `1.8.0-r1`; absent until it said so. */
  version?: string;
  /** Older than this router's. */
  behind?: boolean;
  /**
   * `on`: this router may start its update; `off`: its own switch is off; `old`: its Orbo is too old for this,
   * update it by hand once; `unknown`: no news yet.
   */
  updates: 'on' | 'off' | 'old' | 'unknown';
  /** Silent for 3 minutes. */
  away: boolean;
}

export interface ApUpdateItem {
  id: string;
  name: string;
  state: 'waiting' | 'sent' | 'running' | 'done' | 'failed' | 'skipped';
  error?: 'no-answer' | 'timeout' | 'version' | 'off' | 'feed' | 'lists' | 'refused' | 'install' | 'removed';
  version?: string;
}

export interface ApUpdates {
  role: 'main' | 'follower';
  /** This router's own Orbo; null when apk did not install it. */
  version: string | null;
  peers?: ApUpdatePeer[];
  /** The updates started last. `stopped`: one failed, the rest was left alone; `cancelled`: by the user. */
  queue?: {
    /** Unix seconds. */
    at: number;
    state: 'running' | 'stopping' | 'cancelled' | 'done' | 'stopped';
    items: ApUpdateItem[];
  };
  /** Access point: the main router it follows, and whether that one may update it. */
  link?: { main: string; allowed: boolean };
}
/* /access point updates (#394) */

/* channel plan (#356) */
/** What is suggested for a radio: `channel` and `width` come together. Absent: keep. */
export interface WifiPlanChange {
  channel?: number;
  /** MHz. */
  width?: number;
  /** dBm. */
  power?: number;
}

export interface WifiPlanRadio {
  /** UCI section on its router. */
  radio: string;
  band: WifiBand;
  channel: number;
  width: number;
  power?: number;
  /** Your other routers in the same air now, by name. */
  with?: string[];
  to?: WifiPlanChange;
  /** The suggested channel needs a radar check (DFS). */
  dfs?: true;
  /**
   * Why the channel is left alone: `mesh` / `uplink` (it carries a link), `no-list` (the driver lists no
   * channel), `no-scan` (on a radar channel, it never looked around).
   */
  pinned?: 'mesh' | 'uplink' | 'no-list' | 'no-scan';
}

export interface WifiPlanRouter {
  /** The access point's id (WifiSyncPeer); absent: this router. */
  id?: string;
  name: string;
  /** `waiting`: still looking around; `silent`: no answer (off, or an earlier Orbo), so not in the plan. */
  state: 'ok' | 'waiting' | 'silent';
  radios: WifiPlanRadio[];
  /** What was last sent to it: `failed` was undone, `refused` was not possible there. */
  order?: 'sent' | 'ok' | 'failed' | 'refused';
}

/** Channels, widths and power for this router and the access points that follow it (`orbo.wifisync plan`). */
export interface WifiPlan {
  /** Unix seconds. Absent, with no routers: nobody asked in the last hour. */
  looked?: number;
  /** Suggestions come once every access point has answered (150 s at most). */
  waiting: boolean;
  routers: WifiPlanRouter[];
}
/* /channel plan (#356) */

/* guest access (#359) */
/** `password`: a new guest password at the end; `off`: that, and the guest Wi-Fi goes off. */
export type GuestPassEnd = 'password' | 'off';

/** `hours` (1–168) or `weekend` (until midnight after Sunday). */
export interface GuestPassInput {
  hours?: number;
  weekend?: boolean;
  end: GuestPassEnd;
}

/** Guest Wi-Fi access that ends by itself (`orbo.guestpass`). Its password is in the Wi-Fi settings only. */
export interface GuestPassStatus {
  /** A guest access can be made; else `reason`. */
  ready: boolean;
  reason?: 'no-guest' | 'unsupported' | 'follower';
  /** The router's clock was set by NTP since it started (the weekend needs it). */
  clock: boolean;
  pass?: {
    /** `ending`: over, being removed. */
    state: 'active' | 'ending';
    ssid: string;
    /** Its first access point (`wireless` section). */
    section: string;
    end: GuestPassEnd;
    /** Seconds. */
    left: number;
    /** Why an ending one is still there: a change waits for Keep, Wi-Fi changes are staged, it was undone. */
    wait?: 'busy' | 'staged' | 'failed';
  };
}
/* /guest access (#359) */

/* wi-fi passwords (#392) */
/** Network a Wi-Fi password leads to. */
export type WifiPassTarget = 'lan' | 'guest' | 'iot';

/** Why a password cannot lead there: no such network, a radio whose driver cannot, not known while it is off. */
export type WifiPassReach = 'ok' | 'no-network' | 'radio' | 'off';

export interface WifiPassNetwork {
  /** Its first access point (`wireless` section). */
  section: string;
  ssid: string;
  network: WifiPassTarget;
  /** Why passwords cannot be added: no password at all, a setup Orbo does not change, 6 GHz (WPA3) only. */
  reason?: 'open' | 'unsupported' | '6g';
  /** Absent with a `reason`. */
  targets?: Record<WifiPassTarget, WifiPassReach>;
  /** Already WPA2: a first password changes nothing for its devices. */
  wpa2: boolean;
  /** 802.11r is on: a password that leads elsewhere turns it off. */
  roaming: boolean;
  /** On 6 GHz too, where only the network's own password works. */
  six: boolean;
  passwords: number;
  /** One of them leads to another network. */
  away: boolean;
}

export interface WifiPassEntry {
  id: string;
  name: string;
  ssid: string;
  /** Absent when `lost`. */
  section?: string;
  to: WifiPassTarget;
  /** Unix seconds. */
  added: number;
  /**
   * Why it does not work: `lost` (the router no longer has it), `security` (not WPA2 any more), `roaming` (802.11r
   * was turned on), `network` (what it leads to is gone), `off` (the Wi-Fi is off).
   */
  state: 'ok' | 'lost' | 'security' | 'roaming' | 'network' | 'off';
}

/** Several passwords on one Wi-Fi name (`orbo.wifipass`), never the passwords themselves. */
export interface WifiPassStatus {
  /** Passwords can be added here; else `reason`. */
  ready: boolean;
  reason?: 'follower';
  max: number;
  networks: WifiPassNetwork[];
  passwords: WifiPassEntry[];
}

export interface WifiPassInput {
  /** An access point of the network. */
  section: string;
  name: string;
  to: WifiPassTarget;
  /** 8–63 printable ASCII characters without a space; absent: the router makes one. */
  key?: string;
}

export interface WifiPassSecret {
  id: string;
  ssid: string;
  password: string;
}
/* /wi-fi passwords (#392) */

/* wi-fi schedules (#360) */
/** A network with a schedule (`orbo.wifischedule`). Times are Unix seconds. */
export interface WifiScheduleState {
  ssid: string;
  network: string;
  /** Its access point sections. */
  ifaces: string[];
  /** One of them links other routers (WDS): never turned off. */
  backhaul: boolean;
  /** A temporary guest access (#359) keeps it on. */
  pass: boolean;
  /** Turned off by the schedule now. */
  off: boolean;
  /** Now is an off time, whether the network follows it or not. */
  active: boolean;
  /** End of the current off time (absent: none, or it never ends). */
  end?: number;
  /** Start of the next one. */
  next?: number;
  /** "On until tomorrow" would keep it on until then. Absent: no off time within a day, or already set. */
  skip?: number;
  /** Kept on until then. */
  skipped?: number;
  /** An `override` is being applied. */
  busy: boolean;
}

export interface WifiScheduleStatus {
  now: number;
  /** The router's time zone name, e.g. "Europe/Paris". */
  zonename?: string;
  /** The clock was set by NTP since the router started. Until then nothing is turned off. */
  clock: boolean;
  /** An access point or a satellite: the main router's schedules count, not its own. */
  follower: boolean;
  /** The last change did not hold and was undone; tried again after 10 minutes. */
  failed?: boolean;
  networks: WifiScheduleState[];
}
/* /wi-fi schedules (#360) */

/* lights (#400) */
/** `schedule`: off from `start` to `stop` every day. */
export type LedsMode = 'on' | 'off' | 'schedule';

export interface LedsInput {
  mode: LedsMode;
  /** HH:MM, router time; a stop before the start is the next day. Used with `schedule`. */
  start: string;
  stop: string;
}

export interface LedsStatus extends LedsInput {
  /** LEDs the router lets Orbo drive. 0: nothing to show. */
  count: number;
  /** The clock was set by NTP since the start. Until then a schedule does nothing. */
  clock: boolean;
  /** They should be off now. */
  due: boolean;
  /** They were turned off. */
  dark: boolean;
  /** Those that still say they are lit while `dark`: the hardware or another program drives them. */
  lit: string[];
  /** Seconds of blinking left. */
  blink: number;
  /** OpenWrt's own setting (`system.leds_off`) keeps them off. */
  system_off: boolean;
}
/* /lights (#400) */

/* PoE (#402) */
/**
 * `searching`: no device that takes power; `requesting`: one asks and gets none (budget used up);
 * `unknown`: the power controller has not answered.
 */
export type PoeState = 'off' | 'searching' | 'requesting' | 'on' | 'fault' | 'unknown';

export interface PoePort {
  /** May give power, with what is staged. */
  enabled: boolean;
  /** What the port does now. */
  state: PoeState;
  watts?: number;
  /** Its power is cut for a few seconds (`restart`). */
  restarting?: boolean;
}

export interface PoeStatus {
  /** false: no PoE hardware that OpenWrt drives, nothing to show. */
  available: boolean;
  /** Watts all ports take together; missing until the controller answered. */
  used?: number;
  /** Watts the power supply can give; missing when OpenWrt does not know it. */
  budget?: number;
  /** By device name; only the ports with PoE. */
  ports?: Record<string, PoePort>;
}
/* /PoE (#402) */

/* ── accounts (#257) ─────────────────────────────────────────────────── */

/**
 * rpcd's grants for a session (`session access` without an object): ACL group → `read`/`write`,
 * ubus object → methods, UCI config → `read`/`write`. Names may be fnmatch patterns (`*`).
 */
export interface SessionAcl {
  'access-group'?: Record<string, string[]>;
  ubus?: Record<string, string[]>;
  uci?: Record<string, string[]>;
}

/** admin: read and write everything (root's lists); readonly: read everything; custom: made by hand. */
/** family (#263): pause / resume parental groups only (the `orbo-family` ACL group). */
export type AccountRole = 'admin' | 'readonly' | 'family' | 'custom';

/** An rpcd `login` section of /etc/config/rpcd: one sign-in for Orbo and LuCI alike. */
export interface Account {
  username: string;
  role: AccountRole;
  /** root's own section: never changed here (its password is `admin.setPassword`). */
  root: boolean;
  /** How the password is kept: `shadow` (`$p$user`, /etc/shadow), `hash` (crypt), `none` (anyone signs in). */
  password: 'shadow' | 'hash' | 'none';
  /** rpcd's ACL group patterns, as in the file. */
  read: string[];
  write: string[];
  /** two-step sign-in (#395): Orbo asks this account for a code after the password. */
  twostep?: boolean;
}

/* ── two-step sign-in (#395) ─────────────────────────────────────────── */

/** `orbo.twostep challenge`: what this session still has to pass. */
export interface TwoStepChallenge {
  username: string;
  required: boolean;
  /** A time server set the router's clock since it started (codes depend on the time). */
  clock: boolean;
  /** Seconds before the next app code is looked at, after several wrong ones. */
  wait: number;
}

/** Two-step sign-in of the account that is signed in. */
export interface TwoStepStatus {
  username: string;
  on: boolean;
  /** Unix time; 0 when off. */
  since: number;
  /** Unused recovery codes. */
  codes_left: number;
  clock: boolean;
  /** false: the account's rights were edited by hand in a way two-step sign-in cannot work with. */
  available: boolean;
}

/** Recovery codes, shown once: the router keeps only their hashes. */
export interface TwoStepCodes {
  codes: string[];
  status: TwoStepStatus;
}

/* ── home assistant (#258) ───────────────────────────────────────────── */

/** Home Assistant over MQTT discovery (`orbo.homeassistant`). The password is never returned. */
export interface HomeAssistantSettings {
  enabled: boolean;
  /** Broker host name or address; empty until set. */
  host: string;
  port: number;
  username: string;
  tls: boolean;
  /** TLS without checking the broker's host name (a certificate for an IP address, for example). */
  tls_insecure: boolean;
  /** Home Assistant's discovery prefix (`homeassistant`). */
  prefix: string;
  /** Seconds between two state messages (30 or 60). */
  interval: 30 | 60;
  /** Which devices get a presence tracker: named in Orbo or with a fixed IP, every device, none. */
  trackers: 'named' | 'all' | 'none';
  /** Switches and the restart button: Home Assistant may change things (through safe apply). */
  commands: boolean;
  /** `orbo_<LAN MAC>`, set at the first save. */
  node_id: string;
}

export type HomeAssistantError =
  'not-installed' | 'needs-ssl' | 'auth' | 'tls' | 'dns' | 'refused' | 'unreachable' | 'timeout' | 'unknown';

export interface HomeAssistantStatus {
  settings: HomeAssistantSettings;
  /** A password is stored (root-only file on the router). */
  password_set: boolean;
  /** A custom CA certificate is stored. */
  ca_set: boolean;
  /** Installed MQTT client: `nossl` (no TLS) or `ssl`; null when none. */
  client: 'nossl' | 'ssl' | null;
  /** The commands listener is connected (procd instance running). */
  listening: boolean;
  topics?: {
    discovery: string;
    status: string;
    state: string;
    commands: string;
    test: string;
    birth: string;
  };
  /** Last publish (Unix seconds). */
  last?: { at: number; ok: boolean; published?: number; error?: HomeAssistantError; message?: string };
}

/** `configure` input: absent fields keep their value; `password: ""` and `ca: ""` remove them. */
export type HomeAssistantInput = Partial<Omit<HomeAssistantSettings, 'node_id'>> & {
  password?: string;
  /** PEM certificate of the CA that signed the broker's certificate. */
  ca?: string;
  /** With `enabled: false`: also remove the device from Home Assistant. */
  forget?: boolean;
};

export interface HomeAssistantTest {
  ok: boolean;
  error?: HomeAssistantError;
  /** mosquitto_pub's own message. */
  message?: string;
}

/* ── Wi-Fi quality per device (#355) ─────────────────────────────────── */

/** An access point of this router, or of an Orbo access point that follows it (`ap`: its name, #354). */
export interface WifiLink {
  band: WifiBand;
  ssid: string;
  ap?: string;
}

/**
 * `restless`: moved at least 6 times in the last hour; `far`: weak for a quarter of an hour on an access point
 * while another one served it at least 10 dB better within the day; `weak`: under -70 dBm at least half of the time;
 * `spotty`: at least a fifth of the time; `fair`: between -70 and -60 dBm (median); `good`; null: too early.
 */
export type WifiVerdict = 'good' | 'fair' | 'spotty' | 'weak' | 'far' | 'restless' | null;

/** A device on the Wi-Fi of this router and its access points in the last 24 hours (`orbo.wifi quality`). */
export interface WifiDevice {
  mac: string;
  /** Last sample, unix seconds. */
  seen: number;
  link: WifiLink;
  /** dBm: the last five minutes, and the median of the day. */
  signal: number;
  median: number;
  moves: number;
  verdict: WifiVerdict;
}

export interface WifiDeviceHistory extends WifiDevice {
  /** One per `step` seconds the device was there: dBm, Mbit/s as the router receives and sends. */
  points: { t: number; band?: WifiBand; ap?: string; signal: number; rx: number; tx: number }[];
  history: { t: number; from: WifiLink; to: WifiLink }[];
}

export interface WifiQuality {
  now: number;
  step: number;
  devices: WifiDevice[];
}

export interface WifiQualityOf {
  now: number;
  step: number;
  /** null: not seen on this Wi-Fi in the last 24 hours. */
  device: WifiDeviceHistory | null;
}

/* ── device approval (#358) ─────────────────────────────────────────── */

/** `orbo.approval status`. */
export interface ApprovalStatus {
  /** false: this router does not route the home's traffic (`mode`). */
  supported: boolean;
  /** `ap`: access point or satellite; `bridge`: relayed Wi-Fi uplink. */
  mode?: 'ap' | 'bridge';
  /** The committed setting. */
  enabled: boolean;
  /** Devices that are not approved are being kept off the Internet now. */
  active: boolean;
  /**
   * On but not enforced (nobody is blocked): the list is missing or damaged (`list`), it could not be saved
   * (`write`), nft refused the rules (`nft`, see `error`), no home network is up yet (`networks`), or `mode`.
   */
  reason?: 'list' | 'write' | 'nft' | 'networks' | 'ap' | 'bridge';
  error?: string;
  /** Number of approved devices while enforced. */
  approved: number;
  /** Home networks it applies to. */
  networks: string[];
}

/* ── guided connection check (#357) ──────────────────────────────────── */

export type CheckStepId = 'link' | 'address' | 'gateway' | 'internet' | 'dns' | 'web';

export interface CheckStep {
  id: CheckStepId;
  /** `warn`: no answer, but what comes after works. */
  status: 'ok' | 'warn' | 'fail' | 'skip';
  address?: string;
  ms?: number;
  /** dns: a public resolver answers although the router's own DNS does not. */
  direct?: boolean;
  /** web: a page came instead of the empty answer: a sign-in page. */
  portal?: boolean;
}

export type CheckVerdict =
  | 'none'
  | 'cable'
  | 'wifi'
  | 'pppoe'
  | 'address'
  | 'gateway'
  | 'internet'
  | 'dns-router'
  | 'dns'
  | 'portal'
  | 'web'
  | 'backup'
  | 'ok';

export type CheckTool = 'ping' | 'trace' | 'dns';

/** The last connection check, or the one running, and the last tool's output (`orbo.check`). */
export interface CheckStatus {
  running: boolean;
  started?: number;
  finished?: number;
  line?: {
    interface: UplinkId | 'satellite';
    name?: string;
    up: boolean;
    proto?: string;
    device?: string;
    address?: string;
    gateway?: string;
    ipv6?: boolean;
  };
  steps: CheckStep[];
  verdict?: CheckVerdict;
  /** Dual WAN: the other lines that are down. */
  down?: string[];
  /** The site asked for (DNS, web page). */
  host?: string;
  tool?: { kind: CheckTool; host: string; started: number; running: boolean; output: string };
}

/* ── data allowance (#363) ───────────────────────────────────────────── */

/**
 * The cut-off of an uplink: `open` (nothing cut), `cutting` (100 % reached, cut within a minute or two),
 * `cut`, `lifted` (over 100 % or not, let through until the reset).
 */
export type AllowanceState = 'open' | 'cutting' | 'cut' | 'lifted';

/** The monthly data allowance of one uplink (`orbo.allowance`). Only `interface` and `enabled` when it has none. */
export interface UplinkAllowance {
  interface: UplinkId;
  enabled: boolean;
  /** Bytes a month, download and upload together. */
  limit?: number;
  /** 1–31; the last day in a shorter month. */
  reset_day?: number;
  /** Cut the uplink at 100 % until the reset. */
  cutoff?: boolean;
  /** Bytes since `start`. */
  used?: number;
  /** This period, Unix seconds (local midnights on the router); `end` is the next reset. */
  start?: number;
  end?: number;
  state?: AllowanceState;
}

export interface AllowanceStatus {
  now: number;
  /** False until a time server set the router's clock after a restart: no alert, cut or reset before. */
  clock: boolean;
  uplinks: UplinkAllowance[];
}

export interface AllowanceInput {
  uplink: UplinkId;
  enabled: boolean;
  /** 1 MB = 1 000 000 bytes. */
  limit_mb?: number;
  reset_day?: number;
  cutoff?: boolean;
  /** With `correct`: the usage so far, as the operator counts it. */
  correct?: boolean;
  used_mb?: number;
}

/* ── cable health (#393) ─────────────────────────────────────────────── */

/** What the once-a-minute check knows about one port (`orbo.ports health`). */
export interface PortHealth {
  /** Same as `PortInfo.device`. */
  device: string;
  /** Speed the port usually links at, in Mbit/s; null until it was learned (10 minutes with a link). */
  usual: number | null;
  /** The link is slower than usual, with the same device awake behind it. */
  slow?: { speed: number; usual: number };
  /** Damaged packets keep coming in: how many in the last hour. */
  errors?: number;
  /** The bridge has STP on (never by Orbo) and holds this port back: a second path leads there. */
  paused?: boolean;
}

export interface CableHealth {
  /** False until the first check after a restart. */
  checked: boolean;
  ports: PortHealth[];
  /** The router's own traffic comes back on these ports. */
  loop: { devices: string[] } | null;
}

/* ── change history (#399): changes kept through safe apply, with undo (orbo.history) ── */

/** orbo: applied by an account; automatic: by a script of Orbo's; outside: LuCI, the command line, a package… */
export type HistorySource = 'orbo' | 'automatic' | 'outside';

/** Why an entry cannot be undone (docs/api.md). */
export type UndoReason = 'undone' | 'changed' | 'hidden' | 'gone' | 'order' | 'too-large' | 'outside';

export interface HistoryChange {
  config: string;
  /** `moved`: the order of the config's sections changed (no `section`). */
  change: 'added' | 'removed' | 'changed' | 'moved';
  section?: string;
  type?: string;
  anonymous?: boolean;
  /** What an anonymous section is known by (its name or MAC address). */
  name?: string;
  /** The label it was staged with. */
  label?: string;
  /** Absent when the whole section was added or removed: see `values`. */
  option?: string;
  /** Values that may be secret read `(hidden)`. */
  before?: UciValue;
  after?: UciValue;
  too_long?: boolean;
  values?: Record<string, UciValue>;
}

export interface HistoryEntry {
  /** 0: an outside change noticed just now, not stored yet. */
  id: number;
  /** Unix seconds. */
  time: number;
  source: HistorySource;
  /** Absent when the router does not know. */
  user?: string;
  labels?: string[];
  /** Number of changes; `changes` may hold fewer (`truncated`). */
  count?: number;
  changes?: HistoryChange[];
  truncated?: boolean;
  /** Outside changes: the config files that differ. */
  configs?: string[];
  /** The backup taken just before, while it still exists. */
  backup?: string;
  undo: {
    possible: boolean;
    reason?: UndoReason;
    /** The entry that put it back, or changed the same settings later. */
    by?: number;
  };
}

export interface HistoryPage {
  /** Newest first. */
  entries: HistoryEntry[];
  more: boolean;
}

/* ── public address (#426): what is known about each uplink's address on the Internet (orbo.pubip) ── */

export interface PublicAddress {
  ip: string;
  /** The announced block it is in, `203.0.113.0/24`. */
  prefix?: string;
  asn?: number;
  /** Holder of the AS as registered, `EXAMPLE - Example Telecom`. */
  holder?: string;
  /** Reverse name (PTR). */
  name?: string;
}

export interface PublicAddressResult {
  /** Unix seconds. */
  at: number;
  ipv4?: PublicAddress;
  ipv6?: PublicAddress;
  /** Estimated from the address, or (`registered`) the country its block is registered in. */
  place?: { country: string; city?: string; registered?: boolean };
  /** Device the router's own traffic usually leaves through when it is none of the uplinks (a VPN). */
  via?: string;
  /** Families whose request came out with another address than the line's own: not shown. */
  elsewhere?: ('ipv4' | 'ipv6')[];
  /** Some of the questions got no answer. */
  partial?: boolean;
}

export interface PublicAddressLine {
  interface: UplinkId;
  running: boolean;
  /** Why the last lookup failed: `offline`, `dns`, `no-tls`, `certificate`, `refused`, `unreachable`, `bad-answer`, `other-line`, `internal`. */
  error?: string;
  /** Unix seconds of the last lookup. */
  tried?: number;
  result?: PublicAddressResult;
  /** The line's own addresses changed since `result`. */
  changed?: boolean;
  /** The automatic mode is on and would look now. */
  due: boolean;
}

export interface PublicAddressStatus {
  auto: boolean;
  /** Host name of the service asked. */
  service: string;
  lines: PublicAddressLine[];
}
