// Mock backend for the demo build, e2e and unit tests: the whole `Backend` contract in memory, with
// the demo home from the design boards. State lives in sessionStorage only (one tab = one demo).
//
// Demo rules worth knowing:
// - Sign in as `root` with any non-empty password except `wrong` (WRONG_PASSWORD), which fails.
// - Safe apply runs for real, like router/ucode/orbo-apply.uc: stage → apply (60 s countdown, checks
//   turn ok after 5 s) → keep, revert, or automatic rollback at 0. After a revert or rollback the
//   changes are staged again (labels kept).
// - Everything is a pure function of the clock and the seed; tests pass a manual clock.
// - In the demo build, `window.__orboDemo` exposes the `demo` controls for e2e and curious people.
import type { Backend, R } from '../api/contract';
import { err, map, ok, type ApiError, type Result } from '../api/errors';
import type {
  ApplyStatus,
  ChangeOp,
  FeatureId,
  HealthCheckId,
  PackageJob,
  PortRole,
  PortRoles,
  RouterEvent,
  Session,
  WizardAdmin,
  WizardPlan,
  WizardStatus,
  WizardStepId,
  WizardValidation,
} from '../api/types';
import type { TrafficSettings } from '../api/types'; // traffic (#41)
import type { WantedPackages } from '../api/types'; // router packages (#403)
import type { AdminStatus } from '../api/types'; // settings (#64)
import * as dnsMock from './dns'; // dns (#56)
import type { ParentalStatus, ParentalTarget, UciConfig } from '../api/types'; // parental (#58)
import type { Account } from '../api/types'; // two-step sign-in (#395)
import type { ApprovalStatus, Client } from '../api/types'; // device approval (#358)
import type { VpnClientImport, VpnPeerCreated } from '../api/types'; // vpn (#54)
import type { UpnpStatus } from '../api/types'; // upnp (#51)
import type { ReflectorStatus } from '../api/types'; // casting and printers (#362)
import type { PortalCheck } from '../api/types'; // captive portal (#185)
import type { PortalWatch } from '../api/types'; // sign-in check (#291)
import type { BridgeChange } from '../api/types'; // bridge mode (#232)
import type { MeshPeer, SatelliteChange } from '../api/types'; // mesh (#250)
import type { TailscaleOptions } from '../api/types'; // tailscale (#209)
import type { NotifyChanges, NotifyChannelId } from '../api/types'; // notifications (#253)
import * as machine from './apply';
import * as clients from './clients';
import * as checkMock from './check'; // guided connection check (#357)
import * as approvalMock from './approval'; // device approval (#358)
import * as wifiQuality from './wifiquality'; // Wi-Fi quality per device (#355)
import { hash, systemClock, type Clock } from './clock';
import {
  BOOT_UPTIME,
  FEATURES,
  PORTS,
  REBOOT_SECONDS,
  SUGGESTED_ROLES,
  TIMEZONES,
  UPLINKS,
  WWAN_SCAN,
  WWAN_UPLINK, // bridge mode (#232)
  ddnsConfig,
  UPNP_MAPPINGS, // upnp (#51)
  upnpdConfig, // upnp (#51)
  ksmbdConfig, // storage (#77)
  minidlnaConfig, // storage (#77)
  initialConfigs,
  scanFixture,
} from './fixtures';
import * as rt from './runtime';
import * as traffic from './traffic-history';
import * as ev from './events';
import { changesOf, freshAnonName, replay, stageOps, type ChangeSet, type Configs } from './uci';
import * as wifi from './wifi';
import { wwanLink } from './wwan'; // wwan band (#286)
import * as wz from './wizard';
import * as pc from './parental'; // parental (#58)
import * as vpn from './vpn'; // vpn (#54)
import { CLIENTS } from './fixtures/clients'; // vpn (#54)
import * as sp from './speedtest'; // speedtest (#61)
import * as sysm from './system'; // system (#66)
import * as fwm from './firmware'; // firmware (#252)
import * as pk from './packages'; // packages (#68)
import * as logsMock from './logs'; // logs (#62)
import * as appsMock from './apps'; // apps (#78)
import * as banipMock from './banip'; // banip (#364)
import * as storageMock from './storage'; // storage (#77)
import * as spaceMock from './space'; // install space (#251)
import * as bridgeMock from './bridge'; // bridge mode (#232)
import { uplinkOff } from '../lib/uplink/uplink';
import * as uplinkMock from './uplink';
import * as tvMock from './tv'; // TV box port (#425) // #425
import * as tsMock from './tailscale'; // tailscale (#209)
import * as haMock from './homeassistant'; // home assistant (#258)
import * as notifyMock from './notify'; // notifications (#253)
import * as allowanceMock from './allowance'; // data allowance (#363)
import * as cablesMock from './cables'; // cable health (#393)
import * as bkMock from './backups'; // backups (#255)
import * as histMock from './history'; // change history (#399)
import * as meshMock from './mesh'; // mesh (#250)
import * as sw from './switch'; // switch mode (#401)
import { switchConfigs, switchRoles, useDevice, type SwitchDevice } from './fixtures/switch';
import * as syncMock from './wifisync'; // wi-fi sync (#354)
import * as planMock from './wifiplan'; // channel plan (#356)
import * as passMock from './guestpass'; // guest access (#359)
import * as pwMock from './wifipass'; // wi-fi passwords (#392)
import * as schedMock from './wifischedule'; // wi-fi schedules (#360)
import * as ledsMock from './leds'; // lights (#400)
import * as pubipMock from './pubip'; // public address (#426)
import * as poeMock from './poe'; // PoE (#402)
import * as acc from './accounts'; // accounts (#257)
import * as ts from './twostep'; // two-step sign-in (#395)
import * as qualityMock from './quality'; // connection quality (#254)

/** The one password the mock refuses (besides an empty one), for e2e "wrong password" tests. */
export const WRONG_PASSWORD = 'wrong';
export const STORAGE_KEY = 'orbo.demo';
const SESSION_TIMEOUT = 1800;
/** How long `features.install` takes, ms. */
export const INSTALL_MS = 6000;
const STATE_VERSION = 2;

interface MockSession {
  id: string;
  username: string;
  /** accounts (#257); absent = admin (state saved before it existed). */
  role?: acc.Role;
  /** two-step (#395): the code has not been checked yet. */
  code?: boolean;
  /** Idle timeout, seconds (absent in state saved before it existed). */
  timeout?: number;
  /** ms */
  expiresAt: number;
}

interface Job {
  feature: FeatureId;
  startedAt: number;
  /** Already installed when asked. */
  noop?: boolean;
  /** packages (#68): its effect was applied. */
  applied?: boolean;
}

/** Everything that survives a page reload. Times are clock milliseconds. */
export interface MockState {
  v: number;
  seed: number;
  /** When this demo started; traffic before it is extrapolated. */
  start: number;
  bootAt: number;
  /** Added to the clock by `demo.fastForward`. */
  skew: number;
  committed: Configs;
  apply: machine.ApplyMachine;
  anonCounter: number;
  session: MockSession | null;
  sessionSeq: number;
  installed: Record<string, boolean>;
  jobs: Record<string, Job>;
  jobSeq: number;
  /** router packages (#403): features still to install, started at once in the demo. */
  wanted?: { features: FeatureId[]; reason: 'setup' | 'upgrade' };
  /** While set and in the future, the router is rebooting and unreachable. */
  rebootUntil?: number;
  // clients (#40)
  /** Names set with `clients.rename` (/etc/orbo/clients.json on the router). */
  clientNames?: clients.ClientNames;
  /** access points (#346): marks set with `clients.setAccessPoint`. */
  clientAps?: clients.ClientMarks;
  /** wifi scan (#45): last scan per radio (clock ms), for the 5-minute cache. */
  wifiScans?: Record<string, number>;
  /** accounts (#257): rpcd logins besides root (DEMO_ACCOUNTS until changed). */
  accounts?: acc.MockAccount[];
  /** two-step sign-in (#395), by account. */
  twostep?: ts.MockTwoStep;
  /** traffic (#41): orbo.traffic.persist; absent = the demo home's choice (on, as on the Traffic board). */
  trafficPersist?: boolean;
  /** dns (#56): last "Update now" (ms). */
  dnsUpdatedAt?: number;
  /** upnp (#51): "Clear mappings" was used; devices have not opened their ports again. */
  upnpCleared?: boolean;
  /** speedtest (#61): runs made in this demo, the run in progress, persistence. */
  speedtest?: sp.MockSpeedtest;
  /** system (#66): the upload in RAM and the reboot schedule. */
  system?: sysm.MockSystem;
  /** firmware (#252): the online upgrade check or build in progress. */
  firmware?: fwm.MockFirmware;
  /** storage (#77): the USB drive was ejected, automount turned off. */
  storage?: storageMock.MockStorage;
  /** install space (#251): Orbo's extroot, its job, the `orbo_extra` volume. */
  space?: spaceMock.MockSpace;
  /** packages (#68): packages added, removed and upgraded in this demo, apk jobs. */
  packages?: pk.MockPackages;
  /** apps (#78): netifyd on/off and counter resets in this demo. */
  apps?: appsMock.MockApps;
  /** banip (#364): on/off, lists and allow list in this demo. */
  banip?: banipMock.MockBanip;
  /** mesh (#250): the mesh peers the backhaul sees (the `meshScenario`). */
  meshPeers?: MeshPeer[];
  /** switch mode (#401): the demo shows a managed switch (`switchScenario`) instead of the demo home. */
  device?: SwitchDevice;
  /** wi-fi sync (#354): the access points added here, or the main router followed. */
  wifiSync?: syncMock.MockWifiSync;
  /** channel plan (#356): when it was asked for, the access points' radios, what was sent. */
  wifiPlan?: planMock.MockWifiPlan;
  /** device approval (#358): the approved devices while it is on. */
  approval?: approvalMock.MockApproval;
  /** guest access (#359): when its end was asked for. */
  guestPass?: passMock.MockGuestPass;
  /** wi-fi passwords (#392): the files the access points name. */
  wifiPass?: pwMock.MockWifiPass;
  /** wi-fi schedules (#360): networks off by schedule, or kept on. */
  wifiSchedule?: schedMock.MockWifiSchedule;
  /** lights (#400): the settings and the end of a blink. */
  leds?: ledsMock.MockLeds;
  /** public address (#426): lookups made in this demo, the automatic mode. */
  pubip?: pubipMock.MockPubip;
  /** PoE (#402): when each port's device was restarted (clock ms). */
  poe?: Record<string, number>;
  /** guided connection check (#357): when it was started, the last tool. */
  check?: checkMock.MockCheck;
  /** terminal (#202): the open session's start (clock ms), if any. */
  terminalAt?: number;
  /** tailscale (#209): on/off, signed in, options, a sign-in or sign-out in progress. */
  tailscale?: tsMock.MockTailscale;
  /** home assistant (#258): broker settings (the password kept, never returned). */
  homeassistant?: haMock.MockHomeAssistant;
  /** notifications (#253): the settings (secrets included, never answered back). */
  notify?: notifyMock.MockNotify;
  /** data allowance (#363): the limits set, with the usage at a moment of the demo's clock. */
  allowance?: allowanceMock.MockAllowance;
  /** cable health (#393): the usual speed of each port. */
  cables?: cablesMock.MockCables;
  /** backups (#255): settings, copies taken and removed in this demo. */
  backups?: bkMock.MockBackups;
  /** change history (#399): changes kept in this demo; the seeded ones are derived from `start`. */
  history?: histMock.MockHistory;
  // events (#63)
  /** Live events (safe apply) recorded during this demo, oldest first; the seeded day is derived from `start`. */
  events?: RouterEvent[];
  eventSeq?: number;
  // vpn (#54)
  /** Seeds the fake keys of servers and peers created in this demo. */
  vpnSeq?: number;
  // v0.2 First run
  wizard: MockWizard;
  /** reconnect token (#237): the one-time token, bound to the change set applied at `appliedAt`. */
  reconnect?: { token: string; appliedAt: number; fails: number };
}

/** What `orbo.wizard` keeps outside UCI: the root password and SSH settings. */
export interface MockWizard {
  passwordSet: boolean;
  ssh: { key_only: boolean; keys: string[] };
  /** settings (#64): last password change (clock ms); absent = the Settings board's 22 Nov 2026. */
  passwordChangedAt?: number;
  /** `admin` held by `stage` until `finish`; `empty` when the plan changed nothing in UCI. */
  held?: { admin: WizardAdmin; at: number; empty: boolean; features?: FeatureId[] };
  /** ms */
  finishedAt?: number;
}

export interface MockOptions {
  /** Default: the system clock. */
  clock?: Clock;
  /** Seeds traffic phases, signal jitter and session ids. Default 7319. */
  seed?: number;
  /** Where state persists. Default: none (memory only). The demo singleton uses sessionStorage. */
  storage?: Pick<Storage, 'getItem' | 'setItem' | 'removeItem'> | null;
  storageKey?: string;
  /** Simulated round trip per call, ms. Default 0. */
  latency?: number;
  /** Extra time a `wifi.scan` / `wifi.advise` that really scans takes, ms. Default 0. */
  scanLatency?: number;
}

/** Controls that are not part of the router API: tests, e2e and the demo banner use them. */
export interface DemoControls {
  /** Restore the fixtures and sign out (the banner's "Restart demo"). */
  reset(): void;
  /** Make the current session expire, as after 30 idle minutes. */
  expireSession(): void;
  /** The next `apply` fails this health check after its grace period, then rolls back with `reason: "check:<id>"`. */
  failNextApply(check: HealthCheckId): void;
  /** These checks are already down at the next `apply`: shown `skipped` (`down-before`), never fail. */
  downBeforeApply(...checks: HealthCheckId[]): void;
  /**
   * Another session (a second browser or LuCI) applies `changes` changes with rollback now: ours then
   * conflicts until it is kept or rolled back (`timeout` seconds). False if an apply is already pending.
   */
  applyFromOtherSession(changes?: number, timeout?: number): boolean;
  /** Move the mock's clock forward (e.g. through the 60 s countdown). */
  fastForward(seconds: number): void;
  /** The mock's current time, ms. */
  now(): number;
  /** Instant uplink throughput, bit/s. */
  wanRate(): { down: number; up: number };
  /** A copy of the persisted state, for tests. */
  state(): MockState;
  /** v0.2: behave like a fresh install (no root password, not configured): the wizard runs. */
  firstRun(): void;
  /**
   * mesh (#250): a scenario beyond the demo home (which has no mesh nodes): the mesh Wi-Fi package
   * installed, the router hosting the backhaul on 5 GHz and two satellites linked to it.
   */
  meshScenario(): void;
  /**
   * switch mode (#401): the demo becomes a managed switch with `ports` ports (default 52), set up behind the main
   * router, or fresh from the box (`setUp: false`: the wizard runs and proposes switch mode).
   */
  switchScenario(opts?: { ports?: number; setUp?: boolean }): void;
}

export interface MockBackend extends Backend {
  readonly kind: 'mock';
  readonly demo: DemoControls;
}

function freshState(now: number, seed: number): MockState {
  return {
    v: STATE_VERSION,
    seed,
    start: now,
    bootAt: now - BOOT_UPTIME * 1000,
    skew: 0,
    committed: initialConfigs(),
    apply: machine.idleMachine(),
    anonCounter: 0x80,
    session: null,
    sessionSeq: 0,
    installed: Object.fromEntries(FEATURES.map((f) => [f.id, f.installed])),
    jobs: {},
    jobSeq: 0,
    wizard: { passwordSet: true, ssh: { key_only: false, keys: [] } },
  };
}

function load(opts: MockOptions, key: string): MockState | null {
  try {
    const raw = opts.storage?.getItem(key);
    if (!raw) return null;
    const s = JSON.parse(raw) as MockState;
    return s && s.v === STATE_VERSION && s.committed ? s : null;
  } catch {
    return null;
  }
}

const sleep = (ms: number) => (ms > 0 ? new Promise<void>((r) => setTimeout(r, ms)) : Promise.resolve());

const toError = <T>(e: ApiError, call: string): Result<T> => ({ ok: false, error: { ...e, call } });

export function createMockBackend(opts: MockOptions = {}): MockBackend {
  const clock = opts.clock ?? systemClock;
  const seed = opts.seed ?? 7319;
  const key = opts.storageKey ?? STORAGE_KEY;
  let state = load(opts, key) ?? freshState(clock.now(), seed);
  useDevice(state.device); // switch mode (#401)
  /** Captive portal of the open network (#185). */
  let portalSignedIn = false;
  const expiredHandlers = new Set<() => void>();
  const now = () => clock.now() + state.skew;

  function save() {
    try {
      opts.storage?.setItem(key, JSON.stringify(state));
    } catch {
      /* storage full or blocked: the demo keeps running from memory */
    }
  }

  /** Config as `uci get` sees it: committed plus everything staged or being confirmed. */
  const current = () => replay(state.committed, state.apply.sets);
  /** Config the router is running: staged-only changes are not in it yet. */
  const running = () =>
    (state.apply.phase === 'confirming' || state.apply.phase === 'rolling-back') && !state.apply.foreign
      ? current()
      : state.committed;
  const ctx = (): rt.RuntimeCtx => ({
    cfg: running(),
    now: now(),
    bootAt: state.bootAt,
    start: state.start,
    seed: state.seed,
  });

  function sessionId(): string {
    state.sessionSeq++;
    let id = '';
    for (let i = 0; i < 4; i++)
      id += hash(`session:${state.sessionSeq}:${i}`, state.seed).toString(16).padStart(8, '0');
    return id;
  }

  function expire() {
    state.session = null;
    save();
    expiredHandlers.forEach((h) => h());
  }

  /**
   * Every call goes through here: latency, reboot window, time-driven state, session check.
   * `auth: false` for calls that work without a session (login).
   */
  async function call<T>(
    name: string,
    fn: (t: number) => Result<T>,
    { auth = true, delay = opts.latency ?? 0 } = {},
  ): R<T> {
    await sleep(delay);
    const t = now();
    if (state.rebootUntil !== undefined) {
      if (t < state.rebootUntil) return err('network', 'The router is restarting', { call: name });
      delete state.rebootUntil;
    }
    const mark = ev.applyMark(state.apply); // events (#63)
    machine.tick(state.apply, t);
    if (auth) {
      const s = state.session;
      if (!s) {
        save();
        return err('permission-denied', 'Access denied', { call: name, code: -32002 });
      }
      if (t >= s.expiresAt) {
        expire();
        return err('session-expired', 'Session expired', { call: name, code: -32002 });
      }
      s.expiresAt = t + (s.timeout ?? SESSION_TIMEOUT) * 1000;
      // accounts (#257): rpcd refuses a read-only session every write of the ACL (uhttpd answers -32002),
      // and a family session (#263) everything outside the orbo-family group.
      if (s.code ? acc.deniedBeforeCode(name) : acc.denied(s.role, name)) {
        save();
        return err('permission-denied', 'Access denied', { call: name, code: -32002 });
      }
    }
    const r = fn(t);
    recordApply(mark, t); // events (#63)
    save();
    // Hand out copies, like JSON over the wire: callers can never mutate the mock's state.
    return r.ok && r.data !== undefined ? ok(JSON.parse(JSON.stringify(r.data)) as T) : r;
  }

  /* events (#63): safe-apply transitions land in the event log, like router/ucode/orbo-apply.uc. */
  function recordApply(before: ev.ApplyMark, t: number) {
    const list = ev.applyEvents(before, ev.applyMark(state.apply), Math.floor(t / 1000));
    if (!list.length) return;
    const events = (state.events ??= []);
    for (const e of list) {
      state.eventSeq = (state.eventSeq ?? 0) + 1;
      events.push({ ...e, id: `r${state.eventSeq.toString(16).padStart(8, '0')}` });
    }
    if (events.length > ev.MAX_LIVE) events.splice(0, events.length - ev.MAX_LIVE);
  }
  /* storage (#77) */
  const storageSt = () => (state.storage ??= {});
  const storageCtx = (): storageMock.StorageCtx => {
    // install space (#251): the drive Orbo formatted; the overlay (a system disk) while extroot is on.
    const sp = state.space;
    const on =
      sp?.setup?.kind === 'drive' &&
      (sp.stopAt !== undefined ? sp.stopAt === state.bootAt : sp.setup.bootAt !== state.bootAt);
    return {
      installed: state.installed,
      minidlna: running().minidlna,
      ...(sp?.formatted ? { extroot: { device: sp.formatted, active: on } } : {}),
    };
  };
  /* install space (#251) */
  const spaceSt = () => (state.space ??= {});
  const spaceCtx = (): spaceMock.SpaceCtx => ({
    installed: state.installed,
    bootAt: state.bootAt,
    flash: pk.status(pkSt(), state.installed, state.start).flash!,
    drives: storageMock.status(storageSt(), storageCtx()).drives,
  });
  /* backups (#255) */
  const bkSt = () => (state.backups ??= {});
  const bkCtx = (t: number): bkMock.Ctx => ({
    start: state.start,
    now: t,
    usb: !!state.installed.storage && !storageSt().ejected,
    installed: state.installed,
  });
  /* change history (#399) */
  const histSt = () => (state.history ??= {});
  const histList = () => histMock.entries(histSt(), state.start, initialConfigs());
  /* upnp (#51) */
  function upnpStatus(): UpnpStatus {
    if (!state.installed.upnp) return { installed: false, enabled: false, running: false, mappings: [] };
    const cfg = running().upnpd ?? {};
    const section = Object.values(cfg).find((s) => s['.type'] === 'upnpd');
    const enabled = section?.enabled === '1';
    return {
      installed: true,
      enabled,
      running: enabled,
      mappings: enabled && !state.upnpCleared ? UPNP_MAPPINGS.map((m) => ({ ...m })) : [],
    };
  }

  /* casting and printers (#362): follows the running config, like /etc/init.d/orbo-reflector. */
  function reflectorStatus(): ReflectorStatus {
    const installed = !!state.installed.reflector;
    const s = running().orbo?.mdns;
    const enabled = s?.reflect === '1';
    const networks = enabled && Array.isArray(s?.network) ? s.network.map(String) : [];
    return { installed, enabled, running: installed && networks.length > 1, networks };
  }

  /* speedtest (#61): a finished demo run lands in the history and the event log. */
  function speedtest(t: number): sp.MockSpeedtest {
    const st = (state.speedtest ??= { runs: [] });
    const e = sp.settle(st, t, state.seed);
    if (e) {
      const events = (state.events ??= []);
      state.eventSeq = (state.eventSeq ?? 0) + 1;
      events.push({ ...e, id: `r${state.eventSeq.toString(16).padStart(8, '0')}` });
      if (events.length > ev.MAX_LIVE) events.splice(0, events.length - ev.MAX_LIVE);
    }
    return st;
  }
  const speedSchedule = (t: number) =>
    sp.schedule(
      speedtest(t),
      !!state.installed.mwan3,
      Object.keys((state.allowance ??= allowanceMock.demoAllowance(t))),
      sp.history(speedtest(t), state.start),
    );
  /* system (#66) */
  const sysSt = (): sysm.MockSystem => (state.system ??= {});
  /* firmware (#252): a finished build puts its image in the upload slot. */
  const fwSt = (): fwm.MockFirmware => (state.firmware ??= {});
  const fwStatus = (t: number) => fwm.status(fwSt(), sysSt(), t, state.installed);
  const sysResult = <T>(name: string, r: T | sysm.Issue): Result<T> => {
    if (!sysm.isIssue(r)) return ok(r);
    return err(r.kind, r.message, {
      call: name,
      code: r.kind === 'conflict' ? 9 : 2,
      ...(r.fields ? { fields: r.fields } : {}),
    });
  };
  /** The router restarts: unreachable for `seconds`, sessions gone (like `system.reboot`). */
  function goOffline(t: number, seconds: number) {
    machine.interrupt(state.apply, t);
    state.rebootUntil = t + seconds * 1000;
    state.bootAt = state.rebootUntil;
    if (state.session) state.session.expiresAt = t;
  }
  /* firmware (#252) */
  function fwStart(action: 'check' | 'build', version?: string) {
    const name = `orbo.firmware.${action}`;
    return call(name, (t) => {
      const bad = fwm.versionIssue(version, action === 'build');
      if (bad) return err('invalid', 'Bad version', { call: name, code: 2, fields: { version: bad } });
      if (fwm.running(fwSt(), t))
        return err('conflict', 'a firmware check or build is already running', { call: name, code: 9 });
      state.firmware = { action, version: version || fwm.TARGET_VERSION, started: t };
      return ok(fwStatus(t));
    });
  }
  /* accounts (#257) */
  const withTwoStep = (l: Account[]) => l.map((a) => ({ ...a, twostep: !!state.twostep?.users[a.username] }));
  const accounts = () => (state.accounts ??= acc.DEMO_ACCOUNTS.map((a) => ({ ...a })));
  /* settings (#64) */
  const adminStatus = (): AdminStatus => ({
    password_set: state.wizard.passwordSet,
    ...(state.wizard.passwordSet
      ? {
          password_changed:
            Math.floor((state.wizard.passwordChangedAt ?? Date.UTC(2026, 10, 22)) / 86_400_000) * 86_400,
        }
      : {}),
    ssh: { keys: state.wizard.ssh.keys.length, key_only: state.wizard.ssh.key_only },
  });
  const allEvents = () => [...ev.seededEvents(state.start), ...(state.events ?? [])];

  const found = <T>(name: string, v: T | null | undefined, what: string): Result<T> =>
    v === null || v === undefined ? err('not-found', `${what} not found`, { call: name, code: 4 }) : ok(v);

  const status = (t: number): Result<ApplyStatus> => ok(machine.status(state.apply, t));
  const step = (name: string, f: (t: number) => ApiError | null) =>
    call<ApplyStatus>(name, (t) => {
      const e = f(t);
      return e ? toError(e, name) : status(t);
    });

  /* packages (#68) */
  const pkSt = (): pk.MockPackages => (state.packages ??= pk.fresh());
  function anyJob(id: string, t: number): PackageJob | null {
    const j = pkSt().jobs.find((x) => x.id === id);
    return j ? pk.jobView(pkSt(), j, t, state.installed) : jobView(id, t);
  }
  function pkStart(
    name: string,
    t: number,
    action: pk.MockPkgJob['action'],
    names: string[],
    check: () => Pick<ApiError, 'kind' | 'message' | 'fields'> | null,
    allowEmpty = false,
  ): Result<PackageJob> {
    const bad = pk.namesIssue(names, allowEmpty) ?? check();
    if (bad)
      return err(bad.kind, bad.message, {
        call: name,
        code: 2,
        ...(bad.fields ? { fields: bad.fields } : {}),
      });
    const st = pkSt();
    const busy =
      st.jobs.some((j) => pk.jobView(st, j, t, state.installed).state === 'running') ||
      Object.keys(state.jobs).some((id) => jobView(id, t)?.state === 'running');
    if (busy) return err('conflict', 'a package job is running', { call: name, code: 9 });
    const job: pk.MockPkgJob = {
      id: `j${Math.floor(t / 1000)}${++st.seq}`,
      action,
      names: [...names],
      startedAt: t,
    };
    st.jobs.push(job);
    if (st.jobs.length > 5) st.jobs.splice(0, st.jobs.length - 5);
    return ok(pk.jobView(st, job, t, state.installed));
  }
  function jobView(id: string, t: number): PackageJob | null {
    const j = state.jobs[id];
    if (!j) return null;
    const f = FEATURES.find((x) => x.id === j.feature)!;
    if (j.noop)
      return { id, state: 'done', progress: 1, log: [`${f.packages.join(' ')} is already installed`] };
    const p = Math.min(1, Math.max(0, (t - j.startedAt) / INSTALL_MS));
    const lines = [
      'fetch https://downloads.openwrt.org/releases/25.12.0/packages/aarch64_cortex-a53/packages/packages.adb',
      ...f.packages.map((pkg, i) => `(${i + 1}/${f.packages.length}) Installing ${pkg} (${f.version})`),
      ...f.packages.map((pkg) => `Executing ${pkg}-${f.version}.post-install`),
      'OK: 143 MiB in 143 packages',
    ];
    const shown = p >= 1 ? lines.length : Math.max(1, Math.floor(p * (lines.length - 1)) + 1);
    // packages (#68): applied once, so removing the package later is not undone by a re-read.
    if (p >= 1 && !j.applied) {
      j.applied = true;
      state.installed[j.feature] = true;
      if (j.feature === 'ddns') state.committed.ddns ??= ddnsConfig(); // internet (#42)
      if (j.feature === 'upnp') state.committed.upnpd ??= upnpdConfig(); // upnp (#51)
      if (j.feature === 'netifyd') state.apps = { enabled: false, offAt: t, resetAt: t }; // apps (#78): installed off, no data
      if (j.feature === 'smb') state.committed.ksmbd ??= ksmbdConfig(); // storage (#77)
      if (j.feature === 'dlna') state.committed.minidlna ??= minidlnaConfig(); // storage (#77)
      if (j.feature === 'tailscale') state.tailscale = { enabled: true, signedIn: false }; // tailscale (#209)
      if (j.feature === 'mqtt_tls') state.installed.mqtt = true; // home assistant (#258): either build counts
    }
    return {
      id,
      state: p >= 1 ? 'done' : 'running',
      progress: Math.round(p * 100) / 100,
      log: lines.slice(0, shown),
    };
  }

  /* wifi scan (#45) */
  const wifiAll = () =>
    wifi.radios(rt.wirelessStatus(ctx()), (ifname) => rt.iwinfo(ctx(), ifname)?.channel ?? null);
  function wifiRadios(name: string, radio?: string): Result<wifi.MockRadio[]> {
    if (radio && !/^[A-Za-z0-9_]{1,32}$/.test(radio))
      return err('invalid', 'radio must be a radio section name', {
        call: name,
        fields: { radio: 'bad-name' },
      });
    const all = wifiAll();
    if (!radio) return ok(all);
    const one = all.filter((r) => r.name === radio);
    return one.length
      ? ok(one)
      : err('not-found', `radio ${radio} not found`, { call: name, code: 4, fields: { radio: 'not-found' } });
  }
  const wifiScan = (r: wifi.MockRadio, t: number, force: boolean) =>
    wifi.scanRadio(r, (state.wifiScans ??= {}), t, force, scanFixture);
  /** The simulated scan time, only when some radio would really be scanned. */
  function wifiDelay(radio: string | undefined, force: boolean): number {
    const base = opts.latency ?? 0;
    if (!opts.scanLatency) return base;
    const t = now();
    const scans = { ...(state.wifiScans ?? {}) };
    const any = wifiAll()
      .filter((r) => !radio || r.name === radio)
      .some((r) => {
        const v = wifi.scanRadio(r, scans, t, force, () => []);
        return !v.cached && !v.skipped;
      });
    return base + (any ? opts.scanLatency : 0);
  }

  /* channel plan (#356) */
  function wifiPlan(t: number) {
    const cfg = running();
    const host = Object.values(cfg.system ?? {}).find((x) => x['.type'] === 'system')?.hostname;
    const radios = wifiAll().map((r) => ({
      ...r,
      power: r.ifname ? rt.iwinfo(ctx(), r.ifname)?.txpower : undefined,
    }));
    return planMock.plan(
      (state.wifiPlan ??= {}),
      { name: String(host ?? 'OpenWrt'), radios },
      state.wifiSync?.peers ?? [],
      t,
    );
  }

  /* traffic (#41) */
  const trafficSource = () => (state.installed.nlbwmon ? 'nlbwmon' : 'nft');
  function trafficSettings(t: number): TrafficSettings {
    const now = Math.floor(t / 1000);
    const persist = state.trafficPersist ?? true;
    return {
      persist,
      save_interval: 3600,
      db: '/etc/orbo/traffic.json',
      // Saved at the top of every hour while on.
      ...(persist ? { saved_at: now - (now % 3600) } : {}),
      source: trafficSource(),
      nlbwmon: !!state.installed.nlbwmon,
      cron: true,
      last_sample: now - (now % 60),
    };
  }

  const demo: DemoControls = {
    reset() {
      state = freshState(clock.now(), seed);
      useDevice(undefined);
      save();
    },
    expireSession() {
      if (state.session) state.session.expiresAt = now();
      save();
    },
    failNextApply(check) {
      state.apply.failNext = check;
      save();
    },
    downBeforeApply(...checks) {
      state.apply.downNext = checks;
      save();
    },
    applyFromOtherSession(changes = 1, timeout) {
      const t = now();
      machine.tick(state.apply, t);
      const done = machine.foreignApply(state.apply, t, changes, timeout);
      save();
      return done;
    },
    fastForward(seconds) {
      state.skew += seconds * 1000;
      save();
    },
    now,
    wanRate: () => rt.wanRate(ctx()),
    state: () => JSON.parse(JSON.stringify(state)) as MockState,
    firstRun() {
      state.wizard = { passwordSet: false, ssh: { key_only: false, keys: [] } };
      const main = state.committed.orbo?.main;
      if (main) main.configured = '0';
      save();
    },
    meshScenario() {
      state.installed.mesh = true;
      const o = new wz.Ops(state.committed);
      meshMock.hostOps(o, state.committed, true, {
        radio: 'radio1',
        meshId: 'orbo-7c3e91a2',
        key: '4f1d0b6e9a2c58e7d3b1a0f96c4e2d18',
        wnm: true,
      });
      state.committed = replay(state.committed, [{ ops: o.ops }]);
      state.meshPeers = meshMock.SCENARIO_PEERS.map((p) => ({ ...p }));
      save();
    },
    switchScenario({ ports = 52, setUp = true } = {}) {
      const fresh = freshState(clock.now(), seed);
      const device = { ports };
      useDevice(device);
      const stock = switchConfigs(fresh.committed, device);
      state = {
        ...fresh,
        session: state.session,
        sessionSeq: state.sessionSeq,
        device,
        committed: stock,
        installed: Object.fromEntries(Object.keys(fresh.installed).map((f) => [f, false])),
      };
      if (setUp) {
        const o = new wz.Ops(stock);
        sw.vlanOps(o, stock, switchRoles());
        meshMock.satelliteOps(o, stock, true, { ap: true, role: 'switch', side: [] });
        state.committed = replay(stock, [{ ops: o.ops }]);
      } else {
        state.wizard = { passwordSet: false, ssh: { key_only: false, keys: [] } };
        if (stock.orbo?.main) stock.orbo.main.configured = '0';
      }
      save();
    },
  };

  /* ── v0.2 First run ─────────────────────────────────────────────────── */

  const busyApply = () => state.apply.phase === 'confirming' || state.apply.phase === 'rolling-back';

  /* vpn (#54): stage a VPN change set (nothing to do → the current status), as orbo-vpn.uc does. */
  function vpnStage(name: string, label: string, ops: ChangeOp[], t: number): Result<ApplyStatus> {
    if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
    if (ops.length) {
      const e = stageSet(name, ops, label);
      if (e) return e;
    }
    return status(t);
  }
  /** bridge mode (#232): the Wi-Fi uplink's address while it is connected (running config). */
  const wwanAddress = () =>
    running().wireless?.wwan ? { address: WWAN_UPLINK.ip, mask: WWAN_UPLINK.mask } : undefined;
  const planCtx = (): wz.PlanContext => ({
    cfg: current(),
    passwordSet: state.wizard.passwordSet,
    relayd: !!state.installed.relayd, // bridge mode (#232)
    has: (f) => !!state.installed[f], // Free (#425)
    meshWpad: !!state.installed.mesh, // mesh (#250)
    vxlan: !!state.installed.vxlan, // mesh networks (#367)
    doh: !!state.installed.doh, // router packages (#403)
    ...(wwanAddress() ? { wwan: wwanAddress() } : {}),
  });

  /** Stage `ops` as one change set, like `orbo.apply stage`. Null when staged. */
  function stageSet(name: string, ops: ChangeOp[], label: string): Result<never> | null {
    const cur = current();
    const r = stageOps(cur, ops, (config, type) => freshAnonName(cur[config], type, state.anonCounter++));
    if (!r.ok)
      return err('invalid', 'Validation failed, nothing was staged', { call: name, fields: r.fields });
    const e = machine.stage(state.apply, { label, ops: r.ops }, state.committed);
    return e ? toError(e, name) : null;
  }

  /* dns (#56) */
  const dnsCtx = (t: number): dnsMock.DnsMockCtx => ({
    running: running(),
    view: current(),
    now: Math.floor(t / 1000),
    start: Math.floor(state.start / 1000),
    doh: !!state.installed.doh, // router packages (#403)
    ...(state.dnsUpdatedAt !== undefined ? { updatedAt: Math.floor(state.dnsUpdatedAt / 1000) } : {}),
  });
  /** Stage a DNS change set (label "DNS") like orbo.dns does through orbo.apply. */
  function dnsStage(
    name: string,
    build: (cfg: Configs) => { ok: true; ops: ChangeOp[] } | { ok: false; fields: Record<string, string> },
  ) {
    return call<ApplyStatus>(name, (t) => {
      const r = build(current());
      if (!r.ok)
        return err('invalid', 'invalid DNS settings, nothing was staged', { call: name, fields: r.fields });
      if (!r.ops.length) return status(t);
      if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
      const e = stageSet(name, r.ops, dnsMock.DNS_LABEL);
      return e ?? status(t);
    });
  }

  /* device approval (#358): the list follows the running config, as the router's sync does. */
  function approvalStatus() {
    const st = (state.approval ??= {});
    approvalMock.sync(st, approvalMock.enabled(running().orbo), () =>
      clients.list(ctx(), state.clientNames ?? {}, state.clientAps ?? {}),
    );
    return approvalMock.status(st, running());
  }
  function approvalMark() {
    const { active } = approvalStatus();
    return <T extends Client>(c: T) => approvalMock.mark(c, state.approval ?? {}, active);
  }
  function approvalChange(name: string, raw: unknown, approve: boolean): R<ApprovalStatus> {
    return call<ApprovalStatus>(name, () => {
      const mac = clients.normMac(raw);
      if (!mac)
        return err('invalid', 'mac must be a MAC address', {
          call: name,
          fields: { mac: raw ? 'bad-value' : 'required' },
        });
      if (!approvalStatus().active)
        return err('conflict', 'the list of approved devices is missing or damaged', { call: name });
      const st = state.approval!;
      const rest = (st.approved ?? []).filter((m) => m !== mac);
      if (!approve && !rest.length)
        return err('invalid', 'the last approved device cannot be removed', {
          call: name,
          fields: { mac: 'last' },
        });
      st.approved = approve ? [...rest, mac] : rest;
      return ok(approvalStatus());
    });
  }

  /* parental (#58): validate, build ops on the session view, stage as one labelled change set. */
  function parentalStage(
    name: string,
    check: () => Record<string, string> | null,
    build: (raw: UciConfig, t: number) => pc.Built,
  ): R<ApplyStatus> {
    return call<ApplyStatus>(name, (t) => {
      const bad = check();
      if (bad)
        return err('invalid', 'Invalid parental change, nothing was staged', { call: name, fields: bad });
      const [ops, label] = build(current()[pc.CONFIG] ?? {}, t);
      if (!ops)
        return err('invalid', 'Invalid parental change, nothing was staged', { call: name, fields: label });
      if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
      if (ops.length) {
        const e = stageSet(name, ops, label);
        if (e) return e;
      }
      return status(t);
    });
  }
  function parentalStatus(t: number): ParentalStatus {
    const sys = Object.values(running().system ?? {}).find((x) => x['.type'] === 'system');
    const tz = typeof sys?.timezone === 'string' ? sys.timezone : 'UTC0';
    return pc.status(running()[pc.CONFIG], Math.floor(t / 1000), tz);
  }
  /* family (#263): pauseGroup / resumeGroup write the committed config directly. */
  function parentalDirect(name: string, pause: boolean, group: string, minutes?: number): R<ParentalStatus> {
    return call<ParentalStatus>(name, (t) => {
      const a = parentalTarget({ group }, pause ? minutes : undefined);
      const raw = state.committed[pc.CONFIG] ?? {};
      const bad = pc.checkTarget(a, pause);
      const [ops, fields] = bad ? [null, bad] : pc.pauseOps(raw, a, pause, Math.floor(t / 1000));
      if (!ops) return err('invalid', 'Invalid target, nothing changed', { call: name, fields });
      if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
      state.committed = replay(state.committed, [{ ops }]);
      return ok(parentalStatus(t));
    });
  }
  const parentalTarget = (t: Partial<ParentalTarget> | undefined, minutes?: number) => ({
    ...(t?.group ? { group: t.group } : {}),
    ...(t?.mac ? { mac: t.mac } : {}),
    ...(minutes !== undefined && minutes !== 0 ? { minutes } : {}),
  });

  function validation(plan: WizardPlan): WizardValidation {
    const { errors, warnings } = wz.validatePlan(plan, planCtx());
    const out: WizardValidation = { valid: errors.length === 0, errors, warnings, changes: [] };
    if (errors.length) return out;
    const cur = current();
    const ops = wz.planOps(plan, cur, planCtx());
    if (ops.length) {
      let n = state.anonCounter;
      const r = stageOps(cur, ops, (config, type) => freshAnonName(cur[config], type, n++));
      if (!r.ok) {
        out.valid = false;
        out.errors = Object.entries(r.fields).map(([k, code]) => wz.uciIssue(k, code));
        return out;
      }
      out.changes = changesOf([{ label: wz.WIZARD_LABEL, ops: r.ops }]);
    }
    const reconnect = wz.reconnectOf(plan, warnings, planCtx());
    if (reconnect) out.reconnect = reconnect;
    return out;
  }

  /** switch mode (#401): the ports, with their counters. */
  function portsNow() {
    const devices = rt.devices(ctx());
    return wz.portList(current(), (d) => {
      const s = devices[d]?.statistics;
      return s && { rx_bytes: s.rx_bytes, tx_bytes: s.tx_bytes };
    });
  }

  /* router packages (#403) */
  function want(ids: FeatureId[], reason: 'setup' | 'upgrade', t: number): void {
    const missing = ids.filter((id) => !state.installed[id]);
    if (!missing.length) {
      delete state.wanted;
      return;
    }
    state.wanted = { features: missing, reason };
    for (const id of missing)
      if (
        !Object.entries(state.jobs).some(([j, x]) => x.feature === id && jobView(j, t)?.state === 'running')
      )
        state.jobs[`job-${++state.jobSeq}`] = { feature: id, startedAt: t };
  }

  function wantedView(t: number): WantedPackages {
    // Finish jobs that ran out while nobody polled.
    const jobs = Object.keys(state.jobs).map((id) => ({ id: state.jobs[id]!.feature, job: jobView(id, t) }));
    if (state.installed.doh && state.committed.orbo?.dns?.doh_pending) {
      delete state.committed.orbo.dns.doh_pending;
      const sec = Object.values(state.committed.dhcp ?? {}).find((s) => s['.type'] === 'dnsmasq');
      if (sec) Object.assign(sec, { noresolv: '1', server: [...wz.ENCRYPTED_DNS] });
    }
    const w = state.wanted;
    const left = w?.features.filter((id) => !state.installed[id]) ?? [];
    if (!w || !left.length) {
      delete state.wanted;
      return { features: [], state: 'none' };
    }
    const job = jobs.find((j) => j.id === left[0] && j.job?.state === 'running')?.job;
    return {
      features: left,
      reason: w.reason,
      state: job ? 'installing' : 'waiting',
      ...(job ? { job } : {}),
    };
  }

  function wizardStatus(): WizardStatus {
    // The demo's radios can all join an upstream Wi-Fi and broadcast at once.
    const radios = wz.radiosOf(running()).map((r) => ({ ...r, ap_sta: true }));
    const steps: WizardStepId[] = [
      'welcome',
      'admin',
      'ports',
      'internet',
      'lan',
      'wifi',
      'system',
      'review',
    ];
    // switch mode (#401): on, or proposed.
    const isSw = sw.isSwitch(running()) || (meshMock.roleOf(running()) === 'off' && sw.proposed(running()));
    const main = state.committed.orbo?.main;
    return {
      configured: main ? main.configured === '1' : state.wizard.passwordSet,
      password_set: state.wizard.passwordSet,
      steps: steps.filter(
        (s) => (s !== 'wifi' || radios.length > 0) && !(isSw && (s === 'internet' || s === 'lan')),
      ),
      ...(isSw ? { switch: true } : {}),
      radios,
      pending: !!state.wizard.held,
      ...(state.wizard.finishedAt ? { finished_at: Math.floor(state.wizard.finishedAt / 1000) } : {}),
    };
  }

  save();

  return {
    kind: 'mock',
    demo,

    session: {
      login: (username, password, opts) =>
        call<Session>(
          'session.login',
          (t) => {
            // accounts (#257): root with any password but `wrong`; the other accounts with their own.
            const other = accounts().find((a) => a.username === username);
            const role: acc.Role | null =
              username === 'root' ? 'admin' : other && other.password === password ? other.role : null;
            if (!role || !password || password === WRONG_PASSWORD)
              return err('permission-denied', 'Access denied', { call: 'session.login', code: -32002 });
            const timeout = opts?.timeout ?? SESSION_TIMEOUT;
            const code = !!state.twostep?.users[username];
            state.session = { id: sessionId(), username, role, code, timeout, expiresAt: t + timeout * 1000 };
            return ok({
              ubus_rpc_session: state.session.id,
              timeout,
              expires: timeout,
              data: { username },
              acls: code ? acc.ACL_BEFORE_CODE : acc.aclFor(role),
            });
          },
          { auth: false },
        ),
      logout: () =>
        call(
          'session.logout',
          () => {
            state.session = null;
            return ok(undefined);
          },
          { auth: false },
        ),
      async resume() {
        if (!state.session) return ok(false);
        const r = await call('session.resume', () => ok(true));
        if (!r.ok)
          return r.error.kind === 'session-expired' || r.error.kind === 'permission-denied' ? ok(false) : r;
        return r;
      },
      onExpired(handler) {
        expiredHandlers.add(handler);
      },
      acl: () =>
        call('session.acl', () =>
          ok(state.session?.code ? acc.ACL_BEFORE_CODE : acc.aclFor(state.session?.role ?? 'admin')),
        ), // accounts (#257), two-step (#395)
    },

    system: {
      board: () => call('system.board', () => ok(rt.board(ctx()))),
      info: () => call('system.info', () => ok(rt.systemInfo(ctx()))),
      reboot: () =>
        call('system.reboot', (t) => {
          machine.interrupt(state.apply, t);
          state.rebootUntil = t + REBOOT_SECONDS * 1000;
          state.bootAt = state.rebootUntil;
          // rpcd sessions do not survive a reboot.
          if (state.session) state.session.expiresAt = t;
          return ok(undefined);
        }),
    },

    uci: {
      get: (config) => call('uci.get', () => found('uci.get', current()[config], `Config "${config}"`)),
      section: (config, section) =>
        call('uci.section', () =>
          found('uci.section', current()[config]?.[section], `Section "${config}.${section}"`),
        ),
    },

    apply: {
      stage: (ops, label) =>
        call<ApplyStatus>('orbo.apply.stage', (t) => {
          if (state.apply.phase === 'confirming' || state.apply.phase === 'rolling-back')
            return err('conflict', 'a change set is waiting for confirmation', {
              call: 'orbo.apply.stage',
            });
          const cur = current();
          const r = stageOps(cur, ops, (config, type) =>
            freshAnonName(cur[config], type, state.anonCounter++),
          );
          if (!r.ok)
            return err('invalid', 'Validation failed, nothing was staged', {
              call: 'orbo.apply.stage',
              fields: r.fields,
            });
          const set: ChangeSet = label ? { label, ops: r.ops } : { ops: r.ops };
          const e = machine.stage(state.apply, set, state.committed);
          return e ? toError(e, 'orbo.apply.stage') : status(t);
        }),
      diff: () =>
        call('orbo.apply.diff', () =>
          ok(
            // vpn (#54): like router/lib/orbo/safeapply.uc, diff never shows WireGuard keys.
            changesOf(state.apply.sets).map((c) =>
              c.config === 'network' &&
              ['private_key', 'preshared_key', 'sendopts', 'secretopts'].includes(c.option ?? '') &&
              c.value !== undefined
                ? { ...c, value: '(hidden)' }
                : c,
            ),
          ),
        ),
      discard: () => step('orbo.apply.discard', () => machine.discard(state.apply)),
      apply: (timeout) =>
        step('orbo.apply.apply', (t) => {
          // backups (#255): like orbo-apply.uc, a copy of the committed configs just before applying.
          if (state.apply.sets.length && !busyApply() && bkMock.settingsOf(bkSt()).before_apply) {
            const labels = [...new Set(state.apply.sets.map((x) => x.label).filter(Boolean))].slice(0, 5);
            const copy = bkMock.take(bkSt(), bkCtx(t), state.committed, 'apply', labels.join(', '));
            histSt().backup = copy?.id; // change history (#399)
          }
          return machine.apply(state.apply, t, timeout);
        }),
      status: () => call<ApplyStatus>('orbo.apply.status', status),
      keep: () =>
        step('orbo.apply.keep', (t) =>
          machine.keep(state.apply, t, (sets) => {
            const before = state.committed;
            state.committed = replay(state.committed, sets);
            // change history (#399)
            histMock.record(histSt(), before, state.committed, sets, state.session?.username ?? 'root', t);
          }),
        ),
      revert: () => step('orbo.apply.revert', (t) => machine.revert(state.apply, t)),
      // reconnect token (#237): like router/lib/orbo/reconnect.uc (single use, expires with the countdown).
      reconnectToken: () =>
        call('orbo.apply.reconnectToken', (t) => {
          const a = state.apply;
          if (a.phase !== 'confirming' || a.foreign || a.appliedAt === undefined)
            return err('conflict', 'nothing is waiting for confirmation', {
              call: 'orbo.apply.reconnectToken',
            });
          state.sessionSeq++;
          const token = sessionId();
          state.reconnect = { token, appliedAt: a.appliedAt, fails: 0 };
          return ok({
            token,
            expires_in: Math.max(0, Math.round(a.appliedAt / 1000 + (a.timeout ?? 60) - t / 1000)),
          });
        }),
      reconnect: (token, action) =>
        call<ApplyStatus>(
          'orbo.apply.reconnect',
          (t) => {
            const name = 'orbo.apply.reconnect';
            const r = state.reconnect;
            const a = state.apply;
            const valid = !!r && a.phase === 'confirming' && !a.foreign && r.appliedAt === a.appliedAt;
            if (!valid || r.token !== token) {
              if (valid && ++r.fails >= 5) delete state.reconnect;
              else if (!valid) delete state.reconnect;
              return err('permission-denied', 'reconnect token refused', {
                call: name,
                fields: { token: 'invalid' },
              });
            }
            delete state.reconnect;
            const e =
              action === 'keep'
                ? machine.keep(a, t, (sets) => {
                    state.committed = replay(state.committed, sets);
                  })
                : machine.revert(a, t);
            return e ? toError(e, name) : status(t);
          },
          { auth: false },
        ),
    },

    network: {
      interfaces: () => call('network.interface.dump', () => ok(rt.interfaces(ctx()))),
      devices: () => call('network.device.status', () => ok(rt.devices(ctx()))),
    },

    wireless: {
      status: () => call('network.wireless.status', () => ok(rt.wirelessStatus(ctx()))),
      info: (device) =>
        call('iwinfo.info', () => found('iwinfo.info', rt.iwinfo(ctx(), device), `Device "${device}"`)),
      stations: (device) =>
        call('iwinfo.assoclist', () =>
          found('iwinfo.assoclist', rt.stations(ctx(), device), `Device "${device}"`),
        ),
    },

    // wifi scan (#45): like router/ucode/orbo-wifi.uc, see ./wifi.ts.
    wifi: {
      scan: (radio, o) =>
        call(
          'orbo.wifi.scan',
          (t) => {
            const r = wifiRadios('orbo.wifi.scan', radio);
            return r.ok ? ok(r.data.map((x) => wifiScan(x, t, !!o?.force))) : r;
          },
          { delay: wifiDelay(radio, !!o?.force) },
        ),
      advise: (radio, o) =>
        call(
          'orbo.wifi.advise',
          (t) => {
            const r = wifiRadios('orbo.wifi.advise', radio);
            return r.ok ? ok(r.data.map((x) => wifi.advise(x, wifiScan(x, t, !!o?.force)))) : r;
          },
          { delay: wifiDelay(radio, !!o?.force) },
        ),
      // Wi-Fi quality per device (#355): see mock/wifiquality.ts.
      quality: () =>
        call('orbo.wifi.quality', (t) => {
          const now = Math.floor(t / 1000);
          return ok({ now, step: wifiQuality.STEP, devices: wifiQuality.list(clients.list(ctx(), {}), now) });
        }),
      qualityOf: (raw) =>
        call('orbo.wifi.quality', (t) => {
          const now = Math.floor(t / 1000);
          const mac = clients.normMac(raw);
          if (!mac)
            return err('invalid', 'mac must be a MAC address', {
              call: 'orbo.wifi.quality',
              fields: { mac: 'bad-value' },
            });
          const c = clients.list(ctx(), {}).find((x) => x.mac === mac);
          return ok({
            now,
            step: wifiQuality.STEP,
            device: c ? wifiQuality.history(c, now, state.wifiSync?.peers?.[0]?.name) : null,
          });
        }),
    },

    /* logs (#62) */
    logs: {
      read: (lines) => call('log.read', (t) => ok(logsMock.read(t, state.seed, lines))),
    },

    /* settings (#64): the root password and SSH live in the wizard's state (orbo.wizard finish). */
    admin: {
      status: () => call('orbo.admin.status', () => ok(adminStatus())),
      setPassword: (pw) =>
        call('orbo.admin.setPassword', (t) => {
          const name = 'orbo.admin.setPassword';
          const bad = (code: string) =>
            err('invalid', `password ${code}`, { call: name, code: 2, fields: { password: code } });
          if (typeof pw !== 'string' || !pw) return bad('required');
          if (/[\n\r\0]/.test(pw)) return bad('bad-value');
          if (pw.length > 256) return bad('too-long');
          if ([...pw].length < 10) return bad('too-short');
          state.wizard.passwordSet = true;
          state.wizard.passwordChangedAt = t;
          return ok(adminStatus());
        }),
      setSsh: (keyOnly) =>
        call('orbo.admin.setSsh', () => {
          if (keyOnly && !state.wizard.ssh.keys.length)
            return err('invalid', 'add an SSH key first', {
              call: 'orbo.admin.setSsh',
              code: 2,
              fields: { key_only: 'no-key' },
            });
          state.wizard.ssh.key_only = keyOnly;
          return ok(adminStatus());
        }),
    },

    hosts: {
      leases: () => call('luci-rpc.getDHCPLeases', () => ok(rt.leases(ctx()))),
      hints: () => call('luci-rpc.getHostHints', () => ok(rt.hints(ctx()))),
    },

    // clients (#40)
    clients: (() => {
      const names = () => (state.clientNames ??= {});
      const marks = () => state.clientAps ?? {}; // access points (#346)
      const badMac = (name: string, mac: unknown) =>
        err('invalid', 'mac must be a MAC address', {
          call: name,
          fields: { mac: mac === undefined || mac === null || mac === '' ? 'required' : 'bad-value' },
        });
      /** Stage a plan like `orbo.clients` does: through safe apply, same ops and labels. */
      const stagePlan = (
        name: string,
        rawMac: unknown,
        plan: (mac: string) => clients.Plan,
        label?: string,
      ) =>
        call<ApplyStatus>(name, (t) => {
          const mac = clients.normMac(rawMac);
          if (!mac) return badMac(name, rawMac);
          const p = plan(mac);
          if ('fields' in p) return err('invalid', 'invalid request', { call: name, fields: p.fields });
          if (state.apply.phase === 'confirming' || state.apply.phase === 'rolling-back')
            return err('conflict', 'a change set is waiting for confirmation', { call: name });
          const cur = current();
          const r = stageOps(cur, p.ops, (config, type) =>
            freshAnonName(cur[config], type, state.anonCounter++),
          );
          if (!r.ok)
            return err('invalid', 'Validation failed, nothing was staged', { call: name, fields: r.fields });
          const e = machine.stage(state.apply, { label: label || p.label, ops: r.ops }, state.committed);
          return e ? toError(e, name) : status(t);
        });
      return {
        list: () =>
          call('orbo.clients.list', () => ok(clients.list(ctx(), names(), marks()).map(approvalMark()))),
        get: (rawMac) =>
          call('orbo.clients.get', () => {
            const mac = clients.normMac(rawMac);
            if (!mac) return badMac('orbo.clients.get', rawMac);
            const d = clients.detail(ctx(), names(), mac, marks());
            return found('orbo.clients.get', d && approvalMark()(d), `Client ${mac}`);
          }),
        rename: (rawMac, name) =>
          call('orbo.clients.rename', () => {
            const mac = clients.normMac(rawMac);
            if (!mac) return badMac('orbo.clients.rename', rawMac);
            const bad = clients.checkName(name);
            if (bad)
              return err('invalid', 'invalid name', { call: 'orbo.clients.rename', fields: { name: bad } });
            names()[mac] = name.trim() || null;
            const c = clients.list(ctx(), names(), marks()).find((x) => x.mac === mac);
            return found('orbo.clients.rename', c, `Client ${mac}`);
          }),
        setFixedIp: (mac, ip, label) =>
          stagePlan('orbo.clients.setFixedIp', mac, (m) => clients.fixedIpPlan(ctx(), names(), m, ip), label),
        block: (mac, label) =>
          stagePlan('orbo.clients.block', mac, (m) => clients.blockPlan(ctx(), names(), m), label),
        unblock: (mac, label) =>
          stagePlan('orbo.clients.unblock', mac, (m) => clients.unblockPlan(ctx(), names(), m), label),
        setLimits: (mac, { down = 0, up = 0 }, label) =>
          stagePlan(
            'orbo.clients.setLimits',
            mac,
            (m) => clients.limitPlan(ctx(), names(), m, Math.round(down), Math.round(up)),
            label,
          ),
        wake: (rawMac) =>
          call('orbo.clients.wake', () => {
            const mac = clients.normMac(rawMac);
            if (!mac) return badMac('orbo.clients.wake', rawMac);
            const w = clients.wakeTarget(ctx(), names(), mac);
            if (!w)
              return err('invalid', 'no network to send the packet on', {
                call: 'orbo.clients.wake',
                fields: { mac: 'no-network' },
              });
            return ok({ sent: true as const, mac, ...w, port: 9 });
          }),
        // access points (#346)
        setAccessPoint: (rawMac, ap) =>
          call('orbo.clients.setAccessPoint', () => {
            const mac = clients.normMac(rawMac);
            if (!mac) return badMac('orbo.clients.setAccessPoint', rawMac);
            if (ap !== null && typeof ap !== 'boolean')
              return err('invalid', 'ap must be true or false', {
                call: 'orbo.clients.setAccessPoint',
                fields: { ap: 'bad-value' },
              });
            const m = (state.clientAps ??= {});
            if (ap === null) delete m[mac];
            else m[mac] = ap;
            const c = clients.list(ctx(), names(), marks()).find((x) => x.mac === mac);
            return found('orbo.clients.setAccessPoint', c, `Client ${mac}`);
          }),
      };
    })(),
    // /clients (#40)

    features: {
      list: () =>
        call('orbo.packages.features', (t) => {
          // Finish jobs that ran out while nobody polled.
          Object.keys(state.jobs).forEach((id) => jobView(id, t));
          return ok(FEATURES.map(({ version: _v, ...f }) => ({ ...f, installed: !!state.installed[f.id] })));
        }),
      install: (id) =>
        call('orbo.packages.install', (t) => {
          if (!FEATURES.some((f) => f.id === id))
            return err('invalid', `Unknown feature "${id}"`, {
              call: 'orbo.packages.install',
              fields: { feature: 'unknown' },
            });
          const running = Object.entries(state.jobs).find(
            ([jid, j]) => j.feature === id && jobView(jid, t)?.state === 'running',
          );
          if (running) return ok(jobView(running[0], t)!);
          const jid = `job-${++state.jobSeq}`;
          state.jobs[jid] = { feature: id, startedAt: t, ...(state.installed[id] ? { noop: true } : {}) };
          return ok(jobView(jid, t)!);
        }),
      job: (id) => call('orbo.packages.job', (t) => found('orbo.packages.job', anyJob(id, t), `Job "${id}"`)),
    },

    /* packages (#68) */
    packages: {
      status: () =>
        call('orbo.packages.status', (t) => {
          const st = pkSt();
          const last = st.jobs[st.jobs.length - 1];
          return ok(
            pk.status(st, state.installed, state.start, last && pk.jobView(st, last, t, state.installed)),
          );
        }),
      list: (o) =>
        call('orbo.packages.list', () => {
          const name = 'orbo.packages.list';
          const filter = o?.filter ?? 'installed';
          const q = (o?.query ?? '').trim().toLowerCase();
          const offset = o?.offset ?? 0;
          const limit = o?.limit ?? 50;
          if (!['installed', 'upgradable', 'available'].includes(filter))
            return err('invalid', 'bad filter', { call: name, code: 2, fields: { filter: 'bad-value' } });
          if (!Number.isInteger(limit) || limit < 1 || limit > 200)
            return err('invalid', 'bad limit', { call: name, code: 2, fields: { limit: 'out-of-range' } });
          let list;
          if (filter === 'available') {
            if (q.length < 2)
              return err('invalid', 'search needs at least 2 characters', {
                call: name,
                code: 2,
                fields: { query: 'required' },
              });
            list = pk.search(pkSt(), state.installed, q);
          } else {
            list = pk
              .installedInfos(pkSt(), state.installed)
              .filter((x) => filter === 'installed' || x.new_version)
              .filter((x) => !q || x.name.includes(q) || (x.description ?? '').toLowerCase().includes(q));
          }
          return ok({ total: list.length, packages: list.slice(offset, offset + limit) });
        }),
      add: (names) =>
        call('orbo.packages.add', (t) =>
          pkStart('orbo.packages.add', t, 'add', names, () => pk.addIssue(pkSt(), state.installed, names)),
        ),
      remove: (names) =>
        call('orbo.packages.remove', (t) =>
          pkStart('orbo.packages.remove', t, 'remove', names, () =>
            pk.removeIssue(pkSt(), state.installed, names),
          ),
        ),
      upgrade: (names) =>
        call('orbo.packages.upgrade', (t) =>
          pkStart('orbo.packages.upgrade', t, 'upgrade', names ?? [], () => null, true),
        ),
      update: () =>
        call('orbo.packages.update', (t) =>
          pkStart('orbo.packages.update', t, 'update', [], () => null, true),
        ),
      // install space (#210)
      estimate: (target) =>
        call('orbo.packages.estimate', () => {
          const name = 'orbo.packages.estimate';
          let names: string[];
          let extra: Record<string, number> = {};
          if ('feature' in target) {
            const f = FEATURES.find((x) => x.id === target.feature);
            if (!f)
              return err('invalid', `Unknown feature "${target.feature}"`, {
                call: name,
                code: 2,
                fields: { feature: 'unknown' },
              });
            names = f.packages;
            // A feature package outside the demo catalogue (miniupnpd-nftables): the feature's size.
            if (state.installed[f.id]) names = [];
            else if (f.packages.length === 1) extra = { [f.packages[0]!]: f.installed_size ?? 0 };
          } else {
            const bad = pk.namesIssue(target.packages);
            if (bad) return err(bad.kind, bad.message, { call: name, code: 2, fields: bad.fields ?? {} });
            names = target.packages;
          }
          const e = pk.estimate(pkSt(), state.installed, names, extra);
          if ('fits' in e) return ok(e);
          return err(e.kind, e.message, { call: name, code: 2, ...(e.fields ? { fields: e.fields } : {}) });
        }),
      job: (id) => call('orbo.packages.job', (t) => found('orbo.packages.job', anyJob(id, t), `Job "${id}"`)),
      // router packages (#403)
      wanted: () => call('orbo.packages.wanted', (t) => ok(wantedView(t))),
      want: (features) =>
        call('orbo.packages.want', (t) => {
          const i = features.findIndex((id) => !FEATURES.some((f) => f.id === id));
          if (i >= 0)
            return err('invalid', `Unknown feature "${features[i]}"`, {
              call: 'orbo.packages.want',
              fields: { [`features.${i}`]: 'unknown' },
            });
          want(features, 'setup', t);
          return ok(wantedView(t));
        }),
      // self-update (#225)
      self: () =>
        call('orbo.packages.self', (t) => {
          const st = pkSt();
          const last = st.jobs[st.jobs.length - 1];
          return ok(pk.selfView(st, state.start, last && pk.jobView(st, last, t, state.installed)));
        }),
    },

    // events (#63)
    events: {
      list: (filter) =>
        call('orbo.events.list', () => {
          const q = ev.eventQuery(filter);
          return 'kind' in q ? toError(q, 'orbo.events.list') : ok(ev.selectEvents(allEvents(), q));
        }),
      summary: (since) =>
        call('orbo.events.summary', (t) => {
          if (since !== undefined && since !== 0 && (!Number.isInteger(since) || since < 0))
            return err('invalid', 'invalid since', {
              call: 'orbo.events.summary',
              fields: { since: 'bad-value' },
            });
          return ok(ev.summarize(allEvents(), since || Math.floor(t / 1000) - ev.SUMMARY_WINDOW));
        }),
    },

    // v0.2 First run ─────────────────────────────────────────────────────

    wizard: {
      status: () => call('orbo.wizard.status', () => ok(wizardStatus())),
      defaults: () => call('orbo.wizard.defaults', () => ok(wz.defaultsOf(current(), state.wizard.ssh))),
      timezones: () => call('orbo.wizard.timezones', () => ok(TIMEZONES)),
      validate: (plan) =>
        call('orbo.wizard.validate', () => {
          if (!plan || typeof plan !== 'object')
            return err('invalid', 'plan must be an object', {
              call: 'orbo.wizard.validate',
              fields: { plan: 'required' },
            });
          return ok(validation(plan));
        }),
      stage: (plan) =>
        call<ApplyStatus>('orbo.wizard.stage', (t) => {
          const name = 'orbo.wizard.stage';
          if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
          const v = validation(plan);
          if (!v.valid)
            return err('invalid', 'The plan has errors, nothing was staged', {
              call: name,
              fields: wz.fieldsOf(v.errors),
            });
          // The wizard's change set replaces whatever this session had staged.
          if (state.apply.phase === 'staged') machine.discard(state.apply);
          const ops = wz.planOps(plan, current(), planCtx());
          state.wizard.held = {
            admin: plan.admin,
            at: t,
            empty: ops.length === 0,
            features: wz.routerFeatures(plan), // router packages (#403)
          };
          if (ops.length) {
            const e = stageSet(name, ops, wz.WIZARD_LABEL);
            if (e) {
              delete state.wizard.held;
              return e;
            }
          }
          return status(t);
        }),
      finish: () =>
        call('orbo.wizard.finish', (t) => {
          const name = 'orbo.wizard.finish';
          const held = state.wizard.held;
          if (!held) return err('not-found', 'Nothing was staged by the wizard', { call: name, code: 4 });
          const last = state.apply.last;
          const kept =
            state.apply.phase === 'idle' && last?.outcome === 'kept' && last.at >= Math.floor(held.at / 1000);
          if (!held.empty && !kept)
            return err('conflict', 'The wizard change set was not kept', { call: name });
          if (held.admin.password) state.wizard.passwordSet = true;
          if (held.admin.ssh.keys.length) state.wizard.ssh.keys = [...held.admin.ssh.keys];
          state.wizard.ssh.key_only = held.admin.ssh.key_only;
          const main = state.committed.orbo?.main;
          if (main) main.configured = '1';
          state.wizard.finishedAt = t;
          if (held.features?.length) want(held.features, 'setup', t); // router packages (#403)
          delete state.wizard.held;
          return ok(wizardStatus());
        }),
      restore: (archive) =>
        call('orbo.wizard.restore', (t) => {
          const name = 'orbo.wizard.restore';
          let raw = '';
          if (typeof archive !== 'string') {
            // system (#66): the backup uploaded in chunks.
            const up = state.system?.upload;
            if (up?.kind !== 'backup' || up.state !== 'complete')
              return err('invalid', 'No backup uploaded', { call: name, fields: { archive: 'required' } });
            raw = up.head ?? '';
          } else {
            try {
              raw = atob(archive);
            } catch {
              /* not base64 */
            }
          }
          if (raw.length > 512 * 1024)
            return err('invalid', 'Backup too large', { call: name, fields: { archive: 'too-long' } });
          if (raw.charCodeAt(0) !== 0x1f || raw.charCodeAt(1) !== 0x8b)
            return err('invalid', 'Not a backup archive', { call: name, fields: { archive: 'bad-value' } });
          if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
          // The demo cannot unpack a real archive: it "restores" the demo home's identity, with a
          // description so the restore stages something (#245: equal values stage nothing).
          const sys = Object.values(current().system ?? {}).find((s) => s['.type'] === 'system');
          const ops: ChangeOp[] = [
            {
              op: 'set',
              config: 'system',
              section: sys?.['.name'] ?? 'system',
              values: { hostname: 'orbo-home', description: 'Restored from backup' },
            },
            { op: 'set', config: 'orbo', section: 'main', values: { configured: '1' } },
          ];
          const e = stageSet(name, ops, 'Restore from backup');
          if (e) return e;
          return ok({
            configs: ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless'],
            skipped: ['etc/config/luci', 'etc/config/rpcd', 'etc/config/uhttpd'],
            status: machine.status(state.apply, t),
          });
        }),
    },

    ports: {
      // cable health (#393)
      health: () =>
        call('orbo.ports.health', () =>
          ok(cablesMock.view((state.cables ??= cablesMock.demoCables(portsNow())), portsNow())),
        ),
      resetHealth: (device, what) =>
        call('orbo.ports.resetHealth', () => {
          const list = portsNow();
          const port = list.find((p) => p.device === device);
          const name = 'orbo.ports.resetHealth';
          if (!port) return err('not-found', 'no such port', { call: name, fields: { device: 'not-found' } });
          const st = (state.cables ??= cablesMock.demoCables(list));
          if (what === 'speed') {
            if (port.speed) st[device] = port.speed;
            else delete st[device];
          }
          return ok(cablesMock.view(st, list));
        }),
      list: () => call('orbo.ports.list', () => ok(portsNow())),
      getRoles: () =>
        call('orbo.ports.getRoles', () =>
          ok({
            roles: wz.rolesOf(current()),
            suggested: { ...SUGGESTED_ROLES },
            tv: sw.isSwitch(current()) ? undefined : tvMock.service(current(), !!state.installed.igmpproxy), // TV box port (#425)
          }),
        ),
      setRoles: (roles, tv) =>
        call<ApplyStatus>('orbo.ports.setRoles', (t) => {
          const name = 'orbo.ports.setRoles';
          // switch mode (#401)
          if (sw.isSwitch(current())) {
            const bad = sw.validateRoles(roles, { here: wz.requestPort(), uplink: sw.uplinkPort() });
            if (bad)
              return err('invalid', 'Invalid port roles, nothing was staged', { call: name, fields: bad });
            if (busyApply())
              return err('conflict', 'a change set is waiting for confirmation', { call: name });
            const ops = wz.roleOps(roles, current());
            return (ops.length ? stageSet(name, ops, wz.PORTS_LABEL) : null) ?? status(t);
          }
          const fields: Record<string, string> = {};
          const valid: PortRole[] = ['wan', 'wan2', 'lan', 'guest', 'iot', 'tv', 'off'];
          for (const [dev, r] of Object.entries(roles ?? {})) {
            if (!PORTS.some((p) => p.device === dev)) fields[`roles.${dev}`] = 'not-found';
            else if (!valid.includes(r)) fields[`roles.${dev}`] = 'bad-value';
          }
          for (const p of PORTS) if (!(roles ?? {})[p.device]) fields[`roles.${p.device}`] ??= 'required';
          // Repeater mode (#182): no `wan` port is fine with a Wi-Fi uplink, committed or staged.
          if (!Object.values(roles ?? {}).includes('wan') && !wz.hasWwan(current())) fields.roles = 'no-wan';
          const here = wz.requestPort();
          if (here && roles?.[here] === 'off') fields.roles = 'request-port';
          // TV box port (#425)
          const line = tvMock.service(current(), false)?.uplink;
          if (!line || !Object.values(roles ?? {}).includes(line))
            for (const [d, r] of Object.entries(roles ?? {})) if (r === 'tv') fields[`roles.${d}`] = 'no-tv';
          Object.assign(fields, tvMock.errorsOf(tv));
          if (Object.keys(fields).length)
            return err('invalid', 'Invalid port roles, nothing was staged', { call: name, fields });
          if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
          const ops = wz.roleOps(roles, current(), tv);
          if (ops.length) {
            const e = stageSet(name, ops, wz.PORTS_LABEL);
            if (e) return e;
          }
          return status(t);
        }),
    },

    wan: {
      status: () =>
        call('orbo.wan.status', (t) => ok(wz.wanOverview(running(), Math.floor((t - state.start) / 1000)))),
      detect: (device) =>
        call(
          'orbo.wan.detect',
          () => {
            const port = PORTS.find((p) => p.device === device);
            if (!port)
              return err('not-found', `Device "${device}" not found`, { call: 'orbo.wan.detect', code: 4 });
            const carrier = port.speed !== '';
            const up = device === 'wan' ? UPLINKS.wan : device === 'lan1' ? UPLINKS.wan2 : undefined;
            if (!up) return ok({ device, carrier });
            return ok({
              device,
              carrier,
              dhcp: {
                address: up.ip,
                mask: up.mask,
                gateway: up.gateway,
                dns: [...up.dns],
                ...('ip6prefix' in up ? { ipv6_prefix: { ...up.ip6prefix } } : {}),
              },
              suggested: 'dhcp' as const,
            });
          },
          { delay: (opts.latency ?? 0) + (opts.scanLatency ?? 0) },
        ),
      wwanScan: (radio) =>
        call(
          'orbo.wan.wwanScan',
          () => {
            const radios = wz.radiosOf(running());
            const r = radio === undefined ? undefined : radios.find((x) => x.radio === radio);
            if (radio !== undefined && !r)
              return err('not-found', `Radio "${radio}" not found`, { call: 'orbo.wan.wwanScan', code: 4 });
            return ok(
              WWAN_SCAN.filter((n) => !r || n.bands.includes(r.band)).map((n) => ({
                ...n,
                bands: [...n.bands],
                // wwan band (#286)
                ...(n.seen
                  ? { seen: n.seen.filter((x) => !r || x.radio === r.radio).map((x) => ({ ...x })) }
                  : {}),
              })),
            );
          },
          { delay: (opts.latency ?? 0) + (opts.scanLatency ?? 0) },
        ),
      // wwan band (#286)
      wwanInfo: () => call('orbo.wan.wwanInfo', () => ok(wwanLink(running(), WWAN_SCAN))),
      // The open network has a sign-in page (#185); the visit to it is taken as signing in.
      portalCheck: () =>
        call('orbo.wan.portalCheck', (): Result<PortalCheck> => {
          const cfg = running();
          if (!cfg.network?.wwan || !cfg.wireless?.wwan) return ok({ state: 'not-connected' });
          if (cfg.wireless.wwan.encryption !== 'none' || portalSignedIn) return ok({ state: 'online' });
          return ok({ state: 'portal', url: 'http://login.cafelibre.example/welcome' });
        }),
      // sign-in check (#291): the open network fails the health checks until signed in, when it is the
      // only uplink (a repeater); the router then found its sign-in page by itself.
      portalWatch: () =>
        call('orbo.wan.portalWatch', (t): Result<PortalWatch> => {
          const cfg = running();
          const w = cfg.wireless?.wwan;
          const ssid = typeof w?.ssid === 'string' ? w.ssid : undefined;
          if (!cfg.network?.wwan || !w || !ssid) return ok({ failing: false });
          const wired = (['wan', 'wan2'] as const).some(
            (id) => cfg.network?.[id] && !uplinkOff(cfg.network[id]),
          );
          if (w.encryption !== 'none' || portalSignedIn || wired) return ok({ failing: false, ssid });
          const at = Math.floor(t / 1000) - 60;
          return ok({
            failing: true,
            ssid,
            since: at - 60,
            check: { at, state: 'portal', url: 'http://login.cafelibre.example/welcome' },
          });
        }),
      portalOpen: () =>
        call('orbo.wan.portalOpen', () => {
          const cfg = running();
          if (!cfg.network?.wwan || !cfg.wireless?.wwan)
            return err('conflict', 'the Wi-Fi uplink is not connected', {
              call: 'orbo.wan.portalOpen',
              fields: { wwan: 'not-found' },
            });
          portalSignedIn = true;
          return ok({ client: '192.168.1.20', seconds: 600, router: '192.168.1.1' });
        }),
      portalClose: () => call('orbo.wan.portalClose', () => ok({ closed: true })),
      // connection quality (#254): 24 h of minute samples, from the clock.
      quality: () =>
        call('orbo.wan.quality', (t) =>
          ok(
            qualityMock.quality(
              wz.wanOverview(running(), Math.floor((t - state.start) / 1000)),
              state.start,
              t,
            ),
          ),
        ),
      // live view (#308): one ping per target every call, from the clock.
      qualityLive: () =>
        call('orbo.wan.qualityLive', (t) =>
          ok(qualityMock.live(wz.wanOverview(running(), Math.floor((t - state.start) / 1000)), t)),
        ),
      // one uplink (#425): the checks and ops of `orbo.wan setUplink` (router/lib/orbo/wan.uc).
      setUplink: (uplink, label) =>
        call('orbo.wan.setUplink', (t): Result<ApplyStatus> => {
          const name = 'orbo.wan.setUplink';
          const cfg = current();
          if (!cfg.network?.[uplink.interface])
            return err('not-found', `no uplink ${uplink.interface}`, {
              call: name,
              fields: { interface: 'not-found' },
            });
          const fields = uplinkMock.errorsOf(cfg, uplink, (f) => !!state.installed[f]);
          if (Object.keys(fields).length)
            return err('invalid', 'invalid uplink settings, nothing was staged', { call: name, fields });
          if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
          const o = new wz.Ops(cfg);
          uplinkMock.uplinkOps(o, uplink);
          // TV box port (#425): with another provider the TV ports are Home ports again.
          const line = tvMock.service(cfg, false)?.uplink;
          if (line === uplink.interface && tvMock.planned(uplink)) {
            tvMock.tvOps(o, cfg, wz.rolesOf(cfg), tvMock.planned(uplink));
          } else if (line === uplink.interface) {
            const roles = Object.entries(wz.rolesOf(cfg)).map(([d, r]) => [d, r === 'tv' ? 'lan' : r]);
            if (tvMock.portsOf(cfg).length) wz.portOps(o, cfg, Object.fromEntries(roles) as PortRoles);
            tvMock.tvOps(o, cfg, {}, undefined);
          }
          if (o.ops.length) {
            const e = stageSet(name, o.ops, label ?? 'Internet connection');
            if (e) return e;
          }
          return status(t);
        }),
      // bridge mode (#232): the checks and ops of `orbo.wan setBridge` (router/lib/orbo/wan.uc).
      setBridge: (enabled, fallback) =>
        call('orbo.wan.setBridge', (t): Result<BridgeChange> => {
          const name = 'orbo.wan.setBridge';
          const cfg = current();
          const wwan = wwanAddress();
          const fields: Record<string, string> = {};
          if (typeof enabled !== 'boolean') fields.enabled = 'bad-value';
          else if (enabled) {
            if (!state.installed.relayd) fields.relayd = 'not-found';
            if (!wz.hasWwan(cfg)) fields.wwan = 'not-found';
            if (Object.values(wz.rolesOf(cfg)).some((r) => r === 'wan' || r === 'wan2'))
              fields.wan = 'not-allowed';
          }
          if (fallback) {
            const okMask = Number.isInteger(fallback.mask) && fallback.mask >= 16 && fallback.mask <= 30;
            if (!wz.isIpv4(fallback.address)) fields['fallback.address'] = 'bad-value';
            else if (okMask && wwan && bridgeMock.overlapsCidr(fallback, wwan))
              fields['fallback.address'] = 'overlap';
            if (!okMask) fields['fallback.mask'] = 'out-of-range';
          }
          if (Object.keys(fields).length)
            return err('invalid', 'bridge mode cannot be changed, nothing was staged', {
              call: name,
              fields,
            });
          if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
          const fb = fallback ?? bridgeMock.bridgeFallback(wwan);
          const o = new wz.Ops(cfg);
          bridgeMock.bridgeOps(o, cfg, enabled, { fallback: fb });
          if (o.ops.length) {
            const e = stageSet(name, o.ops, bridgeMock.BRIDGE_LABEL[enabled ? 'on' : 'off']);
            if (e) return e;
          }
          const st = status(t);
          if (!st.ok) return st;
          const routed =
            bridgeMock.routedLan(cfg) ?? bridgeMock.parseCidr(String(cfg.network?.lan?.ipaddr ?? ''));
          return ok({
            status: st.data,
            hostname: String(
              Object.values(cfg.system ?? {}).find((x) => x['.type'] === 'system')?.hostname ?? 'OpenWrt',
            ),
            port: wz.UI_PORT,
            fallback: enabled ? fb.address : (routed?.address ?? '192.168.1.1'),
            ...(enabled && wwan ? { address: wwan.address } : {}),
          });
        }),
    },

    /* traffic (#41) */
    traffic: {
      summary: (o) =>
        call('orbo.traffic.summary', (t) => {
          const limit = o?.limit ?? 10;
          if (!Number.isInteger(limit) || limit < 0 || limit > 256)
            return err('invalid', 'limit must be 0..256', {
              call: 'orbo.traffic.summary',
              fields: { limit: 'out-of-range' },
            });
          return ok(traffic.summary(ctx(), Math.floor(t / 1000), limit, trafficSource()));
        }),
      series: (q) =>
        call('orbo.traffic.series', (t) => {
          const c = traffic.checkQuery(q);
          if (!c.ok)
            return err('invalid', 'invalid series query', { call: 'orbo.traffic.series', fields: c.fields });
          return ok(traffic.series(ctx(), c.q, Math.floor(t / 1000)));
        }),
      settings: () => call('orbo.traffic.settings', (t) => ok(trafficSettings(t))),
      configure: (s) =>
        call('orbo.traffic.configure', (t) => {
          if (typeof s?.persist !== 'boolean')
            return err('invalid', 'persist must be true or false', {
              call: 'orbo.traffic.configure',
              fields: { persist: 'required' },
            });
          state.trafficPersist = s.persist;
          return ok(trafficSettings(t));
        }),
    },

    /* dns (#56) */
    dns: {
      status: () => call('orbo.dns.status', (t) => ok(dnsMock.dnsStatus(dnsCtx(t)))),
      log: (o) =>
        call('orbo.dns.log', (t) => {
          const limit = o?.limit ?? 50;
          if (!Number.isInteger(limit) || limit < 1 || limit > 200)
            return err('invalid', 'limit must be 1..200', {
              call: 'orbo.dns.log',
              fields: { limit: 'out-of-range' },
            });
          return ok(dnsMock.dnsLog(dnsCtx(t), limit));
        }),
      // statistics (#294)
      stats: (o) =>
        call('orbo.dns.stats', (t) => {
          const range = o?.range ?? '24h';
          if (range !== '24h' && range !== '7d')
            return err('invalid', 'range must be 24h or 7d', {
              call: 'orbo.dns.stats',
              fields: { range: 'bad-value' },
            });
          return ok(dnsMock.dnsStats(dnsCtx(t), range, o?.client || undefined));
        }),
      setUpstream: (u) => dnsStage('orbo.dns.setUpstream', (cfg) => dnsMock.upstreamOps(cfg, u)),
      setFiltering: (f) => dnsStage('orbo.dns.setFiltering', (cfg) => dnsMock.filteringOps(cfg, f ?? {})),
      setLists: (lists) => dnsStage('orbo.dns.setLists', (cfg) => dnsMock.listsOps(cfg, lists)),
      setGroup: (tag, lists) => dnsStage('orbo.dns.setGroup', (cfg) => dnsMock.groupOps(cfg, tag, lists)),
      update: () =>
        call('orbo.dns.update', (t) => {
          state.dnsUpdatedAt = t;
          return ok({ queued: true });
        }),
    },

    /* parental (#58): orbo.parental, enforced from the running config like the router's sync. */
    parental: {
      status: () => call('orbo.parental.status', (t) => ok(parentalStatus(t))),
      setGroup: (group) =>
        parentalStage(
          'orbo.parental.setGroup',
          () => pc.checkGroup(group),
          (raw) => pc.groupOps(raw, group),
        ),
      deleteGroup: (id) =>
        parentalStage(
          'orbo.parental.deleteGroup',
          () => (id ? null : { id: 'required' }),
          (raw) => pc.deleteGroupOps(raw, id),
        ),
      setSchedule: (schedule) =>
        parentalStage(
          'orbo.parental.setSchedule',
          () => pc.checkSchedule(schedule),
          (raw) => pc.scheduleOps(raw, schedule),
        ),
      deleteSchedule: (id) =>
        parentalStage(
          'orbo.parental.deleteSchedule',
          () => (id ? null : { id: 'required' }),
          (raw) => pc.deleteScheduleOps(raw, id),
        ),
      pause: (target) => {
        const a = parentalTarget(target, target?.minutes);
        return parentalStage(
          'orbo.parental.pause',
          () => pc.checkTarget(a, true),
          (raw, t) => pc.pauseOps(raw, a, true, Math.floor(t / 1000)),
        );
      },
      resume: (target) => {
        const a = parentalTarget(target);
        return parentalStage(
          'orbo.parental.resume',
          () => pc.checkTarget(a, false),
          (raw, t) => pc.pauseOps(raw, a, false, Math.floor(t / 1000)),
        );
      },
      // family (#263): one group, committed at once (no safe apply), like router/ucode/orbo-parental.uc.
      pauseGroup: (group, minutes) => parentalDirect('orbo.parental.pauseGroup', true, group, minutes),
      resumeGroup: (group) => parentalDirect('orbo.parental.resumeGroup', false, group),
    },

    /* vpn (#54): mirrors router/ucode/orbo-vpn.uc on the demo config (src/mock/vpn.ts). */
    vpn: {
      status: () =>
        call('orbo.vpn.status', (t) => ok(vpn.status(current(), running(), t, state.start, UPLINKS.wan.ip))),
      setServer: (a) =>
        call<ApplyStatus>('orbo.vpn.setServer', (t) => {
          const name = 'orbo.vpn.setServer';
          const bad = vpn.validateServer(current(), a);
          if (bad)
            return err('invalid', 'invalid VPN server settings, nothing was staged', {
              call: name,
              fields: bad,
            });
          return vpnStage(
            name,
            vpn.SERVER_LABEL,
            vpn.serverOps(current(), a, (state.vpnSeq = (state.vpnSeq ?? 0) + 1)),
            t,
          );
        }),
      addPeer: (a) =>
        call<VpnPeerCreated>('orbo.vpn.addPeer', (t) => {
          const name = 'orbo.vpn.addPeer';
          const bad = vpn.validatePeer(current(), a, true);
          if (bad) return err('invalid', 'invalid VPN peer, nothing was staged', { call: name, fields: bad });
          const r = vpn.addPeer(
            current(),
            a.name,
            a.access ?? 'full',
            UPLINKS.wan.ip,
            (state.vpnSeq = (state.vpnSeq ?? 0) + 1),
          );
          const st = vpnStage(name, vpn.SERVER_LABEL, r.ops, t);
          return st.ok ? ok({ peer: r.peer, config: r.config, status: st.data }) : st;
        }),
      // vpn screen (#52)
      renewPeer: (id) =>
        call<VpnPeerCreated>('orbo.vpn.renewPeer', (t) => {
          const name = 'orbo.vpn.renewPeer';
          if (!vpn.serverOf(current()))
            return err('invalid', 'no VPN server', { call: name, fields: { server: 'not-found' } });
          if (vpn.validatePeer(current(), { id }, false))
            return err('not-found', 'no such VPN peer', { call: name, code: 4, fields: { id: 'not-found' } });
          const r = vpn.renewPeer(current(), id, UPLINKS.wan.ip, (state.vpnSeq = (state.vpnSeq ?? 0) + 1));
          const st = vpnStage(name, vpn.SERVER_LABEL, r.ops, t);
          return st.ok ? ok({ peer: r.peer, config: r.config, status: st.data }) : st;
        }),
      updatePeer: (a) =>
        call<ApplyStatus>('orbo.vpn.updatePeer', (t) => {
          const name = 'orbo.vpn.updatePeer';
          const bad = vpn.validatePeer(current(), a, false);
          if (bad)
            return err('invalid', 'invalid VPN peer change, nothing was staged', { call: name, fields: bad });
          return vpnStage(name, vpn.SERVER_LABEL, vpn.updatePeerOps(current(), a), t);
        }),
      removePeer: (id) =>
        call<ApplyStatus>('orbo.vpn.removePeer', (t) => {
          const name = 'orbo.vpn.removePeer';
          if (vpn.validatePeer(current(), { id }, false))
            return err('not-found', 'no such VPN peer', { call: name, code: 4, fields: { id: 'not-found' } });
          return vpnStage(name, vpn.SERVER_LABEL, vpn.removePeerOps(current(), id), t);
        }),
      importClient: (a) =>
        call<VpnClientImport>('orbo.vpn.importClient', (t) => {
          const name = 'orbo.vpn.importClient';
          const fields: Record<string, string> = {};
          const cur = current();
          if (typeof a?.name !== 'string' || !a.name.trim() || a.name.length > 64)
            fields.name = a?.name === undefined ? 'required' : 'bad-value';
          const parsed = vpn.parseWgQuick(a?.config);
          if ('fields' in parsed) Object.assign(fields, parsed.fields);
          if (!Object.keys(fields).length && !vpn.freeClientId(cur)) fields.config = 'too-many';
          if (Object.keys(fields).length || 'fields' in parsed)
            return err('invalid', 'invalid VPN client, nothing was staged', { call: name, fields });
          const r = vpn.importClientOps(cur, a.name, parsed.conf, a.enabled ?? true);
          const st = vpnStage(name, vpn.CLIENT_LABEL, r.ops, t);
          return st.ok ? ok({ client: r.client, ignored: parsed.conf.ignored, status: st.data }) : st;
        }),
      updateClient: (a) =>
        call<ApplyStatus>('orbo.vpn.updateClient', (t) => {
          const name = 'orbo.vpn.updateClient';
          const cur = current();
          const bad = vpn.validateClient(cur, a, true);
          if (bad)
            return err('invalid', 'invalid VPN client change, nothing was staged', {
              call: name,
              fields: bad,
            });
          let devices = null;
          if (a.devices !== undefined) {
            const leases = Object.fromEntries(CLIENTS.map((c) => [c.mac.toLowerCase(), c.ip]));
            const r = vpn.resolveDevices(cur, a.id, a.devices, leases);
            if ('fields' in r)
              return err('invalid', 'invalid VPN client devices, nothing was staged', {
                call: name,
                fields: r.fields,
              });
            devices = r.devices;
          }
          return vpnStage(name, vpn.CLIENT_LABEL, vpn.updateClientOps(cur, a, devices), t);
        }),
      removeClient: (id) =>
        call<ApplyStatus>('orbo.vpn.removeClient', (t) => {
          const name = 'orbo.vpn.removeClient';
          if (vpn.validateClient(current(), { id }, false))
            return err('not-found', 'no such VPN client', {
              call: name,
              code: 4,
              fields: { id: 'not-found' },
            });
          return vpnStage(name, vpn.CLIENT_LABEL, vpn.removeClientOps(current(), id), t);
        }),
    },

    /* speedtest (#61) */
    speedtest: {
      status: () =>
        call('orbo.speedtest.status', (t) => ok(sp.status(speedtest(t), t, state.start, state.seed))),
      start: (o) =>
        call('orbo.speedtest.start', (t) => {
          const name = 'orbo.speedtest.start';
          const st = speedtest(t);
          const iface = o?.iface || 'wan';
          if (!/^[A-Za-z0-9_]{1,32}$/.test(iface))
            return err('invalid', 'iface is not a valid interface name', {
              call: name,
              fields: { iface: 'bad-value' },
            });
          const line = sp.LINES.find((l) => l.iface === iface);
          if (!line)
            return err('invalid', 'no internet line to test', { call: name, fields: { iface: 'not-found' } });
          if (!line.primary && !state.installed.mwan3)
            return err('invalid', 'no internet line to test', {
              call: name,
              fields: { iface: 'not-allowed' },
            });
          if (st.current) return err('conflict', 'a speed test is already running', { call: name, code: 9 });
          st.current = { started: t, iface };
          delete st.ended;
          return ok(sp.status(st, t, state.start, state.seed));
        }),
      cancel: () =>
        call('orbo.speedtest.cancel', (t) => {
          const st = speedtest(t);
          if (st.current) {
            st.ended = {
              state: 'cancelled',
              started: st.current.started,
              finished: t,
              iface: st.current.iface,
            };
            delete st.current;
          }
          return ok(sp.status(st, t, state.start, state.seed));
        }),
      history: (o) =>
        call('orbo.speedtest.history', (t) => {
          const limit = o?.limit ?? 10;
          if (!Number.isInteger(limit) || limit < 1 || limit > sp.MAX_HISTORY)
            return err('invalid', `limit must be 1..${sp.MAX_HISTORY}`, {
              call: 'orbo.speedtest.history',
              fields: { limit: 'out-of-range' },
            });
          return ok(sp.history(speedtest(t), state.start).slice(0, limit));
        }),
      settings: () =>
        call('orbo.speedtest.settings', (t) => ok(sp.settings(speedtest(t), !!state.installed.mwan3))),
      configure: (s) =>
        call('orbo.speedtest.configure', (t) => {
          if (typeof s?.persist !== 'boolean')
            return err('invalid', 'persist must be true or false', {
              call: 'orbo.speedtest.configure',
              fields: { persist: 'required' },
            });
          const st = speedtest(t);
          st.persist = s.persist;
          if (s.persist) st.savedAt = Math.floor(t / 1000);
          else delete st.savedAt;
          return ok(sp.settings(st, !!state.installed.mwan3));
        }),
      // scheduled speed tests (#397)
      schedule: () => call('orbo.speedtest.schedule', (t) => ok(speedSchedule(t))),
      setSchedule: (s) =>
        call('orbo.speedtest.setSchedule', (t) => {
          const name = 'orbo.speedtest.setSchedule';
          const st = speedtest(t);
          const fields = sp.scheduleIssues(st, s);
          if (Object.keys(fields).length)
            return err('invalid', 'invalid speed test schedule, nothing changed', { call: name, fields });
          sp.setSchedule(st, s);
          return ok(speedSchedule(t));
        }),
    },

    /* upnp (#51): miniupnpd runs while it is installed and enabled in the running config. */
    upnp: {
      status: () => call('orbo.upnp.status', () => ok(upnpStatus())),
      clear: () =>
        call('orbo.upnp.clear', () => {
          if (!state.installed.upnp)
            return err('not-found', 'miniupnpd is not installed', {
              call: 'orbo.upnp.clear',
              code: 4,
              fields: { package: 'not-found' },
            });
          const cleared = upnpStatus().mappings.length;
          state.upnpCleared = true;
          return ok({ ...upnpStatus(), cleared });
        }),
    },

    /* casting and printers (#362) */
    reflector: {
      status: () => call('orbo.reflector.status', () => ok(reflectorStatus())),
    },

    /* what is open (#396) */
    exposure: {
      status: () => call('orbo.exposure.status', () => ok({ firewall: 'on', custom: [] })),
    },

    /* system (#66) */
    maintenance: {
      sensors: () => call('orbo.system.sensors', () => ok({ sensors: rt.temperatures(ctx()) })), // #365
      status: () =>
        call('orbo.system.status', (t) => {
          fwStatus(t); // firmware (#252)
          return ok(sysm.status(sysSt(), t));
        }),
      backup: () =>
        call('orbo.system.backup', (t) => {
          const sys = Object.values(current().system ?? {}).find((x) => x['.type'] === 'system');
          const host = String(sys?.hostname ?? 'openwrt').replace(/[^A-Za-z0-9._-]/g, '-');
          const d = new Date(t);
          const day = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
          return ok({
            name: `backup-${host}-${day}.tar.gz`,
            size: atob(sysm.DEMO_BACKUP).length,
            data: sysm.DEMO_BACKUP,
          });
        }),
      uploadStart: (kind, size) =>
        call('orbo.system.uploadStart', () =>
          sysResult('orbo.system.uploadStart', sysm.start(sysSt(), kind, size)),
        ),
      uploadChunk: (offset, data) =>
        call('orbo.system.uploadChunk', () =>
          sysResult('orbo.system.uploadChunk', sysm.chunk(sysSt(), offset, data)),
        ),
      uploadCancel: () =>
        call('orbo.system.uploadCancel', (t) => {
          delete sysSt().upload;
          return ok(sysm.status(sysSt(), t));
        }),
      firmwareCheck: () =>
        call('orbo.system.firmwareCheck', () => sysResult('orbo.system.firmwareCheck', sysm.check(sysSt()))),
      sysupgrade: () =>
        call('orbo.system.sysupgrade', (t) => {
          const name = 'orbo.system.sysupgrade';
          const u = sysSt().upload;
          if (u?.kind !== 'firmware' || u.state !== 'complete')
            return err('conflict', 'No firmware image uploaded', {
              call: name,
              code: 9,
              fields: { upload: 'none' },
            });
          if (!u.check?.ok)
            return err('conflict', 'Check the image first', {
              call: name,
              code: 9,
              fields: { check: u.check ? 'rejected' : 'required' },
            });
          u.state = 'flashing';
          const view = sysm.uploadView(u)!;
          if (u.source === 'asu') delete state.firmware; // firmware (#252): RAM state gone after the restart
          // The demo keeps its settings either way; the upload is gone after the restart.
          delete sysSt().upload;
          goOffline(t, sysm.FLASH_SECONDS);
          return ok(view);
        }),
      setSchedule: (sch) =>
        call('orbo.system.setSchedule', (t) => {
          const bad = sysm.scheduleIssues(sch);
          if (Object.keys(bad).length)
            return err('invalid', 'Bad reboot schedule', { call: 'orbo.system.setSchedule', fields: bad });
          sysSt().reboot = { enabled: sch.enabled, day: sch.day, time: sch.time };
          return ok(sysm.schedule(sysSt(), t));
        }),
      // quick toggles (#204): like the router, saved right away in orbo.main.quick (`none` = none chosen).
      setQuick: (quick) =>
        call('orbo.system.setQuick', () => {
          const bad =
            !Array.isArray(quick) ||
            quick.length > 8 ||
            new Set(quick).size !== quick.length ||
            quick.some(
              (q) =>
                !/^(guest-wifi|adblock|vpn-server|main-wifi|tailscale|upnp|pause:([A-Za-z0-9_]+|\*)|vpn-client:[A-Za-z0-9_]+)$/.test(
                  q,
                ),
            );
          if (bad)
            return err('invalid', 'Bad quick toggles', {
              call: 'orbo.system.setQuick',
              fields: { quick: Array.isArray(quick) && quick.length > 8 ? 'too-many' : 'bad-value' },
            });
          const orbo = (state.committed.orbo ??= {});
          orbo.main = {
            '.anonymous': false,
            '.type': 'orbo',
            '.name': 'main',
            ...orbo.main,
            quick: quick.length ? [...quick] : ['none'],
          };
          return ok({ quick: [...quick] });
        }),
      restartWifi: () => call('orbo.system.restartWifi', () => ok({ restarting: true })),
      factoryReset: () =>
        call('orbo.system.factoryReset', (t) => {
          goOffline(t, sysm.FLASH_SECONDS);
          return ok({ resetting: true });
        }),
    },

    /* firmware (#252) */
    firmware: {
      status: () => call('orbo.firmware.status', (t) => ok(fwStatus(t))),
      check: (version) => fwStart('check', version),
      build: (version) => fwStart('build', version),
      cancel: () =>
        call('orbo.firmware.cancel', (t) => {
          const fw = fwSt();
          if (fwm.running(fw, t)) {
            fw.cancelledAt = t;
            return ok(fwStatus(t));
          }
          if (sysSt().upload?.source === 'asu') delete sysSt().upload;
          state.firmware = {};
          return ok(fwStatus(t));
        }),
    },

    /* banip (#364): optional, not installed in the demo home; see mock/banip.ts. */
    banip: (() => {
      const st = () => (state.banip ??= banipMock.fresh());
      const run = (method: string, change: (t: number) => banipMock.Issue | null) =>
        call(`orbo.banip.${method}`, (t) => {
          const bad: banipMock.Issue | null = state.installed.banip
            ? change(t)
            : { kind: 'not-found', message: 'banIP is not installed', fields: { package: 'not-found' } };
          if (bad)
            return err(bad.kind, bad.message, { call: `orbo.banip.${method}`, fields: bad.fields ?? {} });
          return ok(banipMock.status(st(), true, t));
        });
      return {
        status: () =>
          call('orbo.banip.status', (t) => ok(banipMock.status(st(), !!state.installed.banip, t))),
        setEnabled: (enabled, lists) =>
          run('setEnabled', (t) => banipMock.setEnabled(st(), enabled, lists, t)),
        setLists: (lists) => run('setLists', (t) => banipMock.setLists(st(), lists, t)),
        addAllow: (address, name) => run('addAllow', () => banipMock.addAllow(st(), address, name)),
        removeAllow: (address) => run('removeAllow', () => banipMock.removeAllow(st(), address)),
        update: () => run('update', (t) => banipMock.update(st(), t)),
      } satisfies Backend['banip'];
    })(),

    /* apps (#78): netifyd is on in the demo home; see mock/apps.ts. */
    apps: {
      status: () =>
        call('orbo.apps.status', (t) =>
          ok(appsMock.status(state.apps ?? {}, !!state.installed.netifyd, t, state.seed)),
        ),
      setEnabled: (enabled) =>
        call('orbo.apps.setEnabled', (t) => {
          const name = 'orbo.apps.setEnabled';
          if (typeof enabled !== 'boolean')
            return err('invalid', 'enabled must be true or false', {
              call: name,
              fields: { enabled: 'required' },
            });
          if (!state.installed.netifyd)
            return err('not-found', 'netifyd is not installed', {
              call: name,
              code: 4,
              fields: { package: 'not-found' },
            });
          appsMock.setEnabled((state.apps ??= {}), enabled, t);
          return ok(appsMock.status(state.apps, true, t, state.seed));
        }),
      reset: () =>
        call('orbo.apps.reset', (t) => {
          const st = (state.apps ??= {});
          st.resetAt = t;
          return ok(appsMock.status(st, !!state.installed.netifyd, t, state.seed));
        }),
    },

    /* tailscale (#209): installed and signed in in the demo home; see mock/tailscale.ts. */
    tailscale: (() => {
      const st = () => (state.tailscale ??= {});
      const view = (t: number) => tsMock.status(st(), !!state.installed.tailscale, current(), t);
      const notInstalled = (name: string) =>
        err('not-found', 'tailscale is not installed', {
          call: name,
          code: 4,
          fields: { package: 'not-found' },
        });
      const notRunning = (name: string) =>
        err('conflict', 'Tailscale is not running: turn it on first', {
          call: name,
          fields: { enabled: 'required' },
        });
      return {
        status: () => call('orbo.tailscale.status', (t) => ok(view(t))),
        setEnabled: (enabled: boolean) =>
          call('orbo.tailscale.setEnabled', (t) => {
            const name = 'orbo.tailscale.setEnabled';
            if (typeof enabled !== 'boolean')
              return err('invalid', 'enabled must be true or false', {
                call: name,
                fields: { enabled: 'required' },
              });
            if (!state.installed.tailscale) return notInstalled(name);
            st().enabled = enabled;
            if (!enabled) delete st().login;
            return ok(view(t));
          }),
        login: (authKey?: string) =>
          call('orbo.tailscale.login', (t) => {
            const name = 'orbo.tailscale.login';
            if (authKey && !tsMock.isAuthKey(authKey))
              return err('invalid', 'not a Tailscale auth key (tskey-…)', {
                call: name,
                fields: { auth_key: 'bad-value' },
              });
            if (!state.installed.tailscale) return notInstalled(name);
            const v = view(t);
            if (!v.running) return notRunning(name);
            if (v.state === 'running') return err('conflict', 'already signed in', { call: name });
            if (!st().login || authKey) st().login = { at: t, key: !!authKey };
            return ok(view(t));
          }),
        logout: () =>
          call('orbo.tailscale.logout', (t) => {
            const name = 'orbo.tailscale.logout';
            if (!state.installed.tailscale) return notInstalled(name);
            if (!view(t).running) return notRunning(name);
            delete st().login;
            st().logoutAt = t;
            return ok(view(t));
          }),
        setOptions: (o: Partial<TailscaleOptions>) =>
          call('orbo.tailscale.setOptions', (t) => {
            const name = 'orbo.tailscale.setOptions';
            const bad = tsMock.optionsIssue(o);
            if (bad) return toError(bad as ApiError, name);
            if (!state.installed.tailscale) return notInstalled(name);
            const v = view(t);
            if (!v.running) return notRunning(name);
            if (o.lan_routes && !v.lan_subnets.length)
              return err('invalid', 'no LAN subnet to advertise', {
                call: name,
                fields: { lan_routes: 'not-found' },
              });
            st().options = { ...v.options!, ...o };
            return ok(view(t));
          }),
        setFirewall: (enabled: boolean) =>
          call<ApplyStatus>('orbo.tailscale.setFirewall', (t) => {
            const name = 'orbo.tailscale.setFirewall';
            if (typeof enabled !== 'boolean')
              return err('invalid', 'enabled must be true or false', {
                call: name,
                fields: { enabled: 'required' },
              });
            if (enabled && tsMock.firewallState(current()) === 'custom')
              return err('invalid', 'a firewall zone for Tailscale already exists (set up by hand)', {
                call: name,
                fields: { firewall: 'custom' },
              });
            return vpnStage(name, 'Tailscale', tsMock.firewallOps(current(), enabled), t);
          }),
      };
    })(),

    /* storage (#77): one USB drive; ksmbd runs while installed, minidlna while enabled. */
    storage: {
      status: () => call('orbo.storage.status', () => ok(storageMock.status(storageSt(), storageCtx()))),
      mount: () =>
        call('orbo.storage.mount', () => storageMock.mount(storageSt(), storageCtx(), 'orbo.storage.mount')),
      eject: (device) =>
        call('orbo.storage.eject', () =>
          storageMock.eject(storageSt(), storageCtx(), device, 'orbo.storage.eject'),
        ),
      folders: (path) =>
        call('orbo.storage.folders', () =>
          storageMock.folders(storageSt(), storageCtx(), path, 'orbo.storage.folders'),
        ),
      // install space (#251)
      space: () => call('orbo.storage.space', (t) => ok(spaceMock.space(spaceSt(), spaceCtx(), t))),
      useDrive: (device, confirm) =>
        call('orbo.storage.useDrive', (t) =>
          spaceMock.useDrive(spaceSt(), spaceCtx(), device, confirm, t, 'orbo.storage.useDrive'),
        ),
      useFlash: (size) =>
        call('orbo.storage.useFlash', (t) =>
          spaceMock.useFlash(spaceSt(), spaceCtx(), size, t, 'orbo.storage.useFlash'),
        ),
      stopExtra: () =>
        call('orbo.storage.stopExtra', (t) =>
          spaceMock.stopExtra(spaceSt(), spaceCtx(), t, 'orbo.storage.stopExtra'),
        ),
      removeVolume: () =>
        call('orbo.storage.removeVolume', (t) =>
          spaceMock.removeVolume(spaceSt(), spaceCtx(), t, 'orbo.storage.removeVolume'),
        ),
    },

    /* backups (#255) */
    backups: {
      status: () => call('orbo.backup.status', (t) => ok(bkMock.status(bkSt(), bkCtx(t)))),
      configure: (input) =>
        call('orbo.backup.configure', (t) => {
          const bad = bkMock.issues(input, bkSt().secrets);
          if (Object.keys(bad).length)
            return err('invalid', 'Bad backup settings', {
              call: 'orbo.backup.configure',
              code: 2,
              fields: bad,
            });
          bkMock.configure(bkSt(), input);
          return ok(bkMock.status(bkSt(), bkCtx(t)));
        }),
      take: () =>
        call('orbo.backup.take', (t) => {
          const st = bkSt();
          const entry = bkMock.take(st, bkCtx(t), state.committed, 'manual');
          const remote = bkMock.settingsOf(st).remote;
          if (remote.type !== 'none') {
            // The demo has no server to send to: the copy "arrives" at once.
            const d = new Date(t);
            const pad = (n: number) => String(n).padStart(2, '0');
            st.remote_last = {
              time: Math.floor(t / 1000),
              ok: true,
              type: remote.type,
              name: `backup-orbo-home-${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}-${pad(d.getHours())}${pad(d.getMinutes())}.tar.gz${remote.encrypt ? '.cpt' : ''}`,
            };
          }
          const status = bkMock.status(st, bkCtx(t));
          return ok(entry ? { entry, status } : { skipped: 'unchanged' as const, status });
        }),
      remove: (id) =>
        call('orbo.backup.remove', (t) => {
          const st = bkSt();
          if (!bkMock.find(st, state.start, id))
            return err('not-found', 'No such backup', {
              call: 'orbo.backup.remove',
              code: 4,
              fields: { id: 'not-found' },
            });
          st.removed = [...(st.removed ?? []), id];
          st.taken = (st.taken ?? []).filter((e) => e.id !== id);
          return ok(bkMock.status(st, bkCtx(t)));
        }),
      download: (id) =>
        call('orbo.backup.download', () => {
          const e = bkMock.find(bkSt(), state.start, id);
          if (!e)
            return err('not-found', 'No such backup', {
              call: 'orbo.backup.download',
              code: 4,
              fields: { id: 'not-found' },
            });
          return ok({
            name: `backup-orbo-home-${id}.tar.gz`,
            size: atob(sysm.DEMO_BACKUP).length,
            data: sysm.DEMO_BACKUP,
          });
        }),
      compare: (id, against) =>
        call('orbo.backup.compare', () => {
          const name = 'orbo.backup.compare';
          const a = bkMock.find(bkSt(), state.start, id);
          if (!a)
            return err('not-found', 'No such backup', { call: name, code: 4, fields: { id: 'not-found' } });
          const other = against && against !== 'current' ? bkMock.find(bkSt(), state.start, against) : null;
          if (against && against !== 'current' && !other)
            return err('not-found', 'No such backup', {
              call: name,
              code: 4,
              fields: { against: 'not-found' },
            });
          const after = other ? bkMock.snapshotOf(other) : bkMock.snapshot(state.committed);
          return ok({
            id,
            against: other ? other.id : 'current',
            ...bkMock.compare(bkMock.snapshotOf(a), after),
          });
        }),
      restore: (id) =>
        call('orbo.backup.restore', (t) => {
          const name = 'orbo.backup.restore';
          const e = bkMock.find(bkSt(), state.start, id);
          if (!e)
            return err('not-found', 'No such backup', { call: name, code: 4, fields: { id: 'not-found' } });
          if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
          const ops = bkMock.restoreOps(bkMock.snapshotOf(e), current());
          if (state.apply.sets.length) machine.discard(state.apply);
          if (ops.length) {
            const x = stageSet(name, ops, bkMock.RESTORE_LABEL);
            if (x) return x;
          }
          return ok({
            configs: [...bkMock.RESTORE_CONFIGS],
            skipped: e.full
              ? ['etc/config/luci', 'etc/config/rpcd', 'etc/config/uhttpd']
              : ['etc/config/rpcd', 'etc/config/uhttpd'],
            status: machine.status(state.apply, t),
          });
        }),
    },

    /* terminal (#202): no router behind the demo, so no shell; open and close follow the plugin. */
    terminal: {
      open: (o) =>
        call('orbo.terminal.open', (t) => {
          const name = 'orbo.terminal.open';
          if (typeof o?.tls !== 'boolean')
            return err('invalid', 'tls must be true or false', { call: name, fields: { tls: 'bad-value' } });
          if (!state.installed.terminal)
            return err('not-found', 'ttyd is not installed', {
              call: name,
              code: 4,
              fields: { package: 'not-found' },
            });
          state.terminalAt = t;
          const secret = Array.from({ length: 4 }, (_, i) =>
            (hash(`${state.seed}:terminal:${t}:${i}`) >>> 0).toString(16).padStart(8, '0'),
          ).join('');
          return ok({
            port: 8890,
            path: `/${secret}/`,
            tls: o.tls,
            address: '192.168.1.1',
            expires: Math.floor(t / 1000) + 60,
            idle_timeout: 1800,
          });
        }),
      close: () =>
        call('orbo.terminal.close', () => {
          const closed = state.terminalAt !== undefined;
          delete state.terminalAt;
          return ok({ closed });
        }),
    },

    /* notifications (#253): see mock/notify.ts; nothing is sent from the demo. */
    notify: (() => {
      const st = (t: number) => (state.notify ??= notifyMock.demoNotify(Math.floor(t / 1000)));
      const email = () => !!state.installed.email;
      return {
        get: () => call('orbo.notify.get', (t) => ok(notifyMock.view(st(t), email()))),
        set: (changes: NotifyChanges) =>
          call('orbo.notify.set', (t) => {
            const r = notifyMock.apply(st(t), changes ?? {}, email());
            if ('fields' in r)
              return err('invalid', 'invalid notification settings', {
                call: 'orbo.notify.set',
                fields: r.fields,
              });
            state.notify = r.next;
            return ok(notifyMock.view(r.next, email()));
          }),
        test: (channel: NotifyChannelId) =>
          call('orbo.notify.test', (t) =>
            notifyMock.test(st(t), channel, email(), Math.floor(t / 1000), 'orbo.notify.test'),
          ),
        weeklyPreview: () => call('orbo.notify.weeklyPreview', (t) => ok(notifyMock.weekly(st(t), t))),
        weeklySend: (channel: NotifyChannelId) =>
          call('orbo.notify.weeklySend', (t) => {
            const n = st(t);
            const r = notifyMock.test(n, channel, email(), Math.floor(t / 1000), 'orbo.notify.weeklySend');
            return r.ok ? ok({ ...r.data, ...notifyMock.weekly(n, t) }) : r;
          }),
      };
    })(),

    /* mesh (#250): see mock/mesh.ts. */
    mesh: {
      status: () =>
        call('orbo.mesh.status', () =>
          ok(
            meshMock.status(
              running(),
              !!state.installed.mesh,
              state.meshPeers ?? [],
              !!state.installed.vxlan,
            ),
          ),
        ),
      setHost: (enabled, radio, side) =>
        call('orbo.mesh.setHost', (t) => {
          const name = 'orbo.mesh.setHost';
          const cfg = current();
          const fields = meshMock.hostErrors(cfg, enabled, radio, !!state.installed.mesh, {
            side,
            vxlan: !!state.installed.vxlan,
          });
          if (fields)
            return err('invalid', 'mesh cannot be changed, nothing was staged', { call: name, fields });
          if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
          const o = new wz.Ops(cfg);
          meshMock.hostOps(o, cfg, enabled, {
            radio,
            meshId: 'orbo-7c3e91a2',
            key: '4f1d0b6e9a2c58e7d3b1a0f96c4e2d18',
            wnm: !!state.installed.mesh,
            side,
          });
          if (o.ops.length) {
            const e = stageSet(name, o.ops, meshMock.MESH_LABEL[enabled ? 'hostOn' : 'hostOff']);
            if (e) return e;
          }
          const st = status(t);
          return st.ok ? ok({ status: st.data }) : st;
        }),
      setSatellite: (enabled, code, backhaul) =>
        call('orbo.mesh.setSatellite', (t): Result<SatelliteChange> => {
          const name = 'orbo.mesh.setSatellite';
          const cfg = current();
          const fields = meshMock.satelliteErrors(
            cfg,
            { enabled, code, backhaul },
            {
              meshWpad: !!state.installed.mesh,
              bridge: bridgeMock.isBridge(cfg),
              vxlan: !!state.installed.vxlan,
            },
          );
          if (fields)
            return err('invalid', 'satellite mode cannot be changed, nothing was staged', {
              call: name,
              fields,
            });
          if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
          const pair = enabled ? meshMock.decodeCode(code) : null;
          const fb = meshMock.fallbackOf(pair);
          const o = new wz.Ops(cfg);
          const allLan = Object.fromEntries(PORTS.map((p) => [p.device, 'lan' as const]));
          if (!enabled && sw.isSwitch(cfg)) {
            // switch mode (#401): the trunk tags go, Guest and Smart home ports are routed again.
            const back = Object.entries(sw.rolesOf(cfg)).map(([d, r]) => [d, r === 'trunk' ? 'lan' : r]);
            wz.portOps(o, cfg, Object.fromEntries(back) as PortRoles, []);
          }
          if (enabled) wz.portOps(o, cfg, allLan, meshMock.pairSide(pair, backhaul));
          meshMock.satelliteOps(o, cfg, enabled, {
            pair,
            backhaul,
            wnm: !!state.installed.mesh,
            fallback: fb,
          });
          if (o.ops.length) {
            const e = stageSet(name, o.ops, meshMock.MESH_LABEL[enabled ? 'satOn' : 'satOff']);
            if (e) return e;
          }
          const st = status(t);
          if (!st.ok) return st;
          const routed =
            bridgeMock.parseCidr(String(cfg.orbo?.mesh?.lan_ipaddr ?? '')) ??
            bridgeMock.parseCidr(String(cfg.network?.lan?.ipaddr ?? ''));
          return ok({
            status: st.data,
            hostname: String(
              Object.values(cfg.system ?? {}).find((x) => x['.type'] === 'system')?.hostname ?? 'OpenWrt',
            ),
            port: wz.UI_PORT,
            fallback: enabled ? fb.address : (routed?.address ?? '192.168.1.1'),
            ...(pair?.h ? { main: pair.h } : {}),
          });
        }),
    },

    /* wi-fi sync (#354): see mock/wifisync.ts. */
    wifiSync: (() => {
      const ownOrbo = () => pk.selfView(pkSt(), state.start).installed;
      const run = <T>(method: string, fn: (s: syncMock.MockWifiSync, t: number) => syncMock.Reply<T>) =>
        call(`orbo.wifisync.${method}`, (t): Result<T> => {
          const r = fn((state.wifiSync ??= {}), t);
          return r.ok
            ? ok(r.data)
            : err(r.kind, 'nothing was changed', { call: `orbo.wifisync.${method}`, fields: r.fields });
        });
      return {
        status: () => run('status', (s, t) => syncMock.status(s, running(), t)),
        addPeer: (name) => run('addPeer', (s, t) => syncMock.addPeer(s, running(), name, t)),
        removePeer: (id) => run('removePeer', (s, t) => syncMock.removePeer(s, running(), id, t)),
        join: (code) => run('join', (s, t) => syncMock.join(s, running(), code, t)),
        leave: () => run('leave', (s, t) => syncMock.leave(s, running(), t)),
        syncNow: () => run('syncNow', (s, t) => syncMock.syncNow(s, running(), t)),
        // access point updates (#394)
        updates: () => run('updates', (s, t) => syncMock.updates(s, running(), ownOrbo(), t)),
        updatesStart: (ids) =>
          run('updatesStart', (s, t) => syncMock.updatesStart(s, running(), ownOrbo(), ids, t)),
        updatesStop: () => run('updatesStop', (s, t) => syncMock.updatesStop(s, running(), ownOrbo(), t)),
        updatesAllow: (enabled) =>
          run('updatesAllow', (s, t) => syncMock.updatesAllow(s, running(), ownOrbo(), enabled, t)),
        // channel plan (#356): see mock/wifiplan.ts.
        plan: () => call('orbo.wifisync.plan', (t) => ok(wifiPlan(t))),
        planLook: () =>
          call('orbo.wifisync.planLook', (t) => {
            if (meshMock.isClient(running()))
              return err('invalid', 'the plan is made on the main router', {
                call: 'orbo.wifisync.planLook',
                fields: { role: 'not-allowed' },
              });
            planMock.look((state.wifiPlan ??= {}), t);
            return ok(wifiPlan(t));
          }),
        planSend: (id, radios) =>
          call('orbo.wifisync.planSend', (t) => {
            const name = 'orbo.wifisync.planSend';
            if (!state.wifiSync?.peers?.some((p) => p.id === id))
              return err('not-found', 'no such access point', { call: name, fields: { id: 'not-found' } });
            const known = wifiPlan(t).routers.find((r) => r.id === id)?.radios ?? [];
            if (!radios.length || radios.some((r) => !known.some((k) => k.radio === r.radio)))
              return err('invalid', 'nothing was sent', { call: name, fields: { radios: 'radio' } });
            ((state.wifiPlan ??= {}).orders ??= {})[id] = { at: t, radios };
            return ok(wifiPlan(t));
          }),
      };
    })(),

    /* device approval (#358) */
    approval: {
      status: () => call('orbo.approval.status', () => ok(approvalStatus())),
      setEnabled: (on, label) =>
        call<ApplyStatus>('orbo.approval.setEnabled', (t) => {
          const name = 'orbo.approval.setEnabled';
          if (on && approvalMock.modeOf(running()))
            return err('invalid', 'this router does not route the home network', {
              call: name,
              fields: { enabled: 'not-allowed' },
            });
          if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
          const l = label || (on ? 'Approve new devices: on' : 'Approve new devices: off');
          return stageSet(name, approvalMock.enableOps(current().orbo, on), l) ?? status(t);
        }),
      approve: (mac) => approvalChange('orbo.approval.approve', mac, true),
      revoke: (mac) => approvalChange('orbo.approval.revoke', mac, false),
      restart: () => call('orbo.approval.restart', () => ok(approvalStatus())),
    },

    /* guest access (#359): see mock/guestpass.ts. */
    guestPass: (() => {
      const view = (t: number) => {
        const s = (state.guestPass ??= {});
        const at = Math.floor(t / 1000);
        const ops = busyApply() ? null : passMock.due(s, state.committed, at);
        if (ops) state.committed = replay(state.committed, [{ ops }]);
        return ok(passMock.status(s, running(), at));
      };
      return {
        status: () => call('orbo.guestpass.status', view),
        start: (pass) =>
          call<ApplyStatus>('orbo.guestpass.start', (t) => {
            const name = 'orbo.guestpass.start';
            const r = passMock.start(current(), pass, Math.floor(t / 1000));
            if ('fields' in r) return err('invalid', 'nothing was staged', { call: name, fields: r.fields });
            if (busyApply())
              return err('conflict', 'a change set is waiting for confirmation', { call: name });
            return stageSet(name, r.ops, r.label) ?? status(t);
          }),
        end: () =>
          call('orbo.guestpass.end', (t) => {
            if (!running().orbo?.guest_pass?.id)
              return err('not-found', 'no guest access to end', { call: 'orbo.guestpass.end' });
            (state.guestPass ??= {}).endAt ??= Math.floor(t / 1000);
            return view(t);
          }),
      };
    })(),

    /* wi-fi passwords (#392): see mock/wifipass.ts. */
    wifiPass: (() => {
      const files = () => (state.wifiPass ??= {});
      const stagePass = (name: string, t: number, r: pwMock.Staged | undefined) => {
        if (!r) return err('not-found', 'no such password', { call: name, fields: { id: 'not-found' } });
        if ('fields' in r) return err('invalid', 'nothing was staged', { call: name, fields: r.fields });
        if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
        return stageSet(name, r.ops, r.label) ?? status(t);
      };
      return {
        status: () => call('orbo.wifipass.status', () => ok(pwMock.status(files(), running()))),
        add: (pass) =>
          call<ApplyStatus>('orbo.wifipass.add', (t) =>
            stagePass(
              'orbo.wifipass.add',
              t,
              pwMock.add(files(), current(), running(), pass, Math.floor(t / 1000)),
            ),
          ),
        show: (id) =>
          call('orbo.wifipass.show', () => {
            const r = pwMock.show(files(), current(), id);
            return r
              ? ok(r)
              : err('not-found', 'no such password', {
                  call: 'orbo.wifipass.show',
                  fields: { id: 'not-found' },
                });
          }),
        revoke: (id) =>
          call<ApplyStatus>('orbo.wifipass.revoke', (t) =>
            stagePass('orbo.wifipass.revoke', t, pwMock.revoke(files(), current(), id)),
          ),
      };
    })(),

    /* wi-fi schedules (#360): see mock/wifischedule.ts. The cron job runs with each status. */
    wifiSchedule: (() => {
      const view = (t: number) => {
        const s = (state.wifiSchedule ??= {});
        if (!busyApply()) {
          const ops = schedMock.tick(s, state.committed, t);
          if (ops.length) state.committed = replay(state.committed, [{ ops }]);
        }
        return ok(schedMock.status(s, running(), t));
      };
      return {
        status: () => call('orbo.wifischedule.status', view),
        override: (iface, on) =>
          call('orbo.wifischedule.override', (t) => {
            const bad = schedMock.override((state.wifiSchedule ??= {}), running(), iface, on, t);
            return bad
              ? err(bad.kind, 'nothing was changed', {
                  call: 'orbo.wifischedule.override',
                  fields: bad.fields,
                })
              : view(t);
          }),
      };
    })(),

    /* lights (#400): see mock/leds.ts. */
    leds: (() => {
      const st = () => (state.leds ??= {});
      return {
        status: () => call('orbo.leds.status', (t) => ok(ledsMock.status(st(), t))),
        set: (input) =>
          call('orbo.leds.set', (t) => {
            const fields = ledsMock.set(st(), input);
            return fields
              ? err('invalid', 'bad LED settings', { call: 'orbo.leds.set', fields })
              : ok(ledsMock.status(st(), t));
          }),
        blink: (stop) =>
          call('orbo.leds.blink', (t) => {
            st().until = stop ? t : t + 60_000;
            return ok(ledsMock.status(st(), t));
          }),
      };
    })(),

    /* PoE (#402): see mock/poe.ts. */
    poe: (() => {
      const view = (t: number) => ok(poeMock.status(current().poe, running().poe, state.poe ?? {}, t));
      const refuse = (name: string, port: string, force: boolean) => {
        if (!running().poe || !poeMock.section(running().poe, port))
          return err('not-found', 'no such PoE port', { call: name, fields: { port: 'not-found' } });
        const why =
          port === wz.requestPort() ? 'request-port' : port === sw.uplinkPort() ? 'uplink-port' : '';
        return why && !force
          ? err('invalid', 'this port may carry your connection', { call: name, fields: { port: why } })
          : null;
      };
      return {
        status: () => call('orbo.poe.status', view),
        setPort: (port, enabled, force) =>
          call<ApplyStatus>('orbo.poe.setPort', (t) => {
            const name = 'orbo.poe.setPort';
            const bad = refuse(name, port, force || enabled);
            if (bad) return bad;
            if (busyApply())
              return err('conflict', 'a change set is waiting for confirmation', { call: name });
            const ops = poeMock.enableOps(current().poe, port, enabled);
            return (ops.length ? stageSet(name, ops, `PoE ${port}`) : null) ?? status(t);
          }),
        restart: (port, force) =>
          call('orbo.poe.restart', (t) => {
            const name = 'orbo.poe.restart';
            const now = poeMock.status(running().poe, running().poe, state.poe ?? {}, t).ports?.[port];
            if (now && !now.enabled)
              return err('invalid', 'PoE is off on this port', { call: name, fields: { port: 'off' } });
            const bad = refuse(name, port, force);
            if (bad) return bad;
            if (now?.restarting) return err('conflict', 'this port is already restarting', { call: name });
            state.poe = { ...state.poe, [port]: t };
            return view(t);
          }),
      };
    })(),

    /* public address (#426): see mock/pubip.ts. */
    pubip: (() => {
      const st = () => (state.pubip ??= {});
      const uplinks = (t: number) => wz.wanOverview(running(), Math.floor((t - state.start) / 1000)).uplinks;
      const view = (t: number) => ok(pubipMock.status(st(), uplinks(t), t));
      return {
        status: () => call('orbo.pubip.status', view),
        lookup: (id) =>
          call('orbo.pubip.lookup', (t) => {
            if (!uplinks(t).some((u) => u.interface === id))
              return err('not-found', 'no such uplink', {
                call: 'orbo.pubip.lookup',
                fields: { interface: 'not-found' },
              });
            pubipMock.lookup(st(), id, t);
            return view(t);
          }),
        configure: (auto) =>
          call('orbo.pubip.configure', (t) => {
            pubipMock.configure(st(), auto, uplinks(t), t);
            return view(t);
          }),
      };
    })(),

    /* guided connection check (#357): see mock/check.ts. */
    check: (() => {
      const view = (t: number) =>
        ok(
          checkMock.status(
            state.check ?? {},
            wz.wanOverview(running(), Math.floor((t - state.start) / 1000)),
            t,
          ),
        );
      return {
        status: () => call('orbo.check.status', view),
        start: () =>
          call('orbo.check.start', (t) => {
            const now = view(t);
            if (now.ok && now.data.running) return now;
            state.check = { ...state.check, started: t };
            return view(t);
          }),
        tool: (kind, host) =>
          call('orbo.check.tool', (t) => {
            const name = 'orbo.check.tool';
            if (!checkMock.validHost(host))
              return err('invalid', 'nothing was run', {
                call: name,
                fields: { host: host ? 'bad-value' : 'required' },
              });
            const now = view(t);
            if (now.ok && now.data.tool?.running)
              return err('conflict', 'a test is still running', { call: name });
            state.check = { ...state.check, tool: { kind, host, started: t } };
            return view(t);
          }),
      };
    })(),

    /* accounts (#257) */
    accounts: {
      list: () => call('orbo.accounts.list', () => ok(withTwoStep(acc.list(accounts())))),
      add: (a) =>
        call('orbo.accounts.add', () => map(acc.add(accounts(), a, 'orbo.accounts.add'), withTwoStep)),
      update: (username, changes) =>
        call('orbo.accounts.update', () =>
          map(acc.update(accounts(), username, changes, 'orbo.accounts.update'), withTwoStep),
        ),
      remove: (username) =>
        call('orbo.accounts.remove', () => {
          const r = acc.remove(accounts(), username, 'orbo.accounts.remove');
          // rpcd keeps a removed account's sessions until they time out; the demo ends them now.
          if (r.ok && state.session?.username === username) state.session = null;
          if (r.ok) delete state.twostep?.users[username];
          return map(r, withTwoStep);
        }),
    },

    /* two-step sign-in (#395): see mock/twostep.ts for the codes the demo accepts. */
    twostep: ts.mockTwoStep(
      call,
      () => (state.twostep ??= { users: {} }),
      () => state.session,
    ),

    /* home assistant (#258): not set up in the demo home; see mock/homeassistant.ts. */
    homeassistant: (() => {
      const st = () => (state.homeassistant ??= {});
      const client = () => (state.installed.mqtt_tls ? 'ssl' : state.installed.mqtt ? 'nossl' : null);
      const invalid = (name: string, i: Pick<ApiError, 'kind' | 'message' | 'fields'>) =>
        err(i.kind, i.message, { call: name, code: 2, ...(i.fields ? { fields: i.fields } : {}) });
      return {
        status: () => call('orbo.homeassistant.status', (t) => ok(haMock.status(st(), client(), t))),
        configure: (input) =>
          call('orbo.homeassistant.configure', (t) => {
            const bad = haMock.configure(st(), input, client(), t);
            return bad ? invalid('orbo.homeassistant.configure', bad) : ok(haMock.status(st(), client(), t));
          }),
        test: (input) =>
          call(
            'orbo.homeassistant.test',
            () => {
              const r = haMock.test(st(), input, client());
              return 'kind' in r ? invalid('orbo.homeassistant.test', r) : ok(r);
            },
            { delay: (opts.latency ?? 0) + 600 },
          ),
      };
    })(),

    /* data allowance (#363): see mock/allowance.ts. */
    allowance: (() => {
      const st = (t: number) => (state.allowance ??= allowanceMock.demoAllowance(t));
      const ids = () => wz.wanOverview(running(), 0).uplinks.map((u) => u.interface);
      return {
        status: () => call('orbo.allowance.status', (t) => ok(allowanceMock.view(st(t), ids(), t))),
        set: (input) =>
          call('orbo.allowance.set', (t) => {
            const bad = allowanceMock.set(st(t), input, ids(), t);
            return bad
              ? err(bad.kind, bad.message, { call: 'orbo.allowance.set', fields: bad.fields })
              : ok(allowanceMock.view(st(t), ids(), t));
          }),
        lift: (uplink, lifted) =>
          call('orbo.allowance.lift', (t) => {
            const a = st(t)[uplink];
            if (!a)
              return err('not-found', `no data allowance on ${uplink}`, { call: 'orbo.allowance.lift' });
            a.lifted = lifted;
            return ok(allowanceMock.view(st(t), ids(), t));
          }),
      };
    })(),

    /* change history (#399): see mock/history.ts. */
    history: {
      list: (o) =>
        call('orbo.history.list', () =>
          ok(
            histMock.page(
              histList(),
              state.committed,
              bkMock.entries(bkSt(), state.start).map((b) => b.id),
              o,
            ),
          ),
        ),
      undo: (id, label) =>
        call<ApplyStatus>('orbo.history.undo', (t) => {
          const name = 'orbo.history.undo';
          if (busyApply()) return err('conflict', 'a change set is waiting for confirmation', { call: name });
          if (state.apply.sets.length)
            return err('conflict', 'other changes are pending', {
              call: name,
              fields: { changes: 'pending' },
            });
          const plan = histMock.undoPlan(histList(), id, state.committed);
          if (!plan)
            return err('not-found', 'no such entry', { call: name, code: 4, fields: { id: 'not-found' } });
          if ('reason' in plan)
            return err('invalid', `cannot be undone: ${plan.reason}`, {
              call: name,
              code: 2,
              fields: { id: plan.reason },
            });
          return stageSet(name, plan.ops, label ?? '') ?? status(t);
        }),
    },
  };
}

function demoStorage(): Storage | null {
  try {
    return typeof sessionStorage === 'undefined' ? null : sessionStorage;
  } catch {
    return null;
  }
}

export const backend: MockBackend = createMockBackend({
  storage: demoStorage(),
  latency: __ORBO_DEMO__ ? 120 : 0,
  scanLatency: __ORBO_DEMO__ ? 2500 : 0,
});

/** Restore the demo fixtures ("Restart demo" in the demo banner). */
export function resetDemo(): void {
  backend.demo.reset();
}

if (__ORBO_DEMO__ && typeof window !== 'undefined') {
  (window as unknown as { __orboDemo: DemoControls }).__orboDemo = backend.demo;
}
