import { describe, expect, it, vi } from 'vitest';
import { Rpc, NULL_SESSION } from './rpc';
import { createRouterBackend } from './backend';

function fakeFetch(responses: unknown[]) {
  const calls: unknown[] = [];
  const f = vi.fn(async (_url: unknown, init?: RequestInit) => {
    calls.push(JSON.parse(String(init?.body)));
    const next = responses.shift();
    if (next instanceof Error) throw next;
    return new Response(JSON.stringify(next));
  });
  return { f: f as unknown as typeof fetch, calls };
}

describe('Rpc', () => {
  it('sends the session, object, method and args', async () => {
    const { f, calls } = fakeFetch([{ jsonrpc: '2.0', id: 1, result: [0, { a: 1 }] }]);
    const rpc = new Rpc({ fetch: f });
    const r = await rpc.call('system', 'board', { x: 1 });
    expect(r).toEqual({ ok: true, data: { a: 1 } });
    expect(calls[0]).toMatchObject({ method: 'call', params: [NULL_SESSION, 'system', 'board', { x: 1 }] });
  });

  it('maps ubus status codes', async () => {
    const { f } = fakeFetch([{ jsonrpc: '2.0', id: 1, result: [6] }]);
    const r = await new Rpc({ fetch: f }).call('uci', 'get');
    expect(r.ok).toBe(false);
    if (!r.ok) expect(r.error).toMatchObject({ kind: 'permission-denied', call: 'uci.get', code: 6 });
  });

  // #310: uhttpd-mod-ubus forwards a plugin's body with a non-zero status (the legacy `call` result
  // array); a status 2 without one is rpcd refusing an undeclared argument before the plugin ran.
  it('says why a status 2 has no body', async () => {
    const { f } = fakeFetch([{ jsonrpc: '2.0', id: 1, result: [2] }]);
    const r = await new Rpc({ fetch: f }).call('orbo.terminal', 'open', { tls: false, host: 'x' });
    expect(!r.ok && r.error).toEqual({
      kind: 'invalid',
      message:
        'ubus status 2 (invalid argument, no details: rpcd refuses arguments the method does not declare)',
      call: 'orbo.terminal.open',
      code: 2,
    });
  });

  it('uses the structured error body of Orbo plugins', async () => {
    const { f } = fakeFetch([
      {
        jsonrpc: '2.0',
        id: 1,
        result: [
          2,
          {
            error: {
              kind: 'invalid',
              message: 'invalid change set',
              fields: { 'ops.0.section': 'not-found' },
            },
          },
        ],
      },
      { jsonrpc: '2.0', id: 2, result: [9, { error: { kind: 'conflict', message: 'busy' } }] },
      { jsonrpc: '2.0', id: 3, result: [9, { error: { kind: 'session-expired', message: 'nope' } }] },
    ]);
    const rpc = new Rpc({ fetch: f });
    const r1 = await rpc.call('orbo.apply', 'stage');
    expect(!r1.ok && r1.error).toEqual({
      kind: 'invalid',
      message: 'invalid change set',
      call: 'orbo.apply.stage',
      code: 2,
      fields: { 'ops.0.section': 'not-found' },
    });
    const r2 = await rpc.call('orbo.apply', 'apply');
    expect(!r2.ok && r2.error).toEqual({
      kind: 'conflict',
      message: 'busy',
      call: 'orbo.apply.apply',
      code: 9,
    });
    const r3 = await rpc.call('orbo.apply', 'keep');
    expect(!r3.ok && r3.error.kind).toBe('unknown');
  });

  it('treats Access denied with a session as expiry and notifies once', async () => {
    const { f } = fakeFetch([{ jsonrpc: '2.0', id: 1, error: { code: -32002, message: 'Access denied' } }]);
    const rpc = new Rpc({ fetch: f });
    rpc.session = 'abc';
    const expired = vi.fn();
    rpc.onSessionExpired = expired;
    const r = await rpc.call('system', 'info');
    expect(!r.ok && r.error.kind).toBe('session-expired');
    expect(rpc.session).toBe(NULL_SESSION);
    expect(expired).toHaveBeenCalledOnce();
  });

  it('maps fetch failures to network errors', async () => {
    const { f } = fakeFetch([new TypeError('Failed to fetch')]);
    const r = await new Rpc({ fetch: f }).call('system', 'info');
    expect(!r.ok && r.error.kind).toBe('network');
  });
});

describe('router backend', () => {
  it('stores the session after login and unwraps uci values', async () => {
    const { f, calls } = fakeFetch([
      { jsonrpc: '2.0', id: 1, result: [0, { ubus_rpc_session: 'sid1', timeout: 1800, expires: 1800 }] },
      { jsonrpc: '2.0', id: 2, result: [0, { values: { lan: { '.type': 'interface' } } }] },
    ]);
    const b = createRouterBackend(new Rpc({ fetch: f }));
    expect((await b.session.login('root', 'pw')).ok).toBe(true);
    const cfg = await b.uci.get('network');
    expect(cfg).toEqual({ ok: true, data: { lan: { '.type': 'interface' } } });
    expect((calls[1] as { params: unknown[] }).params[0]).toBe('sid1');
  });

  it('asks rpcd for the requested idle timeout at login', async () => {
    const { f, calls } = fakeFetch([
      { jsonrpc: '2.0', id: 1, result: [0, { ubus_rpc_session: 'sid1', timeout: 43200, expires: 43200 }] },
    ]);
    const b = createRouterBackend(new Rpc({ fetch: f }));
    await b.session.login('root', 'pw', { timeout: 43200 });
    expect((calls[0] as { params: unknown[] }).params[3]).toMatchObject({ username: 'root', timeout: 43200 });
  });
});
