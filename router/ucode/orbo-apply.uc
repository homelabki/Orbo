// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.apply`, the safe-apply engine (docs/api.md).
//
// Staging, apply, confirm and rollback are rpcd's own `uci` methods, called with the caller's
// `ubus_rpc_session` so changes land in the caller's session delta and rpcd's ACL checks apply.
// rpcd owns the rollback timer: if nobody calls `keep`, rpcd reverts by itself. This plugin adds
// labels, validation, health checks (evaluated on each `status` poll) and a state file so a
// reload or a second tab reads the pending state. No daemon: everything runs inside rpcd calls.
//
// rpcd serves its `uci` object from the same process and event loop as this script, so a
// blocking ubus.call('uci', …) from here would wait on itself. Every call to `uci` is therefore
// asynchronous (conn.defer) and the method replies later through req.reply(). Calls to other
// daemons (netifd, procd) are synchronous and quick.

'use strict';

import { open, readfile, rename, mkdir } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as L from 'orbo.safeapply';
// events (#63): apply, keep, revert and rollback are recorded in the RAM event log.
import * as fs from 'fs';
import * as E from 'orbo.events';
import * as EL from 'orbo.eventlog';
// reconnect token (#237): Keep/Revert from the router's new address without a session.
import * as R from 'orbo.reconnect';
// notifications (#253): a rolled-back change is notified (queued here, sent by orbo-notify flush).
import * as N from 'orbo.notify';
import * as NQ from 'orbo.notifyq';

const STATE_DIR = getenv('ORBO_STATE_DIR') ?? '/var/run/orbo';
const STATE_FILE = `${STATE_DIR}/apply.json`;

/** Never a real session id: `uci confirm` with it answers NO_DATA (nothing pending) or PERMISSION_DENIED (pending). */
const PROBE_SID = 'orbo-apply-probe';

/** ubus status for each error kind (the body carries the kind; see docs/api.md "Errors"). */
const STATUS = {
	'invalid': UBUS_STATUS_INVALID_ARGUMENT,
	'conflict': UBUS_STATUS_UNKNOWN_ERROR,
	'permission-denied': UBUS_STATUS_PERMISSION_DENIED,
	'not-found': UBUS_STATUS_NOT_FOUND,
	'timeout': UBUS_STATUS_TIMEOUT,
	'unknown': UBUS_STATUS_UNKNOWN_ERROR,
};

let conn = null;

/** In-flight operation of this engine ('staging', 'applying', 'rolling-back', …) or null. One at a time. */
let busy = null;

function bus() {
	conn ??= connect(null, 10);
	return conn;
}

function mono() {
	return clock(true)[0];
}

/* ── state file ──────────────────────────────────────────────────────── */

function load() {
	let s = null;

	try {
		s = json(readfile(STATE_FILE) ?? 'null');
	}
	catch (e) {
		s = null;
	}

	return type(s) == 'object' ? s : L.empty_state();
}

/* notifications (#253): only while they are on and the rollback event is chosen. */
function notify_rollbacks(events) {
	const items = N.rollbacks(events);

	if (!length(items) || !N.wants(NQ.settings(cursor()), 'rollback', !!fs.access(NQ.MSMTP)))
		return;

	if (NQ.create(fs, { dir: getenv('ORBO_NOTIFY_DIR') ?? NQ.DIR }).enqueue(items))
		NQ.spawn_flush();
}

/* events (#63): one event per transition of the state file; never fails a save. */
function record_events(prev, next) {
	try {
		const events = E.apply_events(prev, next, time());

		if (!length(events))
			return;

		const log = EL.create(fs, getenv('ORBO_EVENTS_DIR') ?? EL.DIR);

		for (let e in events)
			log.record(e, time());

		notify_rollbacks(events);	// notifications (#253)
	}
	catch (e) {
		warn(`orbo.apply: event log: ${e}\n`);
	}
}

function save(s) {
	const prev = load();	// events (#63)

	mkdir(STATE_DIR, 0700);

	const tmp = `${STATE_FILE}.tmp`;
	const f = open(tmp, 'w', 0600);

	if (!f)
		return false;

	f.write(sprintf('%J', s));
	f.close();

	const ok = rename(tmp, STATE_FILE);

	if (ok)
		record_events(prev, s);	// events (#63)

	return ok;
}

/* ── request plumbing ────────────────────────────────────────────────── */

function respond(ctx, data, code) {
	if (ctx.done)
		return;

	ctx.done = true;

	try {
		ctx.req.reply(data, code ?? UBUS_STATUS_OK);
	}
	catch (e) {
		// rpcd already answered (request timeout); nothing left to do.
	}
}

function fail(ctx, kind, message, fields) {
	const error = { kind, message };

	if (fields)
		error.fields = fields;

	respond(ctx, { error }, STATUS[kind] ?? UBUS_STATUS_UNKNOWN_ERROR);
}

/** Error for a failed rpcd `uci` call. */
function fail_rc(ctx, method, rc) {
	let kind = 'unknown';

	switch (rc) {
	case UBUS_STATUS_PERMISSION_DENIED: kind = 'permission-denied'; break;
	case UBUS_STATUS_NOT_FOUND: kind = 'not-found'; break;
	case UBUS_STATUS_INVALID_ARGUMENT: kind = 'invalid'; break;
	case UBUS_STATUS_TIMEOUT: kind = 'timeout'; break;
	}

	fail(ctx, kind, `uci ${method} failed (ubus status ${rc})`);
}

function report(ctx, e) {
	warn(`orbo.apply: ${e}\n${e?.stacktrace?.[0]?.context ?? ''}\n`);
	busy = null;
	fail(ctx, 'unknown', `${e}`);
}

/** Runs fn; an exception becomes an `unknown` error instead of escaping into rpcd's event loop. */
function guard(ctx, fn) {
	try {
		fn();
	}
	catch (e) {
		report(ctx, e);
	}
}

/** Asynchronous call to rpcd's `uci` object; cb(rc, data) runs exactly once. */
function ucall(ctx, method, args, cb) {
	let called = false;

	const once = (rc, data) => {
		if (called)
			return;

		called = true;
		guard(ctx, () => cb(rc, data));
	};

	let d = null;

	try {
		d = bus().defer('uci', method, args, once);
	}
	catch (e) {
		d = null;
	}

	if (!d && !called) {
		conn = null;
		once(UBUS_STATUS_CONNECTION_FAILED, null);
	}
}

/** Runs [method, args] calls in order; done(rc, replies, failed_index). Stops at the first error. */
function seq(ctx, calls, done, i, out) {
	i ??= 0;
	out ??= [];

	if (i >= length(calls))
		return done(UBUS_STATUS_OK, out, -1);

	ucall(ctx, calls[i][0], calls[i][1], (rc, data) => {
		push(out, data);

		if (rc != UBUS_STATUS_OK)
			return done(rc, out, i);

		seq(ctx, calls, done, i + 1, out);
	});
}

function handler(fn) {
	return (req) => {
		const ctx = { req, done: false, sid: req.args?.ubus_rpc_session };

		try {
			fn(ctx, req.args ?? {});
		}
		catch (e) {
			report(ctx, e);
		}

		return ctx.done ? null : req.defer();
	};
}

function need_session(ctx) {
	if (ctx.sid)
		return true;

	fail(ctx, 'invalid', 'ubus_rpc_session required', { ubus_rpc_session: 'required' });
	return false;
}

function idle_or_conflict(ctx, s) {
	if (busy) {
		fail(ctx, 'conflict', `busy: ${busy}`);
		return false;
	}

	if (s.state == 'confirming') {
		fail(ctx, 'conflict', 'a change set is waiting for confirmation');
		return false;
	}

	return true;
}

/* ── health observations (synchronous, cheap) ───────────────────────── */

function call_or_null(object, method, args) {
	try {
		return bus().call(object, method, args ?? {});
	}
	catch (e) {
		return null;
	}
}

function orbo_ports() {
	const c = cursor();

	if (!c.get('uhttpd', 'orbo'))
		return null;

	return [
		...L.listen_ports(c.get('uhttpd', 'orbo', 'listen_http')),
		...L.listen_ports(c.get('uhttpd', 'orbo', 'listen_https')),
	];
}

function observe() {
	const dump = call_or_null('network.interface', 'dump');
	const uhttpd = call_or_null('service', 'list', { name: 'uhttpd' });
	const dnsmasq = call_or_null('service', 'list', { name: 'dnsmasq' });

	const tcp = [
		...L.proc_net_ports(readfile('/proc/net/tcp'), '0A'),
		...L.proc_net_ports(readfile('/proc/net/tcp6'), '0A'),
	];
	const udp = [
		...L.proc_net_ports(readfile('/proc/net/udp')),
		...L.proc_net_ports(readfile('/proc/net/udp6')),
	];

	return {
		wan: L.check_wan(dump),
		lan: L.check_lan(dump),
		ui: L.check_ui(uhttpd?.uhttpd?.instances, orbo_ports(), tcp),
		dns: L.check_dns(dnsmasq?.dnsmasq?.instances, udp),
	};
}

/* ── shared steps ────────────────────────────────────────────────────── */

/** Replies with the status as seen by the caller (staged count from its session delta). */
function reply_status(ctx, s) {
	if (s.state == 'confirming' || !ctx.sid)
		return respond(ctx, L.view(s, busy, 0, mono()));

	ucall(ctx, 'changes', { ubus_rpc_session: ctx.sid }, (rc, data) => {
		respond(ctx, L.view(s, busy, rc == UBUS_STATUS_OK ? L.count_changes(data?.changes) : 0, mono()));
	});
}

/**
 * While confirming: find out whether rpcd still holds the apply, evaluate the health checks and
 * roll back on a required failure. then(s) receives the updated state.
 */
function poll_confirming(ctx, s, then) {
	ucall(ctx, 'confirm', { ubus_rpc_session: PROBE_SID }, (rc) => {
		const now = mono();

		if (rc == UBUS_STATUS_NO_DATA) {
			// rpcd's timer already rolled back (or rpcd restarted and lost the apply).
			const v = L.vanished(s, now);
			const s2 = L.finish(s, v[0], v[1], time());

			save(s2);
			return then(s2);
		}

		if (rc != UBUS_STATUS_PERMISSION_DENIED || busy)
			return then(s);

		const r = L.evaluate(s.baseline, observe(), now - s.started, s.timeout);

		s.checks = r.checks;

		if (!r.failed) {
			// reconnect token (#237): issued or tried while the probe was out; keep the file's copy.
			const cur = load();

			if (cur.started == s.started) {
				s.reconnect = cur.reconnect;
				s.reconnect_locked = cur.reconnect_locked;
			}

			save(s);
			return then(s);
		}

		busy = 'rolling-back';

		ucall(ctx, 'rollback', { ubus_rpc_session: s.owner }, (rc2) => {
			busy = null;

			const s2 = rc2 == UBUS_STATUS_NO_DATA
				? L.finish(s, 'rolled-back', 'timeout', time())
				: L.finish(s, rc2 == UBUS_STATUS_OK ? 'rolled-back' : 'failed', `check:${r.failed}`, time());

			save(s2);
			then(s2);
		});
	});
}

/* ── methods ─────────────────────────────────────────────────────────── */

function m_status(ctx) {
	const s = load();

	if (s.state == 'confirming' && !busy)
		return poll_confirming(ctx, s, (s2) => reply_status(ctx, s2));

	reply_status(ctx, s);
}

/**
 * Idempotent staging (#245): replays `plan` (L.stage_plan) through rpcd with the session.
 * done(rc, names, at): names maps "config.ref" of each anonymous section added to the name rpcd
 * gave it; at is the index of the refused op (-1 when all went through).
 */
function replay(ctx, sid, plan, done, i, names) {
	i ??= 0;
	names ??= {};

	if (i >= length(plan))
		return done(UBUS_STATUS_OK, names, -1);

	const op = plan[i];
	const call = L.op_call(L.resolve_op(op, names), sid);

	ucall(ctx, call[0], call[1], (rc, data) => {
		if (rc != UBUS_STATUS_OK)
			return done(rc, names, i);

		if (op.ref != null && data?.section != null)
			names[`${op.config}.${op.ref}`] = data.section;

		replay(ctx, sid, plan, done, i + 1, names);
	});
}

function m_stage(ctx, args) {
	if (!need_session(ctx))
		return;

	const s = load();

	if (!idle_or_conflict(ctx, s))
		return;

	const ops = args.ops, label = args.label;
	const invalid = L.validate_ops(ops, label);

	if (invalid)
		return fail(ctx, 'invalid', 'invalid change set', invalid);

	const configs = L.configs_of(ops);
	const sid = ctx.sid;
	const gets = map(configs, (c) => ['get', { config: c, ubus_rpc_session: sid }]);
	const reverts = map(configs, (c) => ['revert', { config: c, ubus_rpc_session: sid }]);

	busy = 'staging';

	const done = (kind, message, fields) => {
		busy = null;
		fail(ctx, kind, message, fields);
	};

	// 1. Sections that exist for this session (committed + staged), per config.
	seq(ctx, gets, (rc, got, at) => {
		if (rc != UBUS_STATUS_OK) {
			const denied = rc == UBUS_STATUS_PERMISSION_DENIED, fields = {};

			fields[`ops.${L.first_op_with(ops, configs[at])}.config`] = denied ? 'not-allowed' : 'not-found';

			return done(denied ? 'permission-denied' : 'invalid', `uci get ${configs[at]} failed (ubus status ${rc})`, fields);
		}

		const existing = {};

		for (let i = 0; i < length(configs); i++)
			existing[configs[i]] = keys(got[i]?.values ?? {});

		const bad = L.validate_against(ops, existing);

		if (bad)
			return done('invalid', 'invalid change set', bad);

		// 2. What the session has pending in these configs.
		ucall(ctx, 'changes', { ubus_rpc_session: sid }, (rc, before) => {
			if (rc != UBUS_STATUS_OK)
				return done('unknown', `uci changes failed (ubus status ${rc})`);

			const pending = {};

			for (let c in configs)
				pending[c] = before?.changes?.[c] ?? [];

			// 3. The committed view: revert the touched configs, read them again.
			seq(ctx, reverts, (rc) => {
				if (rc != UBUS_STATUS_OK)
					return done('unknown', `uci revert failed (ubus status ${rc})`);

				seq(ctx, gets, (rc, view) => {
					const base = {};

					for (let i = 0; i < length(configs); i++)
						base[configs[i]] = view[i]?.values ?? {};

					// Puts the earlier pending changes back (their anonymous sections get new names).
					const restore = (then) => {
						seq(ctx, reverts, () => {
							replay(ctx, sid, L.stage_plan(base, pending, []).ops, (rc, names) => {
								save(L.rename_labels(load(), sid, names));
								then();
							});
						});
					};

					if (rc != UBUS_STATUS_OK)
						return restore(() => done('unknown', `uci get failed (ubus status ${rc})`));

					// 4. Only the net difference: pending changes and this call's ops, folded.
					const plan = L.stage_plan(base, pending, ops);

					replay(ctx, sid, plan.ops, (rc, names, at) => {
						if (rc != UBUS_STATUS_OK) {
							const fields = {};

							fields[plan.index[at] != null ? `ops.${plan.index[at]}` : 'ops'] = 'rejected';

							return restore(() => done('invalid', `uci ${plan.ops[at].op} rejected by rpcd (ubus status ${rc})`, fields));
						}

						const keys_ = [];

						for (let i = 0; i < length(ops); i++) {
							const op = L.resolve_op(ops[i], names);

							push(keys_, L.label_key(op, op.op == 'add' ? (op.name ?? names[`${op.config}.#${i}`]) : null));
						}

						// 5. Labels of what is still pending only.
						ucall(ctx, 'changes', { ubus_rpc_session: sid }, (rc, after) => {
							let s2 = L.remember_labels(L.rename_labels(load(), sid, names), sid, keys_, label);

							if (rc == UBUS_STATUS_OK)
								s2 = L.prune_labels(s2, sid, after?.changes);

							save(s2);
							busy = null;
							respond(ctx, L.view(s2, null, rc == UBUS_STATUS_OK ? L.count_changes(after?.changes) : 0, mono()));
						});
					});
				});
			});
		});
	});
}

function m_diff(ctx) {
	if (!ctx.sid)
		return respond(ctx, { changes: [] });

	ucall(ctx, 'changes', { ubus_rpc_session: ctx.sid }, (rc, data) => {
		if (rc != UBUS_STATUS_OK)
			return fail_rc(ctx, 'changes', rc);

		respond(ctx, { changes: L.parse_changes(data?.changes, load().labels?.[ctx.sid]) });
	});
}

function m_discard(ctx) {
	if (!need_session(ctx))
		return;

	const s = load();

	if (!idle_or_conflict(ctx, s))
		return;

	busy = 'discarding';

	ucall(ctx, 'changes', { ubus_rpc_session: ctx.sid }, (rc, data) => {
		if (rc != UBUS_STATUS_OK) {
			busy = null;
			return fail_rc(ctx, 'changes', rc);
		}

		const calls = map(keys(data?.changes ?? {}), (c) => ['revert', { config: c, ubus_rpc_session: ctx.sid }]);

		seq(ctx, calls, (rc) => {
			busy = null;

			if (rc != UBUS_STATUS_OK)
				return fail_rc(ctx, 'revert', rc);

			const s2 = L.forget_labels(load(), ctx.sid);

			save(s2);
			reply_status(ctx, s2);
		});
	});
}

/* backups (#255) */
const BACKUP_CLI = getenv('ORBO_BACKUP_CLI') ?? '/usr/libexec/orbo-backup';

/**
 * Hook before each safe apply: `orbo-backup take apply` copies /etc/config (tar, a few hundred ms
 * at most) unless nothing changed since the newest copy or the option is off. Bounded to 20 s;
 * a failed copy never stops the apply.
 */
function snapshot(label) {
	if (!fs.access(BACKUP_CLI))
		return;

	system(`${BACKUP_CLI} take apply '${replace(label ?? '', "'", "'\\''")}' </dev/null >/dev/null 2>&1`, 20000);
}

function m_apply(ctx, args) {
	if (!need_session(ctx))
		return;

	const s = load();

	if (!idle_or_conflict(ctx, s))
		return;

	const timeout = L.normalize_timeout(args.timeout);

	if (timeout == null)
		return fail(ctx, 'invalid', `timeout must be ${L.TIMEOUT_MIN}–${L.TIMEOUT_MAX} s`, { timeout: 'out-of-range' });

	const sid = ctx.sid;

	busy = 'applying';

	const done = (kind, message, fields) => {
		busy = null;
		fail(ctx, kind, message, fields);
	};

	// Is another apply (ours from another session, or LuCI's) still waiting for confirmation?
	ucall(ctx, 'confirm', { ubus_rpc_session: PROBE_SID }, (rc) => {
		if (rc != UBUS_STATUS_NO_DATA)
			return done('conflict', 'another change set is waiting for confirmation');

		ucall(ctx, 'changes', { ubus_rpc_session: sid }, (rc, data) => {
			if (rc != UBUS_STATUS_OK)
				return done('unknown', `uci changes failed (ubus status ${rc})`);

			const n = L.count_changes(data?.changes);

			if (!n)
				return done('invalid', 'nothing staged', { changes: 'none' });

			// backups (#255): /etc/config as it is before this change set, into the history.
			snapshot(L.backup_label(s, sid));

			const baseline = observe();

			ucall(ctx, 'apply', { rollback: true, timeout, ubus_rpc_session: sid }, (rc) => {
				busy = null;

				if (rc != UBUS_STATUS_OK)
					return fail_rc(ctx, 'apply', rc);

				const s2 = L.start(load(), sid, timeout, n, baseline, mono());

				save(s2);
				respond(ctx, L.view(s2, null, 0, mono()));
			});
		});
	});
}

/** `uci confirm` / `uci rollback` of the waiting change set `s` with session `sid`, then the status. */
function conclude(ctx, s, method, outcome, sid) {
	busy = method;

	ucall(ctx, method, { ubus_rpc_session: sid }, (rc) => {
		busy = null;

		if (rc == UBUS_STATUS_NO_DATA) {
			// Too late: rpcd's timer already rolled back.
			const v = L.vanished(s, mono());

			save(L.finish(s, v[0], v[1], time()));
			return fail(ctx, 'conflict', 'the change set was already rolled back');
		}

		if (rc == UBUS_STATUS_PERMISSION_DENIED)
			return fail(ctx, 'conflict', 'the change set belongs to another session');

		if (rc != UBUS_STATUS_OK)
			return fail_rc(ctx, method, rc);

		const s2 = L.finish(s, outcome, null, time());

		save(s2);
		reply_status(ctx, s2);
	});
}

/** keep (`uci confirm`) and revert (`uci rollback`). */
function finisher(method, outcome) {
	return (ctx) => {
		if (!need_session(ctx))
			return;

		const s = load();

		if (busy)
			return fail(ctx, 'conflict', `busy: ${busy}`);

		if (s.state != 'confirming')
			return fail(ctx, 'conflict', 'nothing is waiting for confirmation');

		conclude(ctx, s, method, outcome, ctx.sid);
	};
}

/* ── reconnect token (#237) ──────────────────────────────────────────── */

/** reconnectToken: the session that applied gets a one-time token for its waiting change set. */
function m_reconnect_token(ctx) {
	if (!need_session(ctx))
		return;

	const s = load();

	if (s.state != 'confirming')
		return fail(ctx, 'conflict', 'nothing is waiting for confirmation');

	if (s.owner != ctx.sid)
		return fail(ctx, 'conflict', 'the change set belongs to another session');

	const token = R.issue(s, readfile('/dev/urandom', 16));

	if (!token)
		return fail(ctx, 'unknown', 'no random bytes');

	save(s);
	respond(ctx, { token, expires_in: max(0, s.deadline - mono()) });
}

/**
 * reconnect: open to rpcd's `unauthenticated` group. A valid token keeps or reverts the change set it
 * was issued for, with the applying session; it is used up either way. Anything else is
 * permission-denied, counted, and burns the token after R.MAX_FAILS tries.
 */
function m_reconnect(ctx, args) {
	const action = args.action;

	if (action != 'keep' && action != 'revert')
		return fail(ctx, 'invalid', 'action must be keep or revert', { action: 'bad-value' });

	if (busy)
		return fail(ctx, 'conflict', `busy: ${busy}`);

	ctx.sid = null;	// the caller's own session (often none) has no part in this

	const s = load();
	const r = R.check(s, args.token, mono());

	if (s.state == 'confirming')
		save(s);	// token used, expired or one more wrong try

	if (r != 'ok')
		return fail(ctx, 'permission-denied', 'reconnect token refused', { token: r });

	if (action == 'keep')
		conclude(ctx, s, 'confirm', 'kept', s.owner);
	else
		conclude(ctx, s, 'rollback', 'reverted', s.owner);
}

return {
	'orbo.apply': {
		stage: { args: { ops: [], label: '' }, call: handler(m_stage) },
		diff: { args: {}, call: handler(m_diff) },
		discard: { args: {}, call: handler(m_discard) },
		apply: { args: { timeout: 60 }, call: handler(m_apply) },
		status: { args: {}, call: handler(m_status) },
		keep: { args: {}, call: handler(finisher('confirm', 'kept')) },
		revert: { args: {}, call: handler(finisher('rollback', 'reverted')) },
		// reconnect token (#237)
		reconnectToken: { args: {}, call: handler(m_reconnect_token) },
		reconnect: { args: { token: '', action: '' }, call: handler(m_reconnect) },
	},
};
