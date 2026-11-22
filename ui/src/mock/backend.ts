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
import { err, ok, type ApiError, type Result } from '../api/errors';
import type { ApplyStatus, FeatureId, HealthCheckId, PackageJob, Session } from '../api/types';
import * as machine from './apply';
import * as clients from './clients';
import { hash, systemClock, type Clock } from './clock';
import { BOOT_UPTIME, FEATURES, REBOOT_SECONDS, initialConfigs, scanFixture } from './fixtures';
import * as rt from './runtime';
import { changesOf, freshAnonName, replay, stageOps, type ChangeSet, type Configs } from './uci';

/** The one password the mock refuses (besides an empty one), for e2e "wrong password" tests. */
export const WRONG_PASSWORD = 'wrong';
export const STORAGE_KEY = 'orbo.demo';
const SESSION_TIMEOUT = 1800;
/** How long `features.install` takes, ms. */
export const INSTALL_MS = 6000;
const STATE_VERSION = 1;

interface MockSession {
  id: string;
  username: string;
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
  /** While set and in the future, the router is rebooting and unreachable. */
  rebootUntil?: number;
  // clients (#40)
  /** Names set with `clients.rename` (/etc/orbo/clients.json on the router). */
  clientNames?: clients.ClientNames;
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
  /** Extra time `wireless.scan` takes, ms. Default 0. */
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
    }
    const r = fn(t);
    save();
    // Hand out copies, like JSON over the wire: callers can never mutate the mock's state.
    return r.ok && r.data !== undefined ? ok(JSON.parse(JSON.stringify(r.data)) as T) : r;
  }

  const found = <T>(name: string, v: T | null | undefined, what: string): Result<T> =>
    v === null || v === undefined ? err('not-found', `${what} not found`, { call: name, code: 4 }) : ok(v);

  const status = (t: number): Result<ApplyStatus> => ok(machine.status(state.apply, t));
  const step = (name: string, f: (t: number) => ApiError | null) =>
    call<ApplyStatus>(name, (t) => {
      const e = f(t);
      return e ? toError(e, name) : status(t);
    });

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
    if (p >= 1) state.installed[j.feature] = true;
    return {
      id,
      state: p >= 1 ? 'done' : 'running',
      progress: Math.round(p * 100) / 100,
      log: lines.slice(0, shown),
    };
  }

  const demo: DemoControls = {
    reset() {
      state = freshState(clock.now(), seed);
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
  };

  save();

  return {
    kind: 'mock',
    demo,

    session: {
      login: (username, password, opts) =>
        call<Session>(
          'session.login',
          (t) => {
            if (username !== 'root' || !password || password === WRONG_PASSWORD)
              return err('permission-denied', 'Access denied', { call: 'session.login', code: -32002 });
            const timeout = opts?.timeout ?? SESSION_TIMEOUT;
            state.session = { id: sessionId(), username, timeout, expiresAt: t + timeout * 1000 };
            return ok({
              ubus_rpc_session: state.session.id,
              timeout,
              expires: timeout,
              data: { username },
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
          const e = machine.stage(state.apply, set);
          return e ? toError(e, 'orbo.apply.stage') : status(t);
        }),
      diff: () => call('orbo.apply.diff', () => ok(changesOf(state.apply.sets))),
      discard: () => step('orbo.apply.discard', () => machine.discard(state.apply)),
      apply: (timeout) => step('orbo.apply.apply', (t) => machine.apply(state.apply, t, timeout)),
      status: () => call<ApplyStatus>('orbo.apply.status', status),
      keep: () =>
        step('orbo.apply.keep', (t) =>
          machine.keep(state.apply, t, (sets) => {
            state.committed = replay(state.committed, sets);
          }),
        ),
      revert: () => step('orbo.apply.revert', (t) => machine.revert(state.apply, t)),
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
      scan: (device) =>
        call(
          'iwinfo.scan',
          () => {
            const band = rt.scanBand(ctx(), device);
            return band
              ? ok(scanFixture(band))
              : err('not-found', `Device "${device}" not found`, { call: 'iwinfo.scan' });
          },
          { delay: (opts.latency ?? 0) + (opts.scanLatency ?? 0) },
        ),
    },

    hosts: {
      leases: () => call('luci-rpc.getDHCPLeases', () => ok(rt.leases(ctx()))),
      hints: () => call('luci-rpc.getHostHints', () => ok(rt.hints(ctx()))),
    },

    // clients (#40)
    clients: (() => {
      const names = () => (state.clientNames ??= {});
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
          const e = machine.stage(state.apply, { label: label || p.label, ops: r.ops });
          return e ? toError(e, name) : status(t);
        });
      return {
        list: () => call('orbo.clients.list', () => ok(clients.list(ctx(), names()))),
        get: (rawMac) =>
          call('orbo.clients.get', () => {
            const mac = clients.normMac(rawMac);
            if (!mac) return badMac('orbo.clients.get', rawMac);
            return found('orbo.clients.get', clients.detail(ctx(), names(), mac), `Client ${mac}`);
          }),
        rename: (rawMac, name) =>
          call('orbo.clients.rename', () => {
            const mac = clients.normMac(rawMac);
            if (!mac) return badMac('orbo.clients.rename', rawMac);
            const bad = clients.checkName(name);
            if (bad)
              return err('invalid', 'invalid name', { call: 'orbo.clients.rename', fields: { name: bad } });
            names()[mac] = name.trim() || null;
            const c = clients.list(ctx(), names()).find((x) => x.mac === mac);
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
      job: (id) =>
        call('orbo.packages.job', (t) => found('orbo.packages.job', jobView(id, t), `Job "${id}"`)),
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
