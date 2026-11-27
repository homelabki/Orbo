// fleet (#79): addresses and URLs of other Orbo routers, and the client that talks to their own /ubus
// with sessions of their own (a member's expiry never signs the user out of this router).
import { afterEach, describe, expect, it, vi } from 'vitest';
import { createRouterBackend } from './backend';
import { createMemberClient, hasPort, memberUrl, parseAddress } from './fleet';
import { NULL_SESSION, Rpc } from './rpc';

const MAIN_SID = 'a'.repeat(32);
const MEMBER_SID = 'b'.repeat(32);

describe('addresses', () => {
  it('keeps the forms orbo.fleet accepts, in lower case', () => {
    expect(parseAddress(' 192.168.1.2 ')).toEqual({ address: '192.168.1.2' });
    expect(parseAddress('10.20.0.1:8080')).toEqual({ address: '10.20.0.1:8080' });
    expect(parseAddress('[FD00::1]')).toEqual({ address: '[fd00::1]' });
    expect(parseAddress('[fd00::1]:8889')).toEqual({ address: '[fd00::1]:8889' });
    expect(parseAddress('[::ffff:192.168.1.2]')).toEqual({ address: '[::ffff:192.168.1.2]' });
    expect(parseAddress('Garage.LAN')).toEqual({ address: 'garage.lan' });
  });

  it('refuses the rest like router/lib/orbo/fleet.uc', () => {
    expect(parseAddress('')).toEqual({ error: 'required' });
    for (const bad of [
      'fd00::1',
      '[1::2::3]',
      '[1:2:3:4:5:6:7]',
      '192.168.1.256',
      '192.168.1',
      '10.0.0.1:0',
      '10.0.0.1:65536',
      '10.0.0.1:',
      'http://192.168.1.2',
      '192.168.1.2/ubus',
      'my router',
      '-router',
    ])
      expect(parseAddress(bad), bad).toEqual({ error: 'bad-value' });
  });

  it('builds the URL in the page scheme: 8888 over HTTP, 8889 over HTTPS, unless a port is given', () => {
    expect(memberUrl('192.168.1.2', 'http:')).toBe('http://192.168.1.2:8888');
    expect(memberUrl('192.168.1.2', 'https:')).toBe('https://192.168.1.2:8889');
    expect(memberUrl('[fd00::1]', 'https:')).toBe('https://[fd00::1]:8889');
    expect(memberUrl('[fd00::1]:9000', 'http:')).toBe('http://[fd00::1]:9000');
    expect(memberUrl('garage.lan:8080', 'https:')).toBe('https://garage.lan:8080');
    expect(hasPort('[fd00::1]')).toBe(false);
    expect(hasPort('garage.lan')).toBe(false);
  });
});

type Reply = (params: unknown[]) => unknown;

/** A fetch that answers per URL; records every call as [url, params]. */
function router(routes: Record<string, Reply>) {
  const calls: [string, unknown[]][] = [];
  const f = vi.fn(async (url: unknown, init?: RequestInit) => {
    const u = String(url);
    const body = JSON.parse(String(init?.body)) as { id: number; params: unknown[] };
    calls.push([u, body.params]);
    const reply = routes[u];
    if (!reply) throw new TypeError('Failed to fetch');
    const r = reply(body.params);
    if (r instanceof Error) throw r;
    return new Response(JSON.stringify({ jsonrpc: '2.0', id: body.id, ...(r as object) }));
  });
  return { f: f as unknown as typeof fetch, calls };
}

const ok = (data: unknown = {}) => ({ result: [0, data] });
const expired = { error: { code: -32002, message: 'Access denied' } };

const BOARD = {
  hostname: 'garage',
  model: 'Demo AX1800',
  release: { version: '25.12.0' },
};
const INFO = { uptime: 3600, memory: { total: 1000, free: 200, buffered: 50, available: 400 } };

describe('member client', () => {
  const GARAGE = 'http://192.168.1.2:8888/ubus';

  it('signs in on the other router and returns its session', async () => {
    const { f, calls } = router({ [GARAGE]: () => ok({ ubus_rpc_session: MEMBER_SID, timeout: 1800 }) });
    const m = createMemberClient({ fetch: f, protocol: 'http:' });
    expect(await m.login('192.168.1.2', 'root', 'pw')).toEqual({
      ok: true,
      data: { session: MEMBER_SID, timeout: 1800 },
    });
    expect(calls).toEqual([
      [GARAGE, [NULL_SESSION, 'session', 'login', { username: 'root', password: 'pw', timeout: 1800 }]],
    ]);
  });

  it('wrong password: permission-denied', async () => {
    const { f } = router({ [GARAGE]: () => ({ result: [6] }) });
    const r = await createMemberClient({ fetch: f, protocol: 'http:' }).login('192.168.1.2', 'root', 'x');
    expect(!r.ok && r.error.kind).toBe('permission-denied');
  });

  it('overview: board, info, clients online and internet with the member session', async () => {
    const { f, calls } = router({
      [GARAGE]: (p) => {
        const m = `${String(p[1])} ${String(p[2])}`;
        if (m === 'system board') return ok(BOARD);
        if (m === 'system info') return ok(INFO);
        if (m === 'orbo.clients list')
          return ok({ clients: [{ online: true }, { online: false }, { online: true }] });
        if (m === 'orbo.wan status') return ok({ uplinks: [{ up: true, mwan3: 'online' }], modems: [] });
        return { result: [3] };
      },
    });
    const r = await createMemberClient({ fetch: f, protocol: 'http:' }).overview('192.168.1.2', MEMBER_SID);
    expect(r).toEqual({
      ok: true,
      data: {
        hostname: 'garage',
        model: 'Demo AX1800',
        version: '25.12.0',
        uptime: 3600,
        memory: { total: 1000, available: 400 },
        clients: 2,
        internet: true,
      },
    });
    expect(calls.every(([u, p]) => u === GARAGE && p[0] === MEMBER_SID)).toBe(true);
  });

  it('overview without Orbo plugins still shows the board', async () => {
    const { f } = router({
      [GARAGE]: (p) => (p[1] === 'system' ? ok(p[2] === 'board' ? BOARD : INFO) : { result: [3] }),
    });
    const r = await createMemberClient({ fetch: f, protocol: 'http:' }).overview('192.168.1.2', MEMBER_SID);
    expect(r.ok && r.data).toMatchObject({ hostname: 'garage', memory: { available: 400 } });
    expect(r.ok && 'clients' in r.data).toBe(false);
    expect(r.ok && 'internet' in r.data).toBe(false);
  });

  it('an unreachable router (or one without CORS) is a network error', async () => {
    const { f } = router({});
    const r = await createMemberClient({ fetch: f, protocol: 'https:' }).overview('10.20.0.1', MEMBER_SID);
    expect(!r.ok && r.error.kind).toBe('network');
  });
});

describe('a member session expiring', () => {
  afterEach(() => {
    vi.unstubAllGlobals();
    sessionStorage.clear();
  });

  it('never signs the user out of this router', async () => {
    const GARAGE = `${location.protocol === 'https:' ? 'https' : 'http'}://192.168.1.2:${location.protocol === 'https:' ? 8889 : 8888}/ubus`;
    const { f, calls } = router({
      '/ubus': (p) =>
        p[1] === 'session' && p[2] === 'login'
          ? ok({ ubus_rpc_session: MAIN_SID, timeout: 1800 })
          : ok(BOARD),
      [GARAGE]: (p) =>
        p[1] === 'session' && p[2] === 'login'
          ? ok({ ubus_rpc_session: MEMBER_SID, timeout: 1800 })
          : expired,
    });
    vi.stubGlobal('fetch', f);
    const rpc = new Rpc();
    const b = createRouterBackend(rpc);
    const onExpired = vi.fn();
    b.session.onExpired(onExpired);

    expect((await b.session.login('root', 'main-pw')).ok).toBe(true);
    const s = await b.fleet.login('192.168.1.2', 'root', 'garage-pw');
    expect(s.ok && s.data.session).toBe(MEMBER_SID);
    expect(rpc.session).toBe(MAIN_SID);

    const r = await b.fleet.overview('192.168.1.2', MEMBER_SID);
    expect(!r.ok && r.error.kind).toBe('session-expired');
    expect(onExpired).not.toHaveBeenCalled();
    expect(rpc.session).toBe(MAIN_SID);
    expect(sessionStorage.getItem('orbo.session')).toBe(MAIN_SID);

    // This router still answers with its own session.
    expect((await b.system.board()).ok).toBe(true);
    expect(calls.at(-1)).toEqual(['/ubus', [MAIN_SID, 'system', 'board', {}]]);
  });
});
