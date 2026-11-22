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
  Client,
  ClientDetail,
  DeviceStatus,
  DhcpLease,
  Feature,
  FeatureId,
  HostHints,
  IwinfoInfo,
  NetworkInterface,
  PackageJob,
  PendingChange,
  ScanResult,
  Session,
  SystemInfo,
  UciConfig,
  UciSection,
  WakeResult,
  WirelessStatus,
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
    /** `iwinfo scan` (takes a few seconds). */
    scan(device: string): R<ScanResult[]>;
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
   * Client inventory (`orbo.clients`): leases, neighbours, Wi-Fi (all mesh nodes), static leases and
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
  };
  // /clients (#40)
}
