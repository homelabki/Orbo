// Real backend: the Backend interface over JSON-RPC to rpcd. Wire calls are listed in docs/api.md.
import type { Backend } from './contract';
import { map, ok, type Result } from './errors';
import { NULL_SESSION, Rpc } from './rpc';
import type {
  ApplyStatus,
  AssocStation,
  EventFilter,
  Feature,
  NetworkInterface,
  PendingChange,
  ScanResult,
  Session,
  UciConfig,
  UciSection,
} from './types';

const STORE_KEY = 'orbo.session';
/** Idle timeout requested at login (seconds). Any call refreshes it. */
const SESSION_TIMEOUT = 1800;

function stored(): string | null {
  try {
    return sessionStorage.getItem(STORE_KEY);
  } catch {
    return null;
  }
}
function store(sid: string | null) {
  try {
    if (sid) sessionStorage.setItem(STORE_KEY, sid);
    else sessionStorage.removeItem(STORE_KEY);
  } catch {
    /* private mode: the session lives in memory only */
  }
}

/** events (#63): `orbo.events list` arguments; `type` is always an array on the wire. */
export function eventArgs(f: EventFilter): Record<string, unknown> {
  const a: Record<string, unknown> = {};
  if (f.type !== undefined) a.type = Array.isArray(f.type) ? f.type : [f.type];
  if (f.client) a.client = f.client;
  if (f.since) a.since = f.since;
  if (f.limit) a.limit = f.limit;
  return a;
}

export function createRouterBackend(rpc = new Rpc()): Backend {
  rpc.session = stored() ?? NULL_SESSION;
  const call = rpc.call.bind(rpc);
  const expiredHandlers = new Set<() => void>();
  rpc.onSessionExpired = () => {
    store(null);
    expiredHandlers.forEach((h) => h());
  };
  const status = (method: string, args: object = {}) => call<ApplyStatus>('orbo.apply', method, args);
  const empty = (r: Result<unknown>): Result<void> => map(r, () => undefined);

  return {
    kind: 'router',

    session: {
      async login(username, password, opts) {
        rpc.session = NULL_SESSION;
        const timeout = opts?.timeout ?? SESSION_TIMEOUT;
        const r = await call<Session>('session', 'login', { username, password, timeout });
        if (r.ok) {
          rpc.session = r.data.ubus_rpc_session;
          store(rpc.session);
        }
        return r;
      },
      async logout() {
        const r = await call('session', 'destroy');
        rpc.session = NULL_SESSION;
        store(null);
        return empty(r);
      },
      async resume() {
        if (rpc.session === NULL_SESSION) return ok(false);
        const r = await call<{ access: boolean }>('session', 'access', {
          scope: 'ubus',
          object: 'orbo.apply',
          function: 'status',
        });
        if (!r.ok) return r.error.kind === 'session-expired' ? ok(false) : r;
        return ok(r.data.access === true);
      },
      onExpired(handler) {
        expiredHandlers.add(handler);
      },
    },

    system: {
      board: () => call('system', 'board'),
      info: () => call('system', 'info'),
      reboot: async () => empty(await call('system', 'reboot')),
    },

    uci: {
      get: async (config) =>
        map(await call<{ values: UciConfig }>('uci', 'get', { config }), (d) => d.values),
      section: async (config, section) =>
        map(await call<{ values: UciSection }>('uci', 'get', { config, section }), (d) => d.values),
    },

    apply: {
      stage: (ops, label) => status('stage', label ? { ops, label } : { ops }),
      diff: async () => map(await call<{ changes: PendingChange[] }>('orbo.apply', 'diff'), (d) => d.changes),
      discard: () => status('discard'),
      apply: (timeout = 60) => status('apply', { timeout }),
      status: () => status('status'),
      keep: () => status('keep'),
      revert: () => status('revert'),
    },

    network: {
      interfaces: async () =>
        map(await call<{ interface: NetworkInterface[] }>('network.interface', 'dump'), (d) => d.interface),
      devices: () => call('network.device', 'status'),
    },

    wireless: {
      status: () => call('network.wireless', 'status'),
      info: (device) => call('iwinfo', 'info', { device }),
      stations: async (device) =>
        map(await call<{ results: AssocStation[] }>('iwinfo', 'assoclist', { device }), (d) => d.results),
      scan: async (device) =>
        map(
          await call<{ results: ScanResult[] }>('iwinfo', 'scan', { device }, { timeoutMs: 30_000 }),
          (d) => d.results,
        ),
    },

    hosts: {
      leases: () => call('luci-rpc', 'getDHCPLeases'),
      hints: () => call('luci-rpc', 'getHostHints'),
    },

    features: {
      list: async () =>
        map(await call<{ features: Feature[] }>('orbo.packages', 'features'), (d) => d.features),
      install: (id) => call('orbo.packages', 'install', { feature: id }),
      job: (id) => call('orbo.packages', 'job', { id }),
    },

    // events (#63)
    events: {
      list: (filter = {}) => call('orbo.events', 'list', eventArgs(filter)),
      summary: (since) => call('orbo.events', 'summary', since ? { since } : {}),
    },
  };
}

export const backend: Backend = createRouterBackend();
