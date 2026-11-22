// Mock backend for the demo build and tests. This is the minimal skeleton that satisfies the
// contract; fixtures and simulations (traffic, safe apply with rollback) land with #7.
import type { Backend } from '../api/contract';
import { err, ok } from '../api/errors';
import type { ApplyStatus } from '../api/types';

const idle: ApplyStatus = { state: 'idle', changes: 0, checks: [] };
const todo = async () => err('not-found', 'Not in the mock yet (#7)');

export function createMockBackend(): Backend {
  let loggedIn = false;
  return {
    kind: 'mock',
    session: {
      async login(username, password) {
        if (username !== 'root' || password.length === 0) return err('permission-denied', 'Wrong password');
        loggedIn = true;
        return ok({ ubus_rpc_session: 'mock', timeout: 1800, expires: 1800, data: { username } });
      },
      logout: async () => ((loggedIn = false), ok(undefined)),
      resume: async () => ok(loggedIn),
      onExpired: () => {},
    },
    system: { board: todo, info: todo, reboot: async () => ok(undefined) },
    uci: { get: todo, section: todo },
    apply: {
      stage: todo,
      diff: async () => ok([]),
      discard: async () => ok(idle),
      apply: todo,
      status: async () => ok(idle),
      keep: async () => ok(idle),
      revert: async () => ok(idle),
    },
    network: { interfaces: async () => ok([]), devices: async () => ok({}) },
    wireless: {
      status: async () => ok({}),
      info: todo,
      stations: async () => ok([]),
      scan: async () => ok([]),
    },
    hosts: { leases: async () => ok({ dhcp_leases: [], dhcp6_leases: [] }), hints: async () => ok({}) },
    features: { list: async () => ok([]), install: todo, job: todo },
  };
}

export const backend: Backend = createMockBackend();
