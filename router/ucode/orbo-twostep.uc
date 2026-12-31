// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// rpcd ucode plugin: ubus object `orbo.twostep` (#395, docs/api.md): two-step sign-in with an
// authenticator app or a recovery code. Pure logic in router/lib/orbo/twostep.uc.
//
// rpcd enforces it, not this plugin and not the UI. An account with two-step sign-in has `!orbo` and
// `!orbo-family` in its rpcd login section (orbo.accounts gate()), so `session login` with the
// password alone gives a session without any of Orbo's groups: uhttpd and rpcd refuse every Orbo
// call but `challenge` and `verify`. `verify` gives that one session the groups (`session grant`)
// once the code is right. LuCI's groups are left alone: the password still opens LuCI, and SSH.
//
// Two things in rpcd shape the rest:
//  - While a change waits for Keep, `session login` hands the session that applied it to whoever has
//    the password of the same `username` (rpc_reclaim_apply_session). So a session past its second
//    step has no `username` in its data any more, only T.MARK: it can never be handed out.
//  - A reload (every package install) keeps the sessions but works out their rights again from the
//    login section, by `username`. So the groups are granted again below to the sessions with T.MARK,
//    which nothing but root can write.

'use strict';

import { readfile, open, rename, stat } from 'fs';
import { connect } from 'ubus';
import { cursor } from 'uci';
import * as A from 'orbo.accounts';
import * as T from 'orbo.twostep';
import * as R from 'orbo.rpc';
import { files } from 'orbo.files';

const F = files({ readfile, open, rename });
const C = R.caller(connect, 10, R.attempt('orbo.twostep'));
const fail = R.fail;
const deferred = R.deferred('orbo.twostep');

/** Enrolments waiting for their first code: { name: { secret, at } }. In memory only. */
const pending = {};
/** Wrong codes in a row: { name: { n, until } } (monotonic seconds). */
const tries = {};

const mono = () => clock(true)[0];
const synced = () => length(filter(T.CLOCK, (f) => stat(f))) > 0;

function random(n) {
	const raw = readfile('/dev/urandom', n);

	if (type(raw) != 'string' || length(raw) < n)
		die('cannot read /dev/urandom');

	return substr(raw, 0, n);
}

/** The login sections of `username` (rpcd takes the first whose password matches), in file order. */
function sections(c, username) {
	const out = [];

	c.foreach('rpcd', 'login', (s) => {
		if (s.username == username)
			push(out, s);
	});

	return out;
}

function gate_account(username, on) {
	const c = cursor();

	if (T.set_gate(c, username, on))
		c.commit('rpcd');
}

function database() {
	return T.parse(readfile(T.FILE));
}

function save(db) {
	if (!F.save(T.FILE, db))
		die(`cannot write ${T.FILE}`);
}

/** What the account may use of Orbo's groups once past the second step. */
function grants_for(username) {
	const s = sections(cursor(), username)[0];

	if (!s)
		return {};

	const on = A.is_gated(s.read);

	return A.grants(json(readfile(T.ACL_FILE)), {
		read: type(s.read) == 'array' ? A.ungate(s.read, on) : null,
		write: type(s.write) == 'array' ? A.ungate(s.write, on) : null,
	});
}

/* ── sessions ───────────────────────────────────────────────────────────── */

/** `session` calls one after the other; `cb()` after the last. The first failure ends the request. */
function chain(ctx, calls, cb) {
	if (!length(calls))
		return cb();

	const c = shift(calls);

	C.acall(ctx, 'session', c[0], c[1], (rc) => {
		if (rc != UBUS_STATUS_OK)
			return fail(ctx, 'unknown', `session ${c[0]} failed (ubus status ${rc})`);

		chain(ctx, calls, cb);
	});
}

function grant_calls(sid, username) {
	const out = [];

	for (let scope, objects in grants_for(username))
		push(out, ['grant', { ubus_rpc_session: sid, scope, objects }]);

	return out;
}

/** Marks session `sid` as past the second step: before anything is granted, see the header. */
function mark_calls(sid, username) {
	return [
		['unset', { ubus_rpc_session: sid, keys: ['username'] }],
		['set', { ubus_rpc_session: sid, values: { [T.MARK]: username } }],
	];
}

/** Every open session, as `session list` sends them: cb([{ ubus_rpc_session, data }]). */
function all_sessions(cb) {
	const out = [];

	C.bus().defer('session', 'list', {}, () => cb(out), (msg) => {
		if (type(msg?.ubus_rpc_session) == 'string')
			push(out, { sid: msg.ubus_rpc_session, name: msg.data?.[T.MARK] ?? msg.data?.username, marked: !!msg.data?.[T.MARK] });
	});
}

/** Ends the account's other sessions, LuCI's included: they still have the rights of the password alone. */
function sign_out_others(username, sid) {
	try {
		all_sessions((list) => {
			for (let s in list)
				if (s.name == username && s.sid != sid)
					C.bus().defer('session', 'destroy', { ubus_rpc_session: s.sid }, () => null);
		});
	}
	catch (e) {
		C.drop();
		warn(`orbo.twostep: cannot end the other sessions of ${username}: ${e}\n`);
	}
}

/** cb(username, passed) of the calling session; rpcd's data, never what the caller says. */
function whoami(ctx, cb) {
	if (!R.need_session(ctx))
		return;

	C.acall(ctx, 'session', 'get', { ubus_rpc_session: ctx.sid }, (rc, data) => {
		const v = data?.values, name = v?.[T.MARK] ?? v?.username;

		if (rc != UBUS_STATUS_OK || type(name) != 'string')
			return fail(ctx, 'permission-denied', 'no such session');

		cb(name, !!v[T.MARK]);
	});
}

/* ── codes ──────────────────────────────────────────────────────────────── */

const times = (args) => ({ now: time(), synced: synced(), client: args.time });

/**
 * `invalid` with fields.code (required, bad-value, bad-code, used, wait); fields.wait: seconds before the
 * next try; fields.clock `unset`: no time server has set the router's clock since it started.
 */
function bad(ctx, why, wait, unset) {
	const fields = { code: why };

	if (wait > 0)
		fields.wait = `${wait}`;

	if (unset)
		fields.clock = 'unset';

	return fail(ctx, 'invalid', 'the code was not accepted', fields);
}

/**
 * Checks and uses up the code in args. true when it was right (and `db` is saved), else the error is
 * sent. Synchronous from the read of the file to its write: two calls cannot use the same code.
 */
function use_code(ctx, db, username, args) {
	const user = db.users[username], c = T.parse_code(args.code), t = tries[username] ??= { n: 0, until: 0 };

	if (!c)
		return bad(ctx, args.code ? 'bad-value' : 'required') ?? false;

	// 50 random bits cannot be guessed: recovery codes never wait, so somebody with the password
	// who keeps typing wrong codes cannot keep the owner out.
	if (c.recovery) {
		const left = T.use_recovery(user, c.recovery);

		if (!left) {
			warn(`orbo.twostep: wrong recovery code for ${username}\n`);
			return bad(ctx, 'bad-code') ?? false;
		}

		user.codes = left;
		save(db);
		delete tries[username];
		warn(`orbo.twostep: ${username} used a recovery code, ${length(left)} left\n`);
		return true;
	}

	if (mono() < t.until)
		return bad(ctx, 'wait', t.until - mono()) ?? false;

	const tm = times(args), r = T.check_totp(user, c.totp, tm);

	// A right code sent twice (a double click, a second tab) is not a guess.
	if (r.error == 'used')
		return bad(ctx, 'used') ?? false;

	if (r.error) {
		const wait = T.wait_after(++t.n);

		t.until = mono() + wait;
		warn(`orbo.twostep: wrong code for ${username} (${t.n} in a row)\n`);
		return bad(ctx, r.error, wait, !tm.synced) ?? false;
	}

	user.last = r.step;
	save(db);
	delete tries[username];
	return true;
}

/** The database when `username` has two-step sign-in, else null after the error. */
function enrolled(ctx, username) {
	const db = database();

	if (!db)
		return fail(ctx, 'unknown', `${T.FILE} is damaged: run /usr/libexec/orbo-twostep off ${username} over SSH`);

	if (!db.users[username])
		return fail(ctx, 'conflict', 'two-step sign-in is off for this account');

	return db;
}

/* ── the second step ────────────────────────────────────────────────────── */

function m_challenge(ctx) {
	whoami(ctx, (username, passed) => {
		const s = sections(cursor(), username)[0];

		R.respond(ctx, {
			username,
			required: !passed && A.is_gated(s?.read),
			clock: synced(),
			wait: max((tries[username]?.until ?? 0) - mono(), 0),
		});
	});
}

function m_verify(ctx, args) {
	whoami(ctx, (username, passed) => {
		// Already checked: only the grants again, should they have been cut short.
		if (passed)
			return chain(ctx, grant_calls(ctx.sid, username), () => R.respond(ctx, { ok: true }));

		const db = enrolled(ctx, username);

		if (!db || !use_code(ctx, db, username, args))
			return;

		chain(ctx, [...mark_calls(ctx.sid, username), ...grant_calls(ctx.sid, username)],
			() => R.respond(ctx, { ok: true, codes_left: length(db.users[username].codes) }));
	});
}

/* ── one's own account ──────────────────────────────────────────────────── */

function view(username, db) {
	const u = db?.users?.[username], s = sections(cursor(), username);

	return {
		username,
		on: !!u,
		since: u?.since ?? 0,
		codes_left: length(u?.codes ?? []),
		clock: synced(),
		// Lists edited by hand that already name Orbo's groups with `!`.
		available: length(s) > 0 && (!!u || !length(filter(s, (x) => A.gate_conflict(x.read, x.write)))),
	};
}

function m_status(ctx) {
	whoami(ctx, (username) => R.respond(ctx, view(username, database())));
}

function m_start(ctx) {
	whoami(ctx, (username) => {
		const db = database();

		if (!db)
			return enrolled(ctx, username);

		const v = view(username, db);

		if (v.on || !v.available)
			return fail(ctx, 'conflict', v.on ? 'two-step sign-in is already on' : 'this account\'s rights were edited by hand');

		const secret = T.b32enc(random(20));

		pending[username] = { secret, at: mono() };
		R.respond(ctx, { secret, uri: T.uri(secret, username, trim(readfile('/proc/sys/kernel/hostname') ?? '')) });
	});
}

function m_confirm(ctx, args) {
	whoami(ctx, (username) => {
		const p = pending[username], db = database();

		if (!db)
			return enrolled(ctx, username);

		if (!p || mono() - p.at > T.PENDING_TTL || db.users[username]) {
			delete pending[username];
			return fail(ctx, 'conflict', 'start again');
		}

		const c = T.parse_code(args.code);

		if (!c?.totp)
			return bad(ctx, args.code ? 'bad-value' : 'required');

		const tm = times(args), r = T.check_totp({ secret: p.secret }, c.totp, tm);

		if (r.error)
			return bad(ctx, r.error, 0, !tm.synced);

		const codes = T.recovery_codes(random(T.RANDOM_CODES));

		// This session first: it stays signed in. The file before the gate: a power cut in between
		// leaves the account as it was until rpcd starts, never gated without its secret.
		chain(ctx, mark_calls(ctx.sid, username), () => {
			db.users[username] = { secret: p.secret, last: r.step, since: time(), salt: codes.salt, codes: codes.codes };
			save(db);
			gate_account(username, true);
			delete pending[username];
			delete tries[username];
			R.respond(ctx, { codes: codes.shown, status: view(username, db) });
			sign_out_others(username, ctx.sid);
		});
	});
}

/** Takes two-step sign-in off `username`. The gate first: never a gate without its secret. */
function turn_off(db, username) {
	gate_account(username, false);
	delete db.users[username];
	delete tries[username];
	save(db);
}

function m_disable(ctx, args) {
	whoami(ctx, (username) => {
		const db = enrolled(ctx, username);

		if (!db || !use_code(ctx, db, username, args))
			return;

		turn_off(db, username);
		R.respond(ctx, view(username, db));
	});
}

function m_new_codes(ctx, args) {
	whoami(ctx, (username) => {
		const db = enrolled(ctx, username);

		if (!db || !use_code(ctx, db, username, args))
			return;

		const codes = T.recovery_codes(random(T.RANDOM_CODES));

		db.users[username].salt = codes.salt;
		db.users[username].codes = codes.codes;
		save(db);
		R.respond(ctx, { codes: codes.shown, status: view(username, db) });
	});
}

/** An admin turns it off for somebody else who lost their phone and codes. One's own needs a code. */
function m_reset(ctx, args) {
	whoami(ctx, (me) => {
		const username = args.username;

		if (type(username) != 'string' || username == '')
			return fail(ctx, 'invalid', 'username required', { username: 'required' });

		if (username == me)
			return fail(ctx, 'invalid', 'use disable for your own account', { username: 'not-allowed' });

		const db = enrolled(ctx, username);

		if (!db)
			return;

		turn_off(db, username);
		warn(`orbo.twostep: ${me} turned two-step sign-in off for ${username}\n`);
		R.respond(ctx, { ok: true });
	});
}

/* ── when rpcd starts or reloads ────────────────────────────────────────── */

/**
 * The gate follows FILE: put back where a restored /etc/config/rpcd lost it, taken off where a
 * backup brought it to a router without the secret (nobody could pass). A damaged file changes nothing.
 */
function reconcile() {
	const db = database(), c = cursor(), names = {};
	let changed = false;

	if (!db) {
		warn(`orbo.twostep: ${T.FILE} is damaged, sign-in codes cannot be checked\n`);
		return;
	}

	c.foreach('rpcd', 'login', (s) => {
		if (type(s.username) == 'string')
			names[s.username] = true;
	});

	for (let name in keys(names)) {
		const on = !!db.users[name];

		if (T.set_gate(c, name, on)) {
			changed = true;
			warn(`orbo.twostep: two-step sign-in is ${on ? 'on again' : 'off (no secret on this router)'} for ${name}\n`);
		}
	}

	if (changed)
		c.commit('rpcd');
}

/** Gives the sessions past their second step their rights back after a reload of rpcd. */
function regrant() {
	all_sessions((list) => {
		for (let s in list)
			if (s.marked)
				for (let c in grant_calls(s.sid, s.name))
					C.bus().defer('session', c[0], c[1], () => null);
	});
}

for (let fn in [reconcile, regrant]) {
	try {
		fn();
	}
	catch (e) {
		C.drop();
		R.log('orbo.twostep', e);
	}
}

return {
	'orbo.twostep': {
		challenge: { args: {}, call: deferred(m_challenge) },
		verify: { args: { code: '', time: 0 }, call: deferred(m_verify) },
		status: { args: {}, call: deferred(m_status) },
		start: { args: {}, call: deferred(m_start) },
		confirm: { args: { code: '', time: 0 }, call: deferred(m_confirm) },
		disable: { args: { code: '', time: 0 }, call: deferred(m_disable) },
		newCodes: { args: { code: '', time: 0 }, call: deferred(m_new_codes) },
		reset: { args: { username: '' }, call: deferred(m_reset) },
	},
};
