// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.parental`, parental controls (#58, docs/api.md).
//
// `status` reads the committed config (what the router enforces) and the sync's RAM state. Every
// change (groups, schedules, pause, resume) is staged through `orbo.apply stage` with the caller's
// session, then applied with rollback like any other change set; /etc/init.d/orbo-parental's
// reload trigger runs the sync when the config is committed or rolled back. Pure logic is in
// router/lib/orbo/parental.uc. No daemon.
//
// family accounts (#263): `pauseGroup` / `resumeGroup` are the only changes an account with the
// `orbo-family` ACL group may make. They do not go through safe apply (that needs `orbo.apply
// apply/keep`, which are not limited to one config): the plugin itself writes `paused` /
// `pause_until` of one group in /etc/config/orbo_parental, commits that config alone and runs the
// sync. Pausing a group only takes the internet from that group's devices (never the router, the
// LAN, Wi-Fi or this UI), so no rollback is needed to keep anyone from being locked out.

'use strict';

import { readfile, mkdir } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as P from 'orbo.parental';
import * as R from 'orbo.rpc';

const DIR = getenv('ORBO_PARENTAL_DIR') ?? P.STATE_DIR;
/** family (#263): a delta directory of our own, so a direct commit never takes anyone's uncommitted `uci set`. */
const DELTA_PARENT = getenv('ORBO_PARENTAL_DELTA_PARENT') ?? '/var/run/orbo';
const DELTA = `${DELTA_PARENT}/parental-direct`;
/** Never a real session id: `uci confirm` with it answers NO_DATA when no change set waits for Keep. */
const PROBE_SID = 'orbo-parental-probe';
const CRONTAB = getenv('ORBO_CRONTAB') ?? '/etc/crontabs/root';

const respond = R.respond, fail = R.fail;
const guard = R.attempt('orbo.parental'), handler = R.deferred('orbo.parental');
const C = R.caller(connect, 10, guard);
const bus = C.bus, acall = C.acall, relay = C.relay;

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

/** The `status` reply. */
function status_out() {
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

	return out;
}

function m_status(ctx) {
	respond(ctx, status_out());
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

/* ── family accounts (#263): pause / resume one group at once ─────────── */

/** Applies set / delete-option ops (P.pause_ops of a group) to cursor `c`. */
function write_ops(c, ops) {
	for (let o in ops) {
		if (o.op == 'set')
			for (let k, v in o.values)
				c.set(P.TABLE, o.section, k, v);
		else if (o.op == 'delete')
			for (let k in o.options ?? [])
				c.delete(P.TABLE, o.section, k);
	}
}

function direct(pause) {
	return (ctx, args) => {
		const t = { group: given(args.group) };

		if (pause && args.minutes != null && args.minutes !== 0)
			t.minutes = args.minutes;

		const bad = P.check_target(t, pause);

		if (bad)
			return fail(ctx, 'invalid', `invalid ${pause ? 'pause' : 'resume'} target, nothing changed`, bad);

		// A change set waiting for Keep (Orbo's or LuCI's) may roll orbo_parental back: wait for it.
		acall(ctx, 'uci', 'confirm', { ubus_rpc_session: PROBE_SID }, (rc) => {
			if (rc != UBUS_STATUS_NO_DATA)
				return fail(ctx, 'conflict', 'another change is waiting for confirmation, nothing changed');

			// libuci's commit fails without its delta directory.
			mkdir(DELTA_PARENT, 0o700);
			mkdir(DELTA, 0o700);

			const c = cursor(null, DELTA);
			const r = P.pause_ops(c.get_all(P.TABLE) ?? {}, t, pause, time());

			if (!r[0])
				return fail(ctx, 'invalid', `invalid ${pause ? 'pause' : 'resume'} target, nothing changed`, r[1]);

			write_ops(c, r[0]);

			if (!c.commit(P.TABLE))
				return fail(ctx, 'unknown', `cannot commit ${P.TABLE}: ${c.error() ?? 'uci error'}`);

			// What procd's reload trigger runs after a safe apply (a direct commit does not fire it).
			system(`${P.SYNC_CMD} </dev/null >/dev/null 2>&1`, 20000);
			respond(ctx, status_out());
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
		// family accounts (#263)
		pauseGroup: { args: { group: '', minutes: 0 }, call: handler(direct(true)) },
		resumeGroup: { args: { group: '' }, call: handler(direct(false)) },
	},
};
