// fleet (#79): the browser talks to another Orbo router through that router's own `/ubus`, with a
// session of its own. A separate `Rpc` per call: its session and its expiry never touch the
// session of the router serving this page. The other router needs "Let another Orbo router show
// this one" on (`orbo.main.fleet_cors` → `uhttpd.orbo.ubus_cors`), else the browser blocks the call
// and it fails like an unreachable router (`network`).
import { map, ok, type Result } from './errors';
import { Rpc } from './rpc';
import type { FleetMember } from './contract'; // fleet bulk (#172)
import type {
  ApplyStatus,
  BoardInfo,
  Client,
  FleetOverview,
  FleetSession,
  SystemInfo,
  UciConfig,
  WanOverview,
} from './types';

/** Orbo's own ports: HTTP 8888, HTTPS 8889 (uci-defaults/90-orbo). */
export const ORBO_HTTP_PORT = 8888;
export const ORBO_HTTPS_PORT = 8889;
/** Idle timeout asked at sign-in, seconds; the 30 s refresh keeps it alive while the screen is open. */
export const MEMBER_SESSION_TIMEOUT = 1800;
const MEMBER_TIMEOUT_MS = 8000;

/** At most this many other routers (router/lib/orbo/fleet.uc). */
export const FLEET_MAX = 32;
export const FLEET_NAME_MAX = 64;

const IPV4 = /^(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(\.(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$/;
const LABEL = /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/;

function isIpv6(s: string): boolean {
  if (s.length < 2 || s.length > 45 || !/^[0-9a-f:.]+$/.test(s)) return false;
  const halves = s.split('::');
  if (halves.length > 2) return false;
  let groups = 0;
  for (const [i, h] of halves.entries()) {
    if (h === '') continue;
    const parts = h.split(':');
    for (const [j, p] of parts.entries()) {
      const last = i === halves.length - 1 && j === parts.length - 1;
      if (last && p.includes('.')) {
        if (!IPV4.test(p)) return false;
        groups += 2;
      } else if (/^[0-9a-f]{1,4}$/.test(p)) groups++;
      else return false;
    }
  }
  return halves.length === 2 ? groups <= 7 : groups === 8;
}

const isHostname = (s: string) =>
  s.length <= 253 && !/^[0-9.]+$/.test(s) && s.split('.').every((l) => LABEL.test(l));

/**
 * The address in its stored form (lower case), or the error code `orbo.fleet add` would give:
 * IPv4, `[IPv6]` or a host name, each with an optional `:port`. Same rules as router/lib/orbo/fleet.uc.
 */
export function parseAddress(
  v: string,
): { address: string } | { error: 'required' | 'bad-value' | 'too-long' } {
  const s = v.trim().toLowerCase();
  if (!s) return { error: 'required' };
  if (s.length > 261) return { error: 'too-long' };
  let host: string;
  let port: string | undefined;
  const m6 = /^\[([^\]]*)\](:(\d+))?$/.exec(s);
  if (m6) {
    if (!isIpv6(m6[1]!)) return { error: 'bad-value' };
    host = `[${m6[1]}]`;
    port = m6[3];
  } else {
    const parts = s.split(':');
    if (parts.length > 2) return { error: 'bad-value' };
    host = parts[0]!;
    port = parts[1];
    if (!IPV4.test(host) && !isHostname(host)) return { error: 'bad-value' };
  }
  if (port === undefined) return { address: host };
  const n = /^\d{1,5}$/.test(port) ? Number(port) : 0;
  if (n < 1 || n > 65535) return { error: 'bad-value' };
  return { address: `${host}:${n}` };
}

/** True when the address names its own port: `10.0.0.1:8080`, `[fd00::1]:8889`. */
export function hasPort(address: string): boolean {
  return /\]:\d+$/.test(address) || /^[^[\]:]+:\d+$/.test(address);
}

/**
 * Base URL of another Orbo router's UI, in the scheme of this page (`http:` or `https:`):
 * port 8888 over HTTP, 8889 over HTTPS, unless the address has one.
 */
export function memberUrl(address: string, protocol = pageProtocol()): string {
  const scheme = protocol === 'https:' ? 'https:' : 'http:';
  if (hasPort(address)) return `${scheme}//${address}`;
  return `${scheme}//${address}:${scheme === 'https:' ? ORBO_HTTPS_PORT : ORBO_HTTP_PORT}`;
}

function pageProtocol(): string {
  return typeof location === 'undefined' ? 'http:' : location.protocol;
}

/** Any uplink carrying or ready to carry traffic (as the dashboard reads `orbo.wan status`). */
export function internetUp(w: WanOverview): boolean {
  return w.uplinks.some((u) => u.up && u.mwan3 !== 'offline' && u.mwan3 !== 'disabled');
}

export interface MemberOptions {
  fetch?: typeof fetch;
  protocol?: string;
  timeoutMs?: number;
}

/** login / overview / logout against other Orbo routers. */
export function createMemberClient(opts: MemberOptions = {}) {
  const rpc = (address: string, session?: string) => {
    const r = new Rpc({
      url: `${memberUrl(address, opts.protocol)}/ubus`,
      timeoutMs: opts.timeoutMs ?? MEMBER_TIMEOUT_MS,
      ...(opts.fetch ? { fetch: opts.fetch } : {}),
    });
    if (session) r.session = session;
    return r;
  };

  return {
    async login(address: string, username: string, password: string): Promise<Result<FleetSession>> {
      const r = await rpc(address).call<{ ubus_rpc_session: string; timeout: number }>('session', 'login', {
        username,
        password,
        timeout: MEMBER_SESSION_TIMEOUT,
      });
      return map(r, (d) => ({ session: d.ubus_rpc_session, timeout: d.timeout }));
    },

    async overview(address: string, session: string): Promise<Result<FleetOverview>> {
      const c = rpc(address, session);
      // Board first: it says whether the router answers and the session is still valid.
      const board = await c.call<BoardInfo>('system', 'board');
      if (!board.ok) return board;
      const [info, clients, wan] = await Promise.all([
        c.call<SystemInfo>('system', 'info'),
        c.call<{ clients: Client[] }>('orbo.clients', 'list'),
        c.call<WanOverview>('orbo.wan', 'status'),
      ]);
      if (!info.ok) return info;
      const m = info.data.memory;
      return ok({
        hostname: board.data.hostname,
        model: board.data.model,
        version: board.data.release?.version ?? '',
        uptime: info.data.uptime,
        memory: { total: m.total, available: m.available ?? m.free + (m.buffered ?? 0) + (m.cached ?? 0) },
        ...(clients.ok ? { clients: clients.data.clients.filter((x) => x.online).length } : {}),
        ...(wan.ok ? { internet: internetUp(wan.data) } : {}),
      });
    },

    async logout(address: string, session: string): Promise<Result<void>> {
      return map(await rpc(address, session).call('session', 'destroy'), () => undefined);
    },

    /* fleet bulk (#172): the same wire calls as this router's own backend. */
    member(address: string, session: string): FleetMember {
      const c = rpc(address, session);
      const call = c.call.bind(c);
      const st = (method: string, args: object = {}) => call<ApplyStatus>('orbo.apply', method, args);
      const sys = 'orbo.system';
      return {
        uci: {
          get: async (config) =>
            map(await call<{ values: UciConfig }>('uci', 'get', { config }), (d) => d.values),
        },
        apply: {
          stage: (ops, label) => st('stage', label ? { ops, label } : { ops }),
          discard: () => st('discard'),
          apply: (timeout = 60) => st('apply', { timeout }),
          status: () => st('status'),
          keep: () => st('keep'),
        },
        maintenance: {
          status: () => call(sys, 'status'),
          uploadStart: (kind, size) => call(sys, 'uploadStart', { kind, size }),
          uploadChunk: (offset, data) => call(sys, 'uploadChunk', { offset, data }, { timeoutMs: 30_000 }),
          uploadCancel: () => call(sys, 'uploadCancel'),
          firmwareCheck: () => call(sys, 'firmwareCheck', {}, { timeoutMs: 60_000 }),
          sysupgrade: (o) => call(sys, 'sysupgrade', { wipe: !o.keep }),
        },
      };
    },
  };
}
