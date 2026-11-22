// The Backend interface: everything the UI can ask of a router.
// Implemented by the real JSON-RPC client (src/api/backend.ts) and the mock (src/mock/backend.ts).
// Screens import `backend` from `$api` and never call ubus directly.
//
// Adding a method: extend the interface here, document the wire call in docs/api.md,
// implement it in both backends, and add the ACL entry in router/acl/orbo.json.
import type { Result } from './errors';
import type {
  ApplyStatus,
  AssocStation,
  BoardInfo,
  ChangeOp,
  DeviceStatus,
  DhcpLease,
  Feature,
  FeatureId,
  HostHints,
  IwinfoInfo,
  NetworkInterface,
  PackageJob,
  PendingChange,
  Session,
  SystemInfo,
  UciConfig,
  UciSection,
  WirelessStatus,
  // wifi scan (#45)
  WifiAdvice,
  WifiRadioScan,
} from './types';

export type R<T> = Promise<Result<T>>;

export interface Backend {
  readonly kind: 'router' | 'mock';

  session: {
    /**
     * `session.login`. Only `root` is supported in v1. `timeout` is the idle timeout in seconds
     * (default 1800; "Keep me signed in" asks for 12 hours).
     */
    login(username: string, password: string, opts?: { timeout?: number }): R<Session>;
    /** `session.destroy`. */
    logout(): R<void>;
    /** True if a stored session is still valid (`session.access`). */
    resume(): R<boolean>;
    /** Register the handler called when any call finds the session expired. */
    onExpired(handler: () => void): void;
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
}
