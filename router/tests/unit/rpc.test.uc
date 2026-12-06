// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// orbo.rpc (#325): the error replies and method wrappers every plugin shares.

'use strict';

import { test, eq, ok, done } from 't';
import * as R from 'orbo.rpc';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_UNKNOWN_ERROR: 9,
	UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

// rpcd's warn() goes to syslog; keep the test output clean.
const logged = [];
global.warn = (s) => push(logged, s);

function request(args) {
	const r = { args, replies: [], deferred: 0 };

	r.reply = (data, code) => push(r.replies, [data, code]);
	r.defer = () => { r.deferred++; return 'deferred'; };
	return r;
}

test('status: one ubus status per kind, unknown for the rest', () => {
	eq(map(['invalid', 'not-found', 'permission-denied', 'timeout', 'conflict', 'unknown', 'no-space', null], R.status),
		[2, 4, 6, 7, 9, 9, 9, 9]);
});

test('kind_of: the kind of a failed call', () => {
	eq(map([2, 4, 6, 7, 9, 10, 1], R.kind_of), ['invalid', 'not-found', 'permission-denied', 'timeout', 'unknown', 'unknown', 'unknown']);
});

test('error: fields and params only when given', () => {
	eq(R.error('invalid', 'bad'), { error: { kind: 'invalid', message: 'bad' } });
	eq(R.error('invalid', 'bad', {}), { error: { kind: 'invalid', message: 'bad' } }, 'empty fields left out');
	eq(R.error('invalid', 'bad', { 'orbo.main.x': 'required' }, { max: 3 }),
		{ error: { kind: 'invalid', message: 'bad', fields: { 'orbo.main.x': 'required' }, params: { max: 3 } } });
});

test('fail: replies to a plain request and returns null', () => {
	const req = request({});

	eq(R.fail(req, 'not-found', 'gone', { id: 'not-found' }), null);
	eq(req.replies, [[{ error: { kind: 'not-found', message: 'gone', fields: { id: 'not-found' } } }, 4]]);
});

test('fail / respond: a deferred context answers once, on_done first', () => {
	const req = request({});
	const seen = [];
	const ctx = { req, done: false, on_done: (c) => push(seen, c.done) };

	R.fail(ctx, 'conflict', 'busy');
	R.respond(ctx, { ok: true });
	eq(req.replies, [[{ error: { kind: 'conflict', message: 'busy' } }, 9]]);
	eq(seen, [true]);

	const ctx2 = { req: request({}), done: false };

	R.respond(ctx2, { ok: true });
	eq(ctx2.req.replies, [[{ ok: true }, 0]], 'OK by default');

	const ctx3 = { req: { reply: () => die('timed out') }, done: false };

	R.respond(ctx3, {});
	ok(ctx3.done, 'a reply after rpcd timed out is swallowed');
});

test('guard: args default to {}, an exception answers unknown and is logged', () => {
	const m = R.guard('orbo.test')((req, args) => args.x ? die('boom') : { args });
	const req = request(null);

	eq(m(req), { args: {} });

	const req2 = request({ x: 1 });

	eq(m(req2), null);
	eq(req2.replies[0][0].error.kind, 'unknown');
	eq(req2.replies[0][1], 9);
	ok(index(logged[-1], 'orbo.test: ') == 0, 'logged with the plugin name');
});

test('deferred: defers until answered, answers unknown on an exception', () => {
	let pending = null;
	const m = R.deferred('orbo.test')((ctx, args) => {
		if (args.now)
			return R.respond(ctx, { now: true, sid: ctx.sid });

		if (args.boom)
			die('boom');

		pending = ctx;
	});

	const a = request({ now: true, ubus_rpc_session: 's1' });

	eq(m(a), null);
	eq(a.replies, [[{ now: true, sid: 's1' }, 0]]);

	const b = request({});

	eq(m(b), 'deferred');
	eq(b.replies, []);
	R.respond(pending, { later: true });
	eq(b.replies, [[{ later: true }, 0]]);

	const c = request({ boom: true });

	eq(m(c), null);
	eq(c.replies[0][0].error.kind, 'unknown');
	eq(c.deferred, 0);
});

test('attempt: an exception in a callback answers unknown once', () => {
	const ctx = { req: request({}), done: false };
	const guard = R.attempt('orbo.test');

	guard(ctx, () => die('late'));
	guard(ctx, () => die('again'));
	eq(length(ctx.req.replies), 1);
	eq(ctx.req.replies[0][0].error.message, 'late');

	const cleaned = [];
	const ctx2 = { req: request({}), done: false };

	R.attempt('orbo.test', (c) => push(cleaned, c.done))(ctx2, () => die('x'));
	eq(cleaned, [false], 'cleanup runs before the answer');
	ok(ctx2.done);

	let ran = false;

	guard({ req: request({}), done: false }, () => { ran = true; });
	ok(ran);
});

test('need_session: invalid without a session', () => {
	const ctx = { req: request({}), done: false, sid: null };

	ok(!R.need_session(ctx));
	eq(ctx.req.replies[0], [{ error: { kind: 'invalid', message: 'ubus_rpc_session required', fields: { ubus_rpc_session: 'required' } } }, 2]);
	ok(R.need_session({ sid: 's' }));
});

test('caller: one connection, deferred calls answered once, a failed call reconnects', () => {
	const made = [], pending = [];
	let refuse = false;
	const connect = (path, timeout) => {
		const c = {
			n: length(made),
			defer: (object, method, args, cb) => {
				if (refuse)
					return null;

				push(pending, [object, method, args, cb]);
				return 'deferred';
			},
		};

		push(made, timeout);
		return c;
	};
	const C = R.caller(connect, 10, R.attempt('orbo.test'));

	eq(C.bus().n, 0);
	eq(C.bus().n, 0, 'kept');
	eq(made, [10]);

	const ctx = { req: request({}), done: false, sid: 's1' };
	const got = [];

	C.acall(ctx, 'uci', 'get', { config: 'x' }, (rc, data) => push(got, [rc, data]));
	eq(pending[0][0], 'uci');
	pending[0][3](0, { values: {} });
	pending[0][3](0, { again: true });
	eq(got, [[0, { values: {} }]], 'once');

	refuse = true;
	C.acall(ctx, 'uci', 'get', {}, (rc, data) => push(got, [rc, data]));
	eq(got[1], [10, null], 'connection failed');
	refuse = false;
	eq(C.bus().n, 1, 'reconnected');

	C.drop();
	eq(C.bus().n, 2, 'dropped');

	const ctx2 = { req: request({}), done: false };

	C.acall(ctx2, 'uci', 'get', {}, () => die('broken'));
	pending[-1][3](0, {});
	eq(ctx2.req.replies[0][0].error.kind, 'unknown', 'callback guarded');
});

test('caller: relay passes orbo.apply\'s answer on', () => {
	const pending = [];
	const C = R.caller(() => ({ defer: (o, m, a, cb) => { push(pending, [o, m, a, cb]); return 'd'; } }), 10, R.attempt('orbo.test'));
	const ctx = () => ({ req: request({}), done: false, sid: 's1' });

	const a = ctx();

	C.relay(a, 'stage', { ops: [] });
	eq(pending[0][0], 'orbo.apply');
	eq(pending[0][2], { ops: [], ubus_rpc_session: 's1' });
	pending[0][3](0, { state: 'staged' });
	eq(a.req.replies, [[{ state: 'staged' }, 0]]);

	const b = ctx();

	C.relay(b, 'stage', {});
	pending[1][3](2, { error: { kind: 'invalid', message: 'x' } });
	eq(b.req.replies, [[{ error: { kind: 'invalid', message: 'x' } }, 2]]);

	const c = ctx();

	C.relay(c, 'status', {});
	pending[2][3](7, null);
	eq(c.req.replies, [[{ error: { kind: 'unknown', message: 'orbo.apply status failed (ubus status 7)' } }, 9]]);
});

done();
