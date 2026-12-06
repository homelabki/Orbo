// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Request plumbing shared by the rpcd plugins (router/ucode/): error replies in one shape,
// { error: { kind, message, fields?, params? } } with the ubus status of the kind (docs/api.md
// › Errors), and the try/catch wrappers that turn an exception into an `unknown` error.
//
// Two kinds of methods use it:
//   - plain methods get rpcd's request `req` and return their answer:
//       const guard = R.guard('orbo.foo');   … foo: { args: {…}, call: guard(m_foo) }
//       function m_foo(req, args) { … return R.fail(req, 'invalid', '…', fields); … }
//   - deferred methods (they call other rpcd objects asynchronously) keep a context
//       ctx = { req, done, sid, on_done? } and answer once through R.respond(ctx, data, code);
//       R.fail(ctx, …) works on it too. on_done(ctx) runs once, before the answer (busy flags).
//
// No module state (caller() keeps each plugin's connection in its own closure) and no native
// modules: router/tests/unit/rpc.test.uc runs it with a plain ucode.
// The UBUS_STATUS_* constants are rpcd's globals, read when a reply is sent.
// Installed as /usr/share/ucode/orbo/rpc.uc, imported as 'orbo.rpc'.

'use strict';

/** ubus status for an error kind; the body carries the kind itself. */
function status(kind) {
	switch (kind) {
	case 'invalid':
		return UBUS_STATUS_INVALID_ARGUMENT;
	case 'not-found':
		return UBUS_STATUS_NOT_FOUND;
	case 'permission-denied':
		return UBUS_STATUS_PERMISSION_DENIED;
	case 'timeout':
		return UBUS_STATUS_TIMEOUT;
	default:
		// conflict, unknown and anything else
		return UBUS_STATUS_UNKNOWN_ERROR;
	}
}

/** Error kind for a failed ubus call's status (the other way round). */
function kind_of(rc) {
	switch (rc) {
	case UBUS_STATUS_INVALID_ARGUMENT:
		return 'invalid';
	case UBUS_STATUS_NOT_FOUND:
		return 'not-found';
	case UBUS_STATUS_PERMISSION_DENIED:
		return 'permission-denied';
	case UBUS_STATUS_TIMEOUT:
		return 'timeout';
	default:
		return 'unknown';
	}
}

/** The error body: fields (`config.section.option` or argument → problem) only when there are some. */
function error(kind, message, fields, params) {
	const e = { kind, message };

	if (fields && length(fields))
		e.fields = fields;

	if (params)
		e.params = params;

	return { error: e };
}

/** Answers a deferred method once: later answers (and rpcd's own timeout reply) are ignored. */
function respond(ctx, data, code) {
	if (ctx.done)
		return;

	ctx.done = true;

	if (ctx.on_done)
		ctx.on_done(ctx);

	try {
		ctx.req.reply(data, code ?? UBUS_STATUS_OK);
	}
	catch (e) {
		// rpcd already answered (request timeout).
	}
}

/**
 * Error reply to `to`: a request (plain method) or a deferred method's context. Returns null, so a
 * plain method can `return R.fail(req, …)`.
 */
function fail(to, kind, message, fields, params) {
	const body = error(kind, message, fields, params), code = status(kind);

	if (type(to) == 'object' && to.req)
		respond(to, body, code);
	else
		to.reply(body, code);

	return null;
}

/** Logs an exception caught in plugin `name` (to rpcd's stderr, i.e. syslog). */
function log(name, e) {
	warn(`${name}: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
}

/**
 * Wrapper for the plain methods of plugin `name`: guard(name)(fn) is the method `fn(req, args)`,
 * args defaulting to {}; an exception answers `unknown`.
 */
function guard(name) {
	return (fn) => (req) => {
		try {
			return fn(req, req.args ?? {});
		}
		catch (e) {
			log(name, e);
			return fail(req, 'unknown', `${e}`);
		}
	};
}

/**
 * Guard for the deferred methods of plugin `name`: attempt(name)(ctx, fn) runs `fn()` (a method body
 * or an asynchronous callback); an exception answers `unknown`, after `cleanup(ctx)` when given.
 */
function attempt(name, cleanup) {
	return (ctx, fn) => {
		try {
			fn();
		}
		catch (e) {
			log(name, e);

			if (cleanup)
				cleanup(ctx);

			fail(ctx, 'unknown', `${e}`);
		}
	};
}

/**
 * Wrapper for the deferred methods of plugin `name`: deferred(name)(fn) is the method `fn(ctx, args)`;
 * rpcd waits for R.respond unless `fn` answered already. `cleanup` as for attempt().
 */
function deferred(name, cleanup) {
	const guard = attempt(name, cleanup);

	return (fn) => (req) => {
		const ctx = { req, done: false, sid: req.args?.ubus_rpc_session };

		guard(ctx, () => fn(ctx, req.args ?? {}));

		return ctx.done ? null : req.defer();
	};
}

/**
 * A plugin's ubus connection, made on first use and made again after a failed call:
 * caller(connect, timeout, guard), with `connect` from the ubus module and `guard` = attempt(name):
 *   bus()        the connection
 *   drop()       forgets it
 *   acall(ctx, object, method, args, cb)
 *                asynchronous call: rpcd serves `uci` and `orbo.apply` from the plugin's own event
 *                loop, so they are deferred (conn.defer). cb(rc, data) runs exactly once, under `guard`.
 *   relay(ctx, method, args)
 *                orbo.apply `method` with the caller's session; its answer (ApplyStatus, or its error
 *                body and status) is the reply.
 */
function caller(connect, timeout, guard) {
	let conn = null;

	function bus() {
		conn ??= connect(null, timeout);
		return conn;
	}

	function drop() {
		conn = null;
	}

	function acall(ctx, object, method, args, cb) {
		let called = false;

		const once = (rc, data) => {
			if (called)
				return;

			called = true;
			guard(ctx, () => cb(rc, data));
		};

		let d = null;

		try {
			d = bus().defer(object, method, args, once);
		}
		catch (e) {
			d = null;
		}

		if (!d && !called) {
			conn = null;
			once(UBUS_STATUS_CONNECTION_FAILED, null);
		}
	}

	function relay(ctx, method, args) {
		acall(ctx, 'orbo.apply', method, { ...args, ubus_rpc_session: ctx.sid }, (rc, data) => {
			if (rc == UBUS_STATUS_OK)
				return respond(ctx, data);

			if (data?.error)
				return respond(ctx, data, rc);

			fail(ctx, 'unknown', `orbo.apply ${method} failed (ubus status ${rc})`);
		});
	}

	return { bus, drop, acall, relay };
}

/** false (after an `invalid` reply) when the caller sent no ubus_rpc_session. */
function need_session(ctx) {
	if (ctx.sid)
		return true;

	fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });
	return false;
}

export { status, kind_of, error, respond, fail, log, guard, attempt, deferred, need_session, caller };
