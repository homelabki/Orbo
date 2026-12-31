// The Backend interface: everything the UI can ask of a router.
// Implemented by the real JSON-RPC client (src/api/backend.ts) and the mock (src/mock/backend.ts).
// Screens import `backend` from `$api` and never call ubus directly.
//
// Adding a method: extend the interface here, document the wire call in docs/api.md,
// implement it in both backends, and add the ACL entry in router/acl/orbo.json.
import type { Result } from './errors';
import type {
  Account,
  AccountRole, // family (#263)
  HomeAssistantInput, // home assistant (#258)
  HomeAssistantStatus,
  HomeAssistantTest,
  ApplyStatus,
  AssocStation,
  BoardInfo,
  ChangeOp,
  Client,
  ClientDetail,
  DeviceStatus,
  DhcpLease,
  EventFilter,
  EventList,
  EventSummary,
  Feature,
  FeatureId,
  HostHints,
  IwinfoInfo,
  NetworkInterface,
  PackageJob,
  PendingChange,
  PortalAccess,
  PortalCheck,
  PortalWatch, // sign-in check (#291)
  PortInfo,
  PortRoles,
  Session,
  SessionAcl,
  SystemInfo,
  TimeZone,
  TvService, // TV box port (#425)
  UciConfig,
  UciSection,
  WakeResult,
  WanDetect,
  WanOverview,
  WirelessStatus,
  // wifi scan (#45)
  WifiAdvice,
  WifiRadioScan,
  WizardPlan,
  WizardUplink,
  WizardRestore,
  WizardStatus,
  WizardValidation,
  WwanScanResult,
  WwanLink, // wwan band (#286)
  /* router packages (#403) */ WantedPackages,
} from './types';
// traffic (#41)
// connection quality (#254)
import type { ConnectionQuality } from './types';
// live view (#308)
import type { QualityLive } from './types';
import type { TrafficQuery, TrafficSeries, TrafficSettings, TrafficSummary } from './types';
// dns (#56)
import type {
  BlocklistSet,
  DnsFilteringSet,
  DnsInsights,
  DnsLog,
  DnsRange,
  DnsStatus,
  DnsUpstreamSet,
} from './types';
// parental (#58)
import type { ParentalGroupInput, ParentalScheduleInput, ParentalStatus, ParentalTarget } from './types';
// vpn (#54)
import type {
  VpnAccess,
  VpnClientDeviceInput,
  VpnClientImport,
  VpnPeerCreated,
  VpnServerSettings,
  VpnStatus,
} from './types';
// speedtest (#61)
import type { SpeedtestResult, SpeedtestSettings, SpeedtestStatus } from './types';
import type { SpeedSchedule, SpeedScheduleInput } from './types'; // scheduled speed tests (#397)
// upnp (#51)
import type { UpnpStatus } from './types';
// casting and printers (#362)
import type { ReflectorStatus } from './types';
import type { ExposureStatus } from './types'; // what is open (#396)
// apps (#78)
import type { AppsStatus } from './types';
// banip (#364)
import type { BanipStatus } from './types';
// bridge mode (#232)
import type { BridgeChange } from './types';
// storage (#77)
import type { StorageFolders, StorageStatus } from './types';
// install space (#251)
import type { StorageSpace } from './types';
// terminal (#202)
import type { TerminalSession } from './types';
// notifications (#253)
import type { NotifyChanges, NotifyChannelId, NotifySettings, NotifyWeeklyMessage } from './types';
// tailscale (#209)
import type { TailscaleOptions, TailscaleStatus } from './types';
// system (#66)
import type { RebootSchedule, SystemBackup, SystemStatus, SystemUpload, TemperatureSensor } from './types';
// packages (#68)
import type { PackageFilter, PackageList, PackagesStatus } from './types';
// self-update (#225)
import type { OrboSelf } from './types';
// install space (#210)
import type { InstallEstimate, InstallTarget } from './types';
// logs (#62)
import type { LogEntry } from './types';
// settings (#64)
import type { AdminStatus } from './types';
// backups (#255)
import type { BackupCompare, BackupSettingsInput, BackupStatus, BackupTake } from './types';
// firmware (#252)
import type { FirmwareStatus } from './types';
// device approval (#358)
import type { ApprovalStatus } from './types';
// guided connection check (#357)
import type { CheckStatus, CheckTool } from './types';
// Wi-Fi quality per device (#355)
import type { WifiQuality, WifiQualityOf } from './types';
// mesh (#250)
import type { MeshBackhaul, MeshStatus, SatelliteChange } from './types';
// wi-fi sync (#354)
import type { WifiSyncStatus } from './types';
import type { ApUpdates } from './types'; // access point updates (#394)
// channel plan (#356)
import type { WifiPlan, WifiPlanChange } from './types';
// guest access (#359)
import type { GuestPassInput, GuestPassStatus } from './types';
import type { WifiPassInput, WifiPassSecret, WifiPassStatus } from './types'; // wi-fi passwords (#392)
import type { WifiScheduleStatus } from './types'; // wi-fi schedules (#360)
import type { LedsInput, LedsStatus } from './types'; // lights (#400)
import type { PoeStatus } from './types'; // PoE (#402)
import type { PublicAddressStatus } from './types'; // public address (#426)

import type { CableHealth } from './types'; // cable health (#393)
import type { TwoStepChallenge, TwoStepCodes, TwoStepStatus } from './types'; // two-step sign-in (#395)

// data allowance (#363)
import type { AllowanceInput, AllowanceStatus, UplinkId } from './types';

// change history (#399)
import type { HistoryPage } from './types';

export type R<T> = Promise<Result<T>>;

export interface Backend {
  readonly kind: 'router' | 'mock';

  session: {
    /**
     * `session.login` with any rpcd account (root, or one from `accounts`, #257). `timeout` is the
     * idle timeout in seconds (default 1800; "Keep me signed in" asks for 12 hours).
     */
    login(username: string, password: string, opts?: { timeout?: number }): R<Session>;
    /** `session.destroy`. */
    logout(): R<void>;
    /** True if a stored session is still valid (`session.access`). */
    resume(): R<boolean>;
    /** Register the handler called when any call finds the session expired. */
    onExpired(handler: () => void): void;
    /** accounts (#257): this session's grants (`session access` without an object). */
    acl(): R<SessionAcl>;
  };

  system: {
    board(): R<BoardInfo>;
    info(): R<SystemInfo>;
    /** `system.reboot`. */
    reboot(): R<void>;
  };

  uci: {
    /** Committed values merged with this session's staged changes (`uci get`). */
    get(config: string): R<UciConfig>;
    section(config: string, section: string): R<UciSection>;
  };

  /** Safe apply (`orbo.apply`). Every network-affecting change goes through here. */
  apply: {
    /** Stage a change set; `label` is shown in the review list. */
    stage(ops: ChangeOp[], label?: string): R<ApplyStatus>;
    /** Staged changes, with their labels. */
    diff(): R<PendingChange[]>;
    /** Drop staged changes that have not been applied. */
    discard(): R<ApplyStatus>;
    /** Apply with rollback. The router reverts after `timeout` seconds unless `keep()` is called. */
    apply(timeout?: number): R<ApplyStatus>;
    /** Current state, seconds left and health checks. Poll every second while confirming. */
    status(): R<ApplyStatus>;
    /** Confirm (`uci confirm`). The only call that makes a change permanent. */
    keep(): R<ApplyStatus>;
    /** Roll back now (`uci rollback`). */
    revert(): R<ApplyStatus>;
    /**
     * reconnect token (#237): a one-time token for the reconnect link (`api/handoff.ts`), for the change set
     * this session applied and that waits for Keep. Expires with the countdown (`expires_in`, seconds).
     */
    reconnectToken(): R<{ token: string; expires_in: number }>;
    /** reconnect token (#237): Keep or Revert with the token, without a session. Uses the token up. */
    reconnect(token: string, action: 'keep' | 'revert'): R<ApplyStatus>;
  };

  network: {
    /** `network.interface dump`. */
    interfaces(): R<NetworkInterface[]>;
    /** `network.device status`, keyed by device name. */
    devices(): R<Record<string, DeviceStatus>>;
  };

  wireless: {
    /** `network.wireless status`, keyed by radio. */
    status(): R<WirelessStatus>;
    /** `iwinfo info`. */
    info(device: string): R<IwinfoInfo>;
    /** `iwinfo assoclist`. */
    stations(device: string): R<AssocStation[]>;
  };

  /**
   * wifi scan (#45): neighbouring networks and the channel advisor (`orbo.wifi`). Replaces the raw
   * `iwinfo scan`, which could drop clients on a DFS channel; results are cached 5 minutes per radio.
   * `radio` limits the call to one radio (UCI section name); `force` rescans once the cache is 30 s old.
   */
  wifi: {
    /** Scans every radio (or `radio`) that can be scanned safely. Takes a few seconds per radio. */
    scan(radio?: string, opts?: { force?: boolean }): R<WifiRadioScan[]>;
    /** Scores each allowed channel and recommends one per radio (scans first when the cache is old). */
    advise(radio?: string, opts?: { force?: boolean }): R<WifiAdvice[]>;
    /** #355: every device on this router's Wi-Fi, and that of the access points that follow it, in the last 24 hours, the worst first. */
    quality(): R<WifiQuality>;
    /** #355: one device with its signal over time and its moves. */
    qualityOf(mac: string): R<WifiQualityOf>;
  };

  hosts: {
    /** `luci-rpc getDHCPLeases`. */
    leases(): R<{ dhcp_leases: DhcpLease[]; dhcp6_leases: DhcpLease[] }>;
    /** `luci-rpc getHostHints`, keyed by MAC. */
    hints(): R<HostHints>;
  };

  /** Optional features (`orbo.packages`). Missing packages never fail a screen. */
  features: {
    list(): R<Feature[]>;
    /** Starts `apk add` in the background; poll `job()`. */
    install(id: FeatureId): R<PackageJob>;
    job(id: string): R<PackageJob>;
  };

  // clients (#40)
  /**
   * Client inventory (`orbo.clients`): leases, neighbours, Wi-Fi stations, static leases and
   * vendors merged into one list. `hosts` above stays the raw luci-rpc view.
   * Fixed IP, block and limits stage through safe apply and resolve to its status.
   */
  clients: {
    list(): R<Client[]>;
    /** `not-found` for an unknown MAC. */
    get(mac: string): R<ClientDetail>;
    /** Takes effect at once (no safe apply). Empty name clears it. */
    rename(mac: string, name: string): R<Client>;
    /** `null` or '' removes the fixed address. */
    setFixedIp(mac: string, ip: string | null, label?: string): R<ApplyStatus>;
    block(mac: string, label?: string): R<ApplyStatus>;
    unblock(mac: string, label?: string): R<ApplyStatus>;
    /** kbit/s, 0 = no limit. */
    setLimits(mac: string, limits: { down?: number; up?: number }, label?: string): R<ApplyStatus>;
    /** Wake-on-LAN magic packet to the device's network. */
    wake(mac: string): R<WakeResult>;
    /** access points (#346): mark (true) or unmark (false) as an access point; null = automatic. At once. */
    setAccessPoint(mac: string, ap: boolean | null): R<Client>;
  };
  // /clients (#40)
  /* packages (#68) */
  /**
   * apk package management (`orbo.packages`). Changes run as one background job at a time
   * (`conflict` while one runs); poll `job()`. `add` and `upgrade` are refused with
   * `fields.packages: "no-space"` when the flash cannot take them, `"not-found"` when apk refuses.
   */
  packages: {
    status(): R<PackagesStatus>;
    /** `available` needs a query of at least 2 characters. */
    list(opts?: { filter?: PackageFilter; query?: string; offset?: number; limit?: number }): R<PackageList>;
    add(names: string[]): R<PackageJob>;
    /** `packages.<i>: "not-allowed"` for a package with `blocked`. */
    remove(names: string[]): R<PackageJob>;
    /** Upgrades `names`, or everything upgradable. */
    upgrade(names?: string[]): R<PackageJob>;
    /** Fetches the package lists (`apk update`). */
    update(): R<PackageJob>;
    job(id: string): R<PackageJob>;
    /**
     * self-update (#225): Orbo's installed version against the feeds, the Orbo feed and key.
     * Check for updates = `update()` then `self()`; Update Orbo = `upgrade(['orbo'])`.
     */
    self(): R<OrboSelf>;
    /**
     * install space (#210): what an install would take (simulated, changes nothing). Same errors as
     * `add`. Screens use `checkInstallSpace` / `<InstallConfirm>` (`$lib/states`), not this directly.
     */
    estimate(target: InstallTarget): R<InstallEstimate>;
    // router packages (#403)
    /** What the router still has to install on its own, and why it has not yet. */
    wanted(): R<WantedPackages>;
    /** Asks for these features (tries at once, then whenever there is Internet); `[]` gives up. */
    want(features: FeatureId[]): R<WantedPackages>;
  };

  /* logs (#62) */
  /** The system log (logd, in RAM, cleared on reboot). */
  logs: {
    /** `log read`: the last `lines` lines (default: all logd holds), oldest first. */
    read(lines?: number): R<LogEntry[]>;
  };

  /* settings (#64) */
  /** Root password and SSH sign-in (`orbo.admin`). Written directly, not through safe apply. */
  admin: {
    status(): R<AdminStatus>;
    /** 10–256 characters; `invalid` with `fields.password` otherwise. */
    setPassword(password: string): R<AdminStatus>;
    /** `invalid` with `fields.key_only: "no-key"` without an authorized SSH key. */
    setSsh(keyOnly: boolean): R<AdminStatus>;
  };

  // events (#63)
  /** The event recorder (`orbo.events`): hotplug, safe apply and logd, newest first. */
  events: {
    /** `orbo.events list`. Filters combine; `type` may list several. */
    list(filter?: EventFilter): R<EventList>;
    /** `orbo.events summary` for the dashboard (default: the last 24 h). */
    summary(since?: number): R<EventSummary>;
  };

  // v0.2 First run ───────────────────────────────────────────────────────

  /**
   * Setup wizard (`orbo.wizard`, #35). The wizard keeps its `WizardPlan` in the browser and sends it
   * once: `validate` on every step, `stage` on "Apply" at the review, then the usual safe apply
   * (`apply.apply` → `apply.keep`), then `finish`.
   */
  wizard: {
    /** Whether the router is set up, has a root password, and which steps and radios it has. */
    status(): R<WizardStatus>;
    /** A plan filled from the current config and board defaults (no password), to start the wizard from. */
    defaults(): R<WizardPlan>;
    /** Time zones for the System step, from the zoneinfo data on the router. */
    timezones(): R<TimeZone[]>;
    /**
     * Check a whole or partial plan (sections not yet visited may be left at their defaults) and
     * preview its UCI changes. Never stages; errors come back in the result, not as `invalid`.
     */
    validate(plan: WizardPlan): R<WizardValidation>;
    /**
     * Validate and stage the plan as ONE change set (label "Setup wizard") into safe apply, across
     * network, wireless, dhcp, firewall, mwan3, system and orbo. All or nothing: `invalid` with
     * `fields` keyed by plan path (e.g. "lan.dhcp.end") when the plan has errors, `conflict` while an
     * apply is waiting for confirmation. Replaces this session's earlier staged changes (the review
     * warns when `apply.diff` is not empty). The root password and SSH keys are not UCI: they are held
     * (in RAM, never logged) and written by `finish` after Keep. Returns the apply status (`staged`).
     */
    stage(plan: WizardPlan): R<ApplyStatus>;
    /**
     * After Keep: write the held password and SSH settings, mark the router configured, and return
     * the new status. `conflict` when the wizard change set was not kept (still staged, confirming,
     * reverted or rolled back); `not-found` when nothing was staged by `stage`.
     */
    finish(): R<WizardStatus>;
    /**
     * Restore an Orbo or LuCI backup (`sysupgrade -b` .tar.gz, base64, ≤ 512 KiB decoded): its UCI
     * configs are staged as one change set ("Restore from backup"), then applied with safe apply.
     * `{ upload: true }` takes the backup uploaded with `maintenance.upload` (#66); an inline archive
     * stops near 48 KiB through uhttpd-mod-ubus.
     */
    restore(archive: string | { upload: true }): R<WizardRestore>;
  };

  /** Ethernet ports and their roles (`orbo.ports`, #25). */
  ports: {
    /** Every port with link state, speed, what is behind it and whether this browser uses it. Poll every few seconds. */
    list(): R<PortInfo[]>;
    /** Current role of every port, and the board's suggested layout. `tv`: a port can be the TV box's (#425). */
    getRoles(): R<{ roles: PortRoles; suggested: PortRoles; tv?: TvService }>;
    /**
     * Stage new roles (bridge VLANs, wan/wan2 devices, guest and iot networks and zones) into safe
     * apply, outside the wizard (LAN screen). `invalid` with `fields: { "roles.<device>": code }`.
     * `tv` (#425): the serial number told to the TV box; left out, it stays as it is.
     */
    setRoles(roles: PortRoles, tv?: { serial?: string }): R<ApplyStatus>;
    /** cable health (#393): slow links, receive errors and loops found by the check that runs once a minute. */
    health(): R<CableHealth>;
    /** `speed`: the speed the port has now is its usual one. `errors`: the cable was replaced, count again. */
    resetHealth(device: string, what: 'speed' | 'errors'): R<CableHealth>;
  };

  /** Uplinks (`orbo.wan`, #28). Only `setBridge` and `setUplink` stage changes. */
  wan: {
    /** Configured uplinks with addresses and mwan3 state, and detected 4G modems. */
    status(): R<WanOverview>;
    /** Probe a port for a DHCP server and a PPPoE concentrator (takes up to 10 s). Changes nothing. */
    detect(device: string): R<WanDetect>;
    /** Scan for upstream Wi-Fi networks to join as an uplink (takes a few seconds). `radio` defaults to all. */
    wwanScan(radio?: string): R<WwanScanResult[]>;
    /** wwan band (#286): the Wi-Fi uplink now (radio, band, live signal) and the radios with their access points. */
    wwanInfo(): R<WwanLink>;
    /**
     * Look for a captive portal on the Wi-Fi uplink (takes up to 15 s). The router sends one request to
     * the check URL: call it only when the user asked for it or just joined a network.
     */
    portalCheck(): R<PortalCheck>;
    /** sign-in check (#291): is the Wi-Fi uplink failing its health checks, and the last automatic check. */
    portalWatch(): R<PortalWatch>;
    /**
     * Give the device using Orbo direct access through the Wi-Fi uplink, with the hotspot's DNS, for a few
     * minutes. Runtime only. `conflict`: no Wi-Fi uplink; `not-found`: the device is not on the local network.
     */
    portalOpen(): R<PortalAccess>;
    /** End the direct access of every device. */
    portalClose(): R<{ closed: boolean }>;
    /** connection quality (#254): latency, jitter and loss of each uplink over 24 hours. */
    quality(): R<ConnectionQuality>;
    /** live view (#308): the last round of one ping per target; starts the next one in the background. */
    qualityLive(): R<QualityLive>;
    /**
     * bridge mode (#232): relay the Wi-Fi uplink to the LAN ports with relayd (on) or route again (off).
     * Stages through `orbo.apply` (labels "Bridge mode" / "Router mode"). `fallback`: Orbo's address on
     * the LAN ports, default 192.168.254.1/24 (10.254.254.1/24 when the box uses 192.168.254.x).
     */
    setBridge(enabled: boolean, fallback?: { address: string; mask: number }): R<BridgeChange>;
    /**
     * The settings of a configured `wan` or `wan2` (#425), staged through `orbo.apply` as one change set. The
     * same checks and ops as the wizard's: `invalid` with `fields` (`pppoe.vlan`, `orange.password`, …).
     */
    setUplink(uplink: WizardUplink, label?: string): R<ApplyStatus>;
  };

  /* traffic (#41) */
  /**
   * Traffic counters (`orbo.traffic`), sampled once a minute by cron into RAM on the router.
   * Interfaces always; per client when Orbo's nftables counters or nlbwmon are available.
   */
  traffic: {
    /** Totals for the dashboard and the Traffic screen; `limit` top clients (default 10, 0 = all). */
    summary(opts?: { limit?: number }): R<TrafficSummary>;
    /** One series: total, an interface or a client, over 1 h, 24 h or 30 days. */
    series(q?: TrafficQuery): R<TrafficSeries>;
    settings(): R<TrafficSettings>;
    /** Turns the hourly flash persistence on or off (off deletes the saved file). */
    configure(s: { persist: boolean }): R<TrafficSettings>;
  };

  /* dns (#56) */
  /**
   * DNS (`orbo.dns`): upstream and DNS-over-HTTPS, blocklists, allowlist, counters and the query log.
   * Lists are downloaded and compiled by a cron job on the router, never in the browser. Every
   * `set*` stages through `orbo.apply` (label "DNS") and resolves to the apply status.
   */
  dns: {
    status(): R<DnsStatus>;
    /** Recent lookups (newest first, `limit` 1–200, default 50) and today's top blocked domains. */
    log(opts?: { limit?: number }): R<DnsLog>;
    /** statistics (#294): 24 h or 7 days of the query log; with `client`, that device's figures too. */
    stats(opts?: { range?: DnsRange; client?: string }): R<DnsInsights>;
    setUpstream(u: DnsUpstreamSet): R<ApplyStatus>;
    setFiltering(f: DnsFilteringSet): R<ApplyStatus>;
    /** Replaces every blocklist, in display order. */
    setLists(lists: BlocklistSet[]): R<ApplyStatus>;
    /** Lists applied on top of the global filtering to devices tagged `tag` (empty removes the group). */
    setGroup(tag: string, lists: string[]): R<ApplyStatus>;
    /** Queues a download of every list in use for the next minute's run. */
    update(): R<{ queued: boolean }>;
  };

  /* parental (#58) */
  /**
   * Parental controls (`orbo.parental`): groups of devices, weekly offline schedules, pause now or
   * for a while. Enforced by the router (nftables + cron) even when no browser is open. Every change
   * is staged into safe apply (then `apply.apply` → `apply.keep`), never applied directly.
   */
  parental: {
    /** What the router enforces now (committed config), with each group's state and next pause. */
    status(): R<ParentalStatus>;
    /** Add (no `id`) or replace a group. `invalid` with `fields: { "group.<field>": code }`. */
    setGroup(group: ParentalGroupInput): R<ApplyStatus>;
    /** Delete a group and its schedules. */
    deleteGroup(id: string): R<ApplyStatus>;
    /** Add (no `id`) or replace a weekly schedule. `invalid` with `fields: { "schedule.<field>": code }`. */
    setSchedule(schedule: ParentalScheduleInput): R<ApplyStatus>;
    deleteSchedule(id: string): R<ApplyStatus>;
    /** Pause a group or one device, for `minutes` (1–10080) or until resumed (absent or 0). */
    pause(target: ParentalTarget & { minutes?: number }): R<ApplyStatus>;
    /** End a pause; schedules still apply. */
    resume(target: ParentalTarget): R<ApplyStatus>;
    /**
     * family (#263): pause one group at once, without safe apply (the only change a family account may
     * make). `conflict` while a change set waits for Keep. Answers the new status.
     */
    pauseGroup(group: string, minutes?: number): R<ParentalStatus>;
    resumeGroup(group: string): R<ParentalStatus>;
  };

  /* vpn (#54) */
  /**
   * WireGuard server, peers and VPN clients (`orbo.vpn`). Every write stages into safe apply
   * (labels "VPN server" / "VPN client"); keys are made on the router and private keys never come
   * back, except a new peer's own config, once, from `addPeer`.
   */
  vpn: {
    /** Server, peers and clients with live handshake and traffic data. Poll every few seconds. */
    status(): R<VpnStatus>;
    /** Create (first time, with a new key), turn on/off or change the home server. */
    setServer(s: VpnServerSettings): R<ApplyStatus>;
    /** New device: its config text (render the QR code from it) is returned only here. */
    addPeer(p: { name: string; access?: VpnAccess }): R<VpnPeerCreated>;
    /** vpn screen (#52): a new key pair for a peer; its config comes back once more, the old one stops working. */
    renewPeer(id: string): R<VpnPeerCreated>;
    updatePeer(p: { id: string; name?: string; access?: VpnAccess; enabled?: boolean }): R<ApplyStatus>;
    removePeer(id: string): R<ApplyStatus>;
    /** Import a provider's wg-quick file as a VPN client. */
    importClient(c: { name: string; config: string; enabled?: boolean }): R<VpnClientImport>;
    /** Rename, turn on/off, or set which devices use it (the whole list) and their kill switch. */
    updateClient(c: {
      id: string;
      name?: string;
      enabled?: boolean;
      devices?: VpnClientDeviceInput[];
    }): R<ApplyStatus>;
    removeClient(id: string): R<ApplyStatus>;
  };

  /* speedtest (#61) */
  /**
   * Speed test from the router (`orbo.speedtest`): download, upload, idle and loaded latency and
   * the bufferbloat grade. Runs only when the user starts or schedules it; it contacts the configured public
   * server (the one exception to "no runtime external requests"), so show `estimate` first.
   */
  speedtest: {
    /** Progress of the current or last run; poll every 1–2 s while `running`. */
    status(): R<SpeedtestStatus>;
    /**
     * Starts a test on `iface` (default: the main line) and returns at once. `conflict` while one
     * runs; `invalid` with `fields.iface` (`none`, `not-found`, `not-allowed`, `bad-value`).
     */
    start(opts?: { iface?: string }): R<SpeedtestStatus>;
    /** Stops the running test after its current round. */
    cancel(): R<SpeedtestStatus>;
    /** Results, newest first (`limit` 1–30, default 10). */
    history(opts?: { limit?: number }): R<SpeedtestResult[]>;
    settings(): R<SpeedtestSettings>;
    /** Keeps results on flash (or deletes the flash copy). */
    configure(s: { persist: boolean }): R<SpeedtestSettings>;
    /** Tests at a chosen time, compared with the promised speed (#397). Off by default. */
    schedule(): R<SpeedSchedule>;
    /**
     * Saved at once, not a pending change. `invalid` with `fields` (`time`, `lines` "required",
     * `lines.<iface>.down_kbit`: "out-of-range"); `conflict` while a change waits for Keep.
     */
    setSchedule(s: SpeedScheduleInput): R<SpeedSchedule>;
  };

  /* upnp (#51) */
  /**
   * UPnP / NAT-PMP (`orbo.upnp`), miniupnpd's mappings. On/off is the UCI option
   * `upnpd.<section>.enabled`, staged through `apply.stage` like any other change.
   */
  upnp: {
    /** Installed, enabled, running and the ports devices opened. Poll every few seconds. */
    status(): R<UpnpStatus>;
    /** Remove every mapping (devices open them again when needed). `not-found` without miniupnpd. */
    clear(): R<UpnpStatus>;
  };

  /* casting and printers (#362) */
  /**
   * mDNS reflector (`orbo.reflector`). On/off and the networks are UCI (`orbo.mdns` and the `firewall`
   * sections `orbo_mdns_*`), staged through `apply.stage`.
   */
  reflector: {
    status(): R<ReflectorStatus>;
  };

  /* what is open (#396) */
  /** What UCI cannot tell the "What's open" screen (`orbo.exposure`): firewall loaded, files Orbo does not read. */
  exposure: {
    status(): R<ExposureStatus>;
  };

  /* system (#66) */
  /**
   * Backup, firmware upgrade, scheduled reboot and factory reset (`orbo.system`). Uploads go to RAM
   * in chunks (`chunk_max` base64 characters each); restoring a backup is `wizard.restore({ upload: true })`.
   */
  maintenance: {
    status(): R<SystemStatus>;
    /** temperature (#365): empty when the hardware has no sensor. */
    sensors(): R<{ sensors: TemperatureSensor[] }>;
    /** A fresh `sysupgrade -b` archive, to save as a file. */
    backup(): R<SystemBackup>;
    /** `invalid` with `fields.size: "too-long"` (and `params.max`) above free RAM. */
    uploadStart(kind: 'backup' | 'firmware', size: number): R<SystemUpload>;
    /** `offset` must equal `received`; the last chunk completes the upload. */
    uploadChunk(offset: number, data: string): R<SystemUpload>;
    uploadCancel(): R<SystemStatus>;
    /** `sysupgrade -T` on the uploaded image. */
    firmwareCheck(): R<SystemUpload>;
    /** Flashes the checked image; the router goes offline. Settings are kept unless `keep: false`. */
    sysupgrade(opts: { keep: boolean }): R<SystemUpload>;
    setSchedule(s: Omit<RebootSchedule, 'next'>): R<RebootSchedule>;
    /* quick toggles (#204) */
    /**
     * The dashboard's quick toggles (`orbo.main.quick`), saved right away (a UI preference, not
     * staged). Ids: `guest-wifi`, `adblock`, `vpn-server`, `pause:<group>` / `pause:*`, and since #307
     * `main-wifi`, `tailscale`, `upnp`, `vpn-client:<id>`; at most 8.
     */
    setQuick(quick: string[]): R<{ quick: string[] }>;
    restartWifi(): R<{ restarting: boolean }>;
    /** Erases every setting and restarts. */
    factoryReset(): R<{ resetting: boolean }>;
  };

  /* firmware (#252) */
  /**
   * Online firmware upgrade that keeps the installed packages (`orbo.firmware`, OpenWrt Attended
   * Sysupgrade). The router (never the browser) asks the build server; a finished build is in
   * `maintenance`'s upload slot, checked, and `maintenance.sysupgrade({ keep: true })` flashes it.
   */
  firmware: {
    /** Poll every 2 s while `state` is checking, building, downloading or verifying. */
    status(): R<FirmwareStatus>;
    /** Reads the server and makes the plan (nothing built). `conflict` while one runs. */
    check(version?: string): R<FirmwareStatus>;
    /** Builds `version`, downloads and verifies the image. `conflict` while one runs. */
    build(version: string): R<FirmwareStatus>;
    /** Stops a running check or build; otherwise forgets the result and the built image. */
    cancel(): R<FirmwareStatus>;
  };

  /* apps (#78) */
  /**
   * Per-application traffic (`orbo.apps`) from netifyd (feature `netifyd`). On/off is not staged:
   * netifyd only watches traffic, it changes nothing on the network.
   */
  apps: {
    /** Today's apps and devices, the last 7 days. Poll every minute. */
    status(): R<AppsStatus>;
    /** On writes the local-only netifyd.conf and starts netifyd; off stops it. `not-found` without netifyd. */
    setEnabled(enabled: boolean): R<AppsStatus>;
    /** Clears the counters. */
    reset(): R<AppsStatus>;
  };

  /* banip (#364) */
  /**
   * Known malicious addresses (`orbo.banip`), blocked by banIP (feature `banip`). Not staged: banIP only
   * filters what comes from or goes to the Internet. Each change answers at once; poll `status` while `loading`.
   */
  banip: {
    status(): R<BanipStatus>;
    /** `invalid` with `lists` (`required`, `not-found`) or `memory` (`too-low`, `unsupported`). */
    setEnabled(enabled: boolean, lists?: string[]): R<BanipStatus>;
    setLists(lists: string[]): R<BanipStatus>;
    /** `invalid` with `address`: `required`, `bad-address`, `too-wide`, `exists`, `too-many`. */
    addAllow(address: string, name?: string): R<BanipStatus>;
    removeAllow(address: string): R<BanipStatus>;
    /** Downloads the lists again. */
    update(): R<BanipStatus>;
  };

  /* storage (#77) */
  /**
   * USB drives (`orbo.storage`). Shares are UCI (`ksmbd` sections `share`, `minidlna.config`),
   * staged through `apply.stage` like any other change.
   */
  storage: {
    /** The drives, automount and whether ksmbd and minidlna run. Read on each call. */
    status(): R<StorageStatus>;
    /** Turn automount on and mount every drive. `not-found` (`fields.package`) without block-mount. */
    mount(): R<StorageStatus>;
    /** Unmount a drive so it can be unplugged. `conflict` with `fields.device: "in-use"` when busy. */
    eject(device: string): R<StorageStatus>;
    /** DLNA folders (#171): the sub-folders of a drive's mount point or a share folder, one level. */
    folders(path: string): R<StorageFolders>;
    /* install space (#251) */
    /** The overlay, Orbo's extroot and the read-only flash report. */
    space(): R<StorageSpace>;
    /** Start the extroot job on a drive (erases it). `confirm` repeats the device. */
    useDrive(device: string, confirm: string): R<StorageSpace>;
    /** Start the job that makes a UBI volume of free flash (`flash.offer.size`) the install space. */
    useFlash(size: number): R<StorageSpace>;
    /** Turn Orbo's extroot off (from the next restart when it is in use). */
    stopExtra(): R<StorageSpace>;
    /** Delete Orbo's unused `orbo_extra` UBI volume. */
    removeVolume(): R<StorageSpace>;
  };

  /* terminal (#202) */
  /**
   * A root shell through a one-shot ttyd (`orbo.terminal`, optional feature `terminal`): one client,
   * LAN only, under a secret path. `not-found` (`fields.package`) without ttyd.
   */
  terminal: {
    /**
     * Starts ttyd for this browser (stopping any earlier one). `tls`: the page is on HTTPS. `host`:
     * the page's hostname; in bridge mode the router listens on the address the browser used (#284).
     */
    open(opts: { tls: boolean; host?: string }): R<TerminalSession>;
    /** Stops it. `closed: false` when none was open. */
    close(): R<{ closed: boolean }>;
  };

  /* tailscale (#209) */
  /**
   * Tailscale (`orbo.tailscale`, feature `tailscale`). Sign-in, sign-out and options are Tailscale's
   * own state, applied at once; the firewall zone for tailscale0 is UCI, staged through safe apply.
   */
  tailscale: {
    /** Poll every few seconds while signing in, else every 30 s. */
    status(): R<TailscaleStatus>;
    /** Start (and start at boot) or stop tailscaled. `not-found` (`fields.package`) without it. */
    setEnabled(enabled: boolean): R<TailscaleStatus>;
    /**
     * Start signing in, in the background: the login URL then shows in `status().auth_url`. With an
     * auth key (`tskey-…`) the router signs in by itself. `conflict` when already signed in or when
     * tailscaled is off (`fields.enabled`).
     */
    login(authKey?: string): R<TailscaleStatus>;
    /** Sign out, in the background (`status().pending`). */
    logout(): R<TailscaleStatus>;
    /** `tailscale set` with the options given; the others are kept. */
    setOptions(o: Partial<TailscaleOptions>): R<TailscaleStatus>;
    /** Stage (or remove) the `tailscale` firewall zone. `invalid` (`fields.firewall: "custom"`) beside one set up by hand. */
    setFirewall(enabled: boolean): R<ApplyStatus>;
  };

  /* notifications (#253) */
  /**
   * Notifications (`orbo.notify`): ntfy, Telegram and e-mail (optional feature `email`, msmtp) for
   * router events. Saved at once (not network-affecting); secrets never come back.
   */
  notify: {
    get(): R<NotifySettings>;
    /** `invalid` with `fields` keyed like `channels.ntfy.topic`. */
    set(changes: NotifyChanges): R<NotifySettings>;
    /** Sends a test message now through a saved channel. `unknown` with `fields.channel` = the reason (NotifyOutcome). */
    test(channel: NotifyChannelId): R<{ sent: boolean; channel: NotifyChannelId }>;
    /** Weekly summary (#398): the message as it would be sent now. */
    weeklyPreview(): R<NotifyWeeklyMessage>;
    /** Sends the summary now through a saved channel and answers it; errors like `test`. */
    weeklySend(
      channel: NotifyChannelId,
    ): R<{ sent: boolean; channel: NotifyChannelId } & NotifyWeeklyMessage>;
  };

  /* backups (#255) */
  /**
   * Automatic configuration backups (`orbo.backup`): a history on flash or a USB drive, filled by
   * cron, before each safe apply and by "Back up now"; an optional remote copy. Restoring stages the
   * copy through safe apply (like an uploaded backup).
   */
  backups: {
    status(): R<BackupStatus>;
    /** Saves the settings and the crontab line (not staged). Secrets left empty are kept. */
    configure(s: BackupSettingsInput): R<BackupStatus>;
    /** "Back up now"; the remote copy follows in the background (`status().remote_last`). */
    take(): R<BackupTake>;
    remove(id: string): R<BackupStatus>;
    /** The copy as a `.tar.gz`, base64. */
    download(id: string): R<SystemBackup>;
    /** What changed from copy `id` to `against` (another id; default the current configuration). */
    compare(id: string, against?: string): R<BackupCompare>;
    /** Stages the copy as one change set ("Restore from backup"). */
    restore(id: string): R<WizardRestore>;
  };

  /* mesh (#250) */
  /**
   * Fast roaming and mesh (`orbo.mesh`): what the installed wpad can do (802.11r/k/v, 802.11s) and
   * which radios the driver lets mesh.
   */
  mesh: {
    status(): R<MeshStatus>;
    /**
     * Host the backhaul for satellites on `radio` (on) or stop (off), staged into safe apply. `invalid`
     * with `fields`: `package` (the mesh wpad is missing), `radio` (`required`, `not-found`, `bad-value`
     * for 6 GHz, `not-supported` by the driver, `disabled`), `role` (`not-allowed` on a satellite). `side`
     * (#367, experimental; unchanged when absent): the link carries Guest and Smart home; `vxlan` `not-found`
     * without the package, `side` `not-found` without such a network.
     */
    setHost(enabled: boolean, radio?: string, side?: boolean): R<{ status: ApplyStatus }>;
    /**
     * Make this router a satellite of the router whose pairing code this is (on) or a router again
     * (off), staged into safe apply. Apply it with the bridge timeout: the browser moves.
     */
    setSatellite(enabled: boolean, code?: string, backhaul?: MeshBackhaul): R<SatelliteChange>;
  };

  /* wi-fi sync (#354) */
  /**
   * Access points and satellites that follow the main router's Wi-Fi settings (`orbo.wifisync`). Written
   * directly; each access point applies what it receives through its own safe apply.
   */
  wifiSync: {
    status(): R<WifiSyncStatus>;
    /** Main router: a new access point; `code` is shown once. `invalid` `fields`: `name`, `role`, `wifi`, `peers`. */
    addPeer(name: string): R<{ id: string; code: string; status: WifiSyncStatus }>;
    removePeer(id: string): R<WifiSyncStatus>;
    /** Access point: follow the main router of this code. `invalid` `fields`: `code`, `role`. */
    join(code: string): R<WifiSyncStatus>;
    leave(): R<WifiSyncStatus>;
    syncNow(): R<WifiSyncStatus>;
    /** #356, main router: the channel plan across its access points. Suggestions only; never scans. */
    plan(): R<WifiPlan>;
    /** #356: looks around for a new plan, and asks the access points to at their next request (a minute). */
    planLook(): R<WifiPlan>;
    /**
     * #356: what to change on one access point, which fetches it, checks it and applies it through its own safe
     * apply. This router's own radios go through `apply.stage`. `invalid` `fields`: `radios`; `not-found`: `id`.
     */
    planSend(id: string, radios: ({ radio: string } & WifiPlanChange)[]): R<WifiPlan>;
    /** #394: the Orbo of each access point and the queue of updates, or this access point's own switch. */
    updates(): R<ApUpdates>;
    /** #394, main router: one at a time, in this order. `invalid` `fields`: `ids`, `role`; `conflict`: one runs. */
    updatesStart(ids: string[]): R<ApUpdates>;
    /** #394, main router: no other one after the one being updated. */
    updatesStop(): R<ApUpdates>;
    /** #394, access point: whether its main router may start its Orbo update. */
    updatesAllow(enabled: boolean): R<ApUpdates>;
  };

  /* device approval (#358) */
  /**
   * New devices get no Internet until approved (`orbo.approval`). Turning it on or off is staged into safe
   * apply; the rest takes effect at once and never touches access to the router or the local network.
   * Waiting devices have `waiting` in `clients.list`.
   */
  approval: {
    status(): R<ApprovalStatus>;
    /** Every device known when the change is applied is approved. `invalid` `fields.enabled`: `not-allowed` on an access point. */
    setEnabled(enabled: boolean, label?: string): R<ApplyStatus>;
    /** `conflict` while the list is missing (`restart` first). */
    approve(mac: string): R<ApprovalStatus>;
    /** Takes the approval back and cuts its open connections. `invalid` `fields.mac`: `last`. */
    revoke(mac: string): R<ApprovalStatus>;
    /** After a lost list: approves every device known now and enforces again. */
    restart(): R<ApprovalStatus>;
  };

  /* guest access (#359) */
  /** Guest Wi-Fi access that ends by itself (`orbo.guestpass`). */
  guestPass: {
    status(): R<GuestPassStatus>;
    /**
     * A new guest password and the pass, staged into safe apply. `invalid` `fields`: `duration` (`clock`: the
     * weekend needs the right time), `end`, `guest`, `role`.
     */
    start(pass: GuestPassInput): R<ApplyStatus>;
    /** Ends it now, in the background, without Keep. */
    end(): R<GuestPassStatus>;
  };

  /* wi-fi passwords (#392) */
  /** Several passwords on one Wi-Fi name (`orbo.wifipass`). */
  wifiPass: {
    status(): R<WifiPassStatus>;
    /** Staged into safe apply. `invalid` `fields`: `section`, `name`, `to`, `key`, `passwords`, `role`. */
    add(pass: WifiPassInput): R<ApplyStatus>;
    /** One password (not for read-only accounts). */
    show(id: string): R<WifiPassSecret>;
    /** Staged; its devices are disconnected when it is applied. */
    revoke(id: string): R<ApplyStatus>;
  };

  /* wi-fi schedules (#360) */
  /**
   * Hours when a Wi-Fi network is off (`orbo.wifischedule`). The schedules are `wifi_schedule` sections of
   * `orbo`, staged like any setting; the router turns the networks off and on by itself.
   */
  wifiSchedule: {
    status(): R<WifiScheduleStatus>;
    /**
     * Keep the network of this access point on through the current or next off time ("On until tomorrow"),
     * or follow its schedule again. `not-found` without a schedule; `invalid` `fields`: `iface`, `role`.
     */
    override(iface: string, on: boolean): R<WifiScheduleStatus>;
  };

  /* lights (#400) */
  /** The device's own LEDs (`orbo.leds`). Saved right away; the router writes the LEDs in the background. */
  leds: {
    status(): R<LedsStatus>;
    /** `invalid` `fields`: `mode`, `start`, `stop`; `not-found` without a LED. */
    set(s: LedsInput): R<LedsStatus>;
    /** All of them for a minute, or `stop`. `not-found` without a LED. */
    blink(stop: boolean): R<LedsStatus>;
  };

  /* PoE (#402) */
  /**
   * Power over Ethernet per port (`orbo.poe`). Cutting the port of this browser or of the main router answers
   * `invalid` with `fields.port` `request-port`, `uplink-port` or `unchecked` unless `force`.
   */
  poe: {
    status(): R<PoeStatus>;
    /** Stages the port's power on or off (safe apply). */
    setPort(port: string, enabled: boolean, force: boolean): R<ApplyStatus>;
    /** Cuts the power for a few seconds. `invalid` `port` `off` without power, `conflict` while it restarts. */
    restart(port: string, force: boolean): R<PoeStatus>;
  };

  /* public address (#426) */
  /** What an outside service knows of each uplink's address (`orbo.pubip`). Asked only by `lookup` or while `auto` is on. */
  pubip: {
    status(): R<PublicAddressStatus>;
    /** Starts a lookup through this uplink in the background; poll `status`. `invalid` / `not-found` `interface`. */
    lookup(id: UplinkId): R<PublicAddressStatus>;
    /** Look again when an address changes. `conflict` while a change waits for Keep. */
    configure(auto: boolean): R<PublicAddressStatus>;
  };

  /* guided connection check (#357) */
  /** "Why isn't it working?" (`orbo.check`): runs in the background only when asked; poll `status`. */
  check: {
    status(): R<CheckStatus>;
    /** From the cable to a web page, about 10 s. Joins a check already running. */
    start(): R<CheckStatus>;
    /** `invalid` `fields`: `host`; `conflict` while another one runs. */
    tool(kind: CheckTool, host: string): R<CheckStatus>;
  };

  /* accounts (#257) */
  /**
   * Sign-in accounts shared with LuCI (`orbo.accounts`): rpcd `login` sections, written directly.
   * Every method answers the whole list. root is never changed (`invalid`, `fields.username:
   * "not-allowed"`); the last admin is never removed or demoted (`last-admin`).
   */
  accounts: {
    list(): R<Account[]>;
    /** Password 10–256 characters. `invalid` with `fields.username: "exists" | "bad-name"`, `fields.password`, `fields.role`. */
    add(a: { username: string; password: string; role: Exclude<AccountRole, 'custom'> }): R<Account[]>;
    /** A new role and/or password. */
    update(
      username: string,
      changes: { role?: Exclude<AccountRole, 'custom'>; password?: string },
    ): R<Account[]>;
    remove(username: string): R<Account[]>;
  };

  /* two-step sign-in (#395) */
  /**
   * A code after the password, checked by the router (`orbo.twostep`). Until `verify`, rpcd refuses the
   * session everything of Orbo's but `challenge` and `verify`. `code` is the app's 6 digits or a recovery
   * code. A refused code is `invalid` with `fields.code`: `required`, `bad-value`, `bad-code`, `used` or
   * `wait` (`fields.wait`: seconds), and `fields.clock: "unset"` while the router does not have the time.
   */
  twostep: {
    challenge(): R<TwoStepChallenge>;
    verify(code: string): R<void>;
    status(): R<TwoStepStatus>;
    /** A new secret; nothing changes before `confirm`. */
    start(): R<{ secret: string; uri: string }>;
    /** Turns it on; ends the account's other sessions. */
    confirm(code: string): R<TwoStepCodes>;
    disable(code: string): R<TwoStepStatus>;
    newCodes(code: string): R<TwoStepCodes>;
    /** Turns it off for another account (admins). */
    reset(username: string): R<void>;
  };

  /* home assistant (#258) */
  /**
   * Home Assistant over MQTT (`orbo.homeassistant`): broker settings, written directly (not network
   * configuration). The password and CA are kept root-only on the router and never returned.
   */
  homeassistant: {
    status(): R<HomeAssistantStatus>;
    /** `invalid` with `fields` (`host`, `port`, `username`, `password`, `prefix`, `ca`, `tls: "needs-ssl"`). */
    configure(input: HomeAssistantInput): R<HomeAssistantStatus>;
    /** One test message with these settings (stored ones for what is absent); nothing is saved. */
    test(input: HomeAssistantInput): R<HomeAssistantTest>;
  };

  /* data allowance (#363) */
  /**
   * Monthly data allowance per uplink (`orbo.allowance`), written directly: a config of its own, never
   * part of a change set. Every method answers the whole status.
   */
  allowance: {
    status(): R<AllowanceStatus>;
    /** `invalid` with `fields` (`limit_mb`, `reset_day`, `used_mb`: "out-of-range"), `not-found` (no such uplink). */
    set(input: AllowanceInput): R<AllowanceStatus>;
    /** Lets a cut uplink through until the reset (true), or cuts it again (false). */
    lift(uplink: UplinkId, lifted: boolean): R<AllowanceStatus>;
  };

  /* change history (#399) */
  /** The changes kept through safe apply, and undoing one (`orbo.history`). */
  history: {
    /** Newest first; `before`: the `id` of the last entry already read. */
    list(o?: { before?: number; limit?: number }): R<HistoryPage>;
    /**
     * Stages the earlier values (label `label`). `conflict` with `fields.changes: "pending"` when other changes
     * are staged; `invalid` with `fields.id` = an `UndoReason`.
     */
    undo(id: number, label?: string): R<ApplyStatus>;
  };
}
