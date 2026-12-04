// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.parental`, parental controls (#58, docs/api.md).
//
// `status` reads the committed config (what the router enforces) and the sync's RAM state. Every
// change (groups, schedules, pause, resume) is staged through `orbo.apply stage` with the caller's
// session, then applied with rollback like any other change set; /etc/init.d/orbo-parental's
// reload trigger runs the sync when the config is committed or rolled back. Pure logic is in
// router/lib/orbo/parental.uc. No daemon, no process started here.

'use strict';

import { readfile } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as P from 'orbo.parental';

const DIR = getenv('ORBO_PARENTAL_DIR') ?? P.STATE_DIR;
const CRONTAB = getenv('ORBO_CRONTAB') ?? '/etc/crontabs/root';

const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'permission-denied': UBUS_STATUS_PERMISSION_DENIED,
	'not-found': UBUS_STATUS_NOT_FOUND,
	'conflict': UBUS_STATUS_UNKNOWN_ERROR,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

let conn = null;

function bus() {
	conn ??= connect(null, 10);
	return conn;
}

/* ── request plumbing (same shape as orbo-ports.uc) ───────────────────── */

function respond(ctx, data, code) {
	if (ctx.done)
		return;

	ctx.done = true;

	try {
		ctx.req.reply(data, code ?? UBUS_STATUS_OK);
	}
	catch (e) {
		// rpcd already answered (request timeout).
	}
}

function fail(ctx, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	respond(ctx, { error }, STATUS[kind] ?? UBUS_STATUS_UNKNOWN_ERROR);
}

function guard(ctx, fn) {
	try {
		fn();
	}
	catch (e) {
		warn(`orbo.parental: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
		fail(ctx, 'unknown', `${e}`);
	}
}

/** Asynchronous call to an rpcd object; cb(rc, data) runs exactly once. */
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

function handler(fn) {
	return (req) => {
		const ctx = { req, done: false, sid: req.args?.ubus_rpc_session };

		guard(ctx, () => fn(ctx, req.args ?? {}));

		return ctx.done ? null : req.defer();
	};
}

/** Replies with orbo.apply's answer (ApplyStatus, or its error body and status). */
function relay(ctx, method, args) {
	acall(ctx, 'orbo.apply', method, { ...args, ubus_rpc_session: ctx.sid }, (rc, data) => {
		if (rc == UBUS_STATUS_OK)
			return respond(ctx, data);

		if (data?.error)
			return respond(ctx, data, rc);

		fail(ctx, 'unknown', `orbo.apply ${method} failed (ubus status ${rc})`);
	});
}

/**
 * The caller's view of /etc/config/orbo_parental (committed + staged), then `build(raw)` →
 * [ops, label] or [null, fields]; stages the ops (or answers `orbo.apply status` when there are none).
 */
function stage(ctx, build) {
	if (!ctx.sid)
		return fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });

	acall(ctx, 'uci', 'get', { config: P.TABLE, ubus_rpc_session: ctx.sid }, (rc, data) => {
		if (rc == UBUS_STATUS_PERMISSION_DENIED)
			return fail(ctx, 'permission-denied', `uci get ${P.TABLE} denied`);

		const r = build(rc == UBUS_STATUS_OK ? (data?.values ?? {}) : {});

		if (!r[0])
			return fail(ctx, 'invalid', 'invalid parental change, nothing was staged', r[1]);

		if (!length(r[0]))
			return relay(ctx, 'status', {});

		relay(ctx, 'stage', { ops: r[0], label: r[1] });
	});
}

/** rpcd fills declared arguments the caller left out with their type's zero value: drop those. */
function given(v) {
	return v == null || v === '' || (type(v) == 'object' && !length(v)) ? null : v;
}

/* ── methods ─────────────────────────────────────────────────────────── */

function cron_lines() {
	let n = 0;

	for (let l in split(readfile(CRONTAB) ?? '', '\n'))
		if (substr(trim(l), 0, 1) != '#' && P.cron_owned(l))
			n++;

	return n;
}

function m_status(ctx) {
	const c = cursor();
	let zone = null;

	c.foreach('system', 'system', (s) => {
		zone ??= s.timezone;
	});

	zone ??= 'UTC0';

	const out = P.status_view(P.config(c.get_all(P.TABLE) ?? {}), time(), P.parse_tz(zone));
	let st = null;

	try {
		st = json(readfile(`${DIR}/state.json`) ?? 'null');
	}
	catch (e) {
		st = null;
	}

	out.timezone = zone;
	out.cron = cron_lines();

	if (type(st?.t) == 'int')
		out.synced_at = st.t;

	if (type(st?.error) == 'string')
		out.error = st.error;

	respond(ctx, out);
}

function m_set_group(ctx, args) {
	const g = given(args.group);
	const bad = P.check_group(g);

	if (bad)
		return fail(ctx, 'invalid', 'invalid group, nothing was staged', bad);

	stage(ctx, (raw) => P.group_ops(raw, g));
}

function m_delete_group(ctx, args) {
	if (type(args.id) != 'string' || !length(args.id))
		return fail(ctx, 'invalid', 'id required', { id: 'required' });

	stage(ctx, (raw) => P.delete_group_ops(raw, args.id));
}

function m_set_schedule(ctx, args) {
	const s = given(args.schedule);
	const bad = P.check_schedule(s);

	if (bad)
		return fail(ctx, 'invalid', 'invalid schedule, nothing was staged', bad);

	stage(ctx, (raw) => P.schedule_ops(raw, s));
}

function m_delete_schedule(ctx, args) {
	if (type(args.id) != 'string' || !length(args.id))
		return fail(ctx, 'invalid', 'id required', { id: 'required' });

	stage(ctx, (raw) => P.delete_schedule_ops(raw, args.id));
}

function target(args) {
	const t = {};

	for (let k in ['group', 'mac'])
		if (given(args[k]) != null)
			t[k] = args[k];

	if (args.minutes != null && args.minutes !== 0)
		t.minutes = args.minutes;

	return t;
}

function pauser(pause) {
	return (ctx, args) => {
		const t = target(args);
		const bad = P.check_target(t, pause);

		if (bad)
			return fail(ctx, 'invalid', `invalid ${pause ? 'pause' : 'resume'} target, nothing was staged`, bad);

		// home assistant (#258): a caller's own label ("Home Assistant: pause …") replaces the default one.
		const label = given(args.label);

		stage(ctx, (raw) => {
			const r = P.pause_ops(raw, t, pause, time());

			if (r[0] && type(label) == 'string')
				r[1] = substr(label, 0, 120);

			return r;
		});
	};
}

return {
	'orbo.parental': {
		status: { args: {}, call: handler(m_status) },
		setGroup: { args: { group: {} }, call: handler(m_set_group) },
		deleteGroup: { args: { id: '' }, call: handler(m_delete_group) },
		setSchedule: { args: { schedule: {} }, call: handler(m_set_schedule) },
		deleteSchedule: { args: { id: '' }, call: handler(m_delete_schedule) },
		pause: { args: { group: '', mac: '', minutes: 0, label: '' }, call: handler(pauser(true)) },
		resume: { args: { group: '', mac: '', label: '' }, call: handler(pauser(false)) },
	},
};
