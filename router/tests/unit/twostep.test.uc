// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Two-step sign-in (#395): the codes (RFC 6238 vectors), the gate on rpcd's login sections, the
// plugin (router/ucode/orbo-twostep.uc) against a small rpcd `session` object that works out rights
// and reclaims a session as rpcd does, and the SSH script (router/libexec/orbo-twostep).

'use strict';

import { test, eq, ok, done } from 't';
import * as T from 'orbo.twostep';
import * as A from 'orbo.accounts';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

global.clock = (monotonic) => [global.FAKE.mono, 0];
global.time = () => global.FAKE.wall;
global.warn = (...a) => { push(global.FAKE.log ??= [], join('', a)); };

const NOW = 1798600000, CLOCK = '/var/run/orbo/clock';
// Enough of router/acl/orbo.json to see what is granted (ui/src/api/acl.test.ts checks the real groups).
const ACL = {
	orbo: {
		read: { ubus: { session: ['access', 'destroy'], 'orbo.clients': ['list'], 'orbo.twostep': ['start'] }, uci: ['network'] },
		write: { ubus: { 'orbo.apply': ['apply'] }, uci: ['network'] },
	},
	'orbo-family': {
		read: { ubus: { 'orbo.parental': ['status'] } },
		write: { ubus: { 'orbo.parental': ['pauseGroup'] } },
	},
	'orbo-twostep': { read: { ubus: { 'orbo.twostep': ['challenge', 'verify'] } } },
};
const LUCI = { read: { ubus: { file: ['read'] } }, write: { ubus: { file: ['write'] } } };
const ROOT = { '.type': 'login', username: 'root', password: '$p$root', read: ['*'], write: ['*'] };

/* ── codes ──────────────────────────────────────────────────────────────── */

test('SHA-1, HMAC and TOTP vectors (FIPS 180, RFC 2202, RFC 6238)', () => {
	eq(hexenc(T.sha1('abc')), 'a9993e364706816aba3e25717850c26c9cd0d89d');
	eq(hexenc(T.sha1('')), 'da39a3ee5e6b4b0d3255bfef95601890afd80709');
	eq(hexenc(T.sha1('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq')), '84983e441c3bd26ebaae4aa1f95129e5e54670f1');
	eq(hexenc(T.hmac_sha1('Jefe', 'what do ya want for nothing?')), 'effcdf6ae5eb2fa2d27416d5f184df9c259a7c79');
	const key = '12345678901234567890';
	for (let t, code in { '59': '287082', '1111111109': '081804', '1111111111': '050471', '1234567890': '005924', '2000000000': '279037', '20000000000': '353130' })
		eq(T.hotp(key, int(int(t) / 30)), code, t);
	eq(T.b32enc(key), 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ');
	eq(T.b32dec('GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ'), key);
	eq(T.b32dec('G1'), null);
});

const KEY = '12345678901234567890', SECRET = T.b32enc(KEY);
const code_at = (t) => T.hotp(KEY, int(t / 30));

test('check_totp: drift, no reuse, wrong clock', () => {
	const u = { secret: SECRET, last: 0 }, at = (now, more) => ({ now, synced: true, ...(more ?? {}) });
	for (let d in [-30, 0, 30])
		eq(T.check_totp(u, code_at(NOW + d), at(NOW)).step, int((NOW + d) / 30), `${d}`);
	eq(T.check_totp(u, code_at(NOW + 90), at(NOW)).error, 'bad-code');
	u.last = int(NOW / 30);
	eq(T.check_totp(u, code_at(NOW), at(NOW)).error, 'used');
	eq(T.check_totp(u, code_at(NOW - 30), at(NOW)).error, 'used', 'older than the last one');
	eq(T.check_totp(u, code_at(NOW + 30), at(NOW)).step, int(NOW / 30) + 1);
	// The browser's time only counts while nothing set the router's clock.
	const boot = NOW - 86400 * 40;
	eq(T.check_totp(u, code_at(NOW + 60), at(boot, { client: NOW + 60 })).error, 'bad-code', 'clock set: ignored');
	eq(T.check_totp(u, code_at(NOW + 60), { now: boot, synced: false, client: NOW + 60 }).step, int(NOW / 30) + 2);
	eq(T.check_totp(u, code_at(NOW), { now: boot, synced: false, client: NOW }).error, 'used', 'an old code with an old time');
	eq(T.check_totp(u, code_at(NOW), { now: boot, synced: false }).error, 'bad-code');
	// A `last` from a browser that was years ahead does not lock the app out.
	eq(T.check_totp({ secret: SECRET, last: int(NOW / 30) + 9999 }, code_at(NOW), at(NOW)).step, int(NOW / 30));
	eq(T.check_totp({}, '000000', at(NOW)).error, 'bad-code', 'no secret, no code');
});

test('recovery codes, what was typed, the wait, the address of the QR code', () => {
	let raw = '';
	for (let i = 0; i < T.RANDOM_CODES; i++) raw += chr((i * 37 + 11) & 255);
	const r = T.recovery_codes(raw), u = { salt: r.salt, codes: r.codes };
	eq([length(r.shown), length(uniq(r.shown))], [10, 10]);
	ok(match(r.shown[0], /^[0-9a-hjkmnp-tv-z]{5}-[0-9a-hjkmnp-tv-z]{5}$/), r.shown[0]);
	eq(index(sprintf('%J', u), replace(r.shown[0], '-', '')), -1, 'only hashes are kept');
	const p = T.parse_code(' ' + uc(r.shown[3]) + ' ');
	const left = T.use_recovery(u, p.recovery);
	eq(length(left), 9);
	eq(T.use_recovery({ salt: r.salt, codes: left }, p.recovery), null, 'once');
	eq(T.parse_code('123 456'), { totp: '123456' });
	eq(T.parse_code('OIL00-00000'), { recovery: '0110000000' });
	for (let bad in ['', '12345', '1234567', 'abcdefghju', null, 12])
		eq(T.parse_code(bad), null, `${bad}`);
	eq(map([1, 4, 5, 6, 9, 10, 500], (n) => T.wait_after(n)), [0, 0, 30, 60, 480, 900, 900]);
	eq(T.uri('ABC', 'a b', 'Orbo:x'), 'otpauth://totp/Orbo%20Orbo%3Ax:a%20b?secret=ABC&issuer=Orbo%20Orbo%3Ax&algorithm=SHA1&digits=6&period=30');
	eq([T.parse(null), T.parse('{'), T.parse('{"v":1}')], [{ v: 1, users: {} }, null, null]);
});

/* ── the gate ───────────────────────────────────────────────────────────── */

test('gate: lists and roles come back; rights as rpcd works them out', () => {
	for (let role in A.ROLES) {
		const l = A.lists_for(role), g = A.gate(l.read, l.write);
		const s = { username: 'x', password: '$5$a', ...g }, a = A.accounts([s])[0];
		eq([a.role, a.twostep, a.read, a.write], [role, true, l.read, l.write ?? []], role);
		for (let grp in A.GATED)
			for (let perm in ['read', 'write'])
				ok(!A.permits(g, perm, grp), `${role} ${perm} ${grp}`);
		ok(A.permits(g, 'read', 'orbo-twostep'), role);
		eq(A.permits(g, 'read', 'luci-base'), role != 'family', 'LuCI as before');
		eq(A.permits(g, 'write', 'luci-base'), role == 'admin', 'LuCI as before');
	}
	// Write only: write implies read, the gate must hold for both.
	const g = A.gate(null, ['*']);
	eq([A.permits(g, 'read', 'orbo'), A.permits(g, 'write', 'orbo'), A.permits(g, 'read', 'luci-base')], [false, false, true]);
	eq(A.accounts([{ username: 'x', read: ['*', '!orbo'] }])[0].twostep, false, 'a hand-made !orbo is not ours');
	ok(A.gate_conflict(['*', '!orbo'], null));
});

/* ── a small rpcd ───────────────────────────────────────────────────────── */

const here = sourcepath(0, true);
let S, api;	// open sessions { sid: { data, acl } }; the plugin's methods

function logins() {
	return filter(values(global.FAKE.uciconf.rpcd), (s) => s['.type'] == 'login');
}

function setup_acls(ses, login) {
	for (let group, def in { ...ACL, 'luci-base': LUCI })
		for (let perm in ['read', 'write'])
			if (def[perm] && A.permits(login, perm, group)) {
				for (let o, fns in def[perm].ubus)
					for (let f in fns) ses.acl[`ubus ${o} ${f}`] = true;
				for (let o in def[perm].uci ?? []) ses.acl[`uci ${o} ${perm}`] = true;
				ses.acl[`access-group ${group} ${perm}`] = true;
			}
}

let next = 0, apply_sid = null;

/** `session login`, the password taken as right. */
function login(user) {
	const l = filter(logins(), (s) => s.username == user)[0];
	let sid = apply_sid && S[apply_sid]?.data?.username == user ? apply_sid : null;	// rpc_reclaim_apply_session
	if (!sid) {
		sid = `s${++next}`;
		S[sid] = { data: {}, acl: {} };
	}
	setup_acls(S[sid], l);
	S[sid].data.username = user;
	return sid;
}

function defer(object, method, args, cb, datacb) {
	const s = S[args.ubus_rpc_session];
	if (object != 'session' || (method != 'list' && !s)) { cb(4, null); return {}; }
	if (method == global.FAKE.break_on) { cb(9, null); return {}; }
	switch (method) {
	case 'list': for (let sid, x in S) datacb({ ubus_rpc_session: sid, data: { ...x.data } }); cb(0, null); break;
	case 'get': cb(0, { values: { ...s.data } }); break;
	case 'set': for (let k, v in args.values) s.data[k] = v; cb(0, null); break;
	case 'unset': for (let k in args.keys) delete s.data[k]; cb(0, null); break;
	case 'grant': for (let o in args.objects) s.acl[`${args.scope} ${o[0]} ${o[1]}`] = true; cb(0, null); break;
	case 'destroy': delete S[args.ubus_rpc_session]; cb(0, null); break;
	}
	return {};
}

const load_plugin = () => { api = loadfile(here + '/../../ucode/orbo-twostep.uc')()['orbo.twostep']; };

/** SIGHUP: the sessions stay, their rights are worked out again from `username`. */
function rpcd_reload() {
	for (let sid, s in S) {
		s.acl = {};
		const l = filter(logins(), (x) => x.username == s.data.username)[0];
		if (l) setup_acls(s, l);
	}
	load_plugin();
}

function reset(extra) {
	let rnd = '';
	for (let i = 0; i < 200; i++) rnd += chr((i * 91 + 7) & 255);
	S = {}; next = 0; apply_sid = null;
	global.FAKE = {
		defer, wall: NOW, mono: 1000,
		files: { '/dev/urandom': rnd, [CLOCK]: '', [T.ACL_FILE]: sprintf('%J', ACL), '/proc/sys/kernel/hostname': 'orbo\n' },
		uciconf: { rpcd: { cfg1: json(sprintf('%J', ROOT)), ...(extra ?? {}) } },
	};
	load_plugin();
}

function raw(sid, method, args) {
	const replies = [];
	api[method].call({
		args: { ...(args ?? {}), ubus_rpc_session: sid },
		reply: (data, code) => push(replies, { code: code ?? 0, data }), defer: () => ({}),
	});
	eq(length(replies), 1, `${method} answers once`);
	return replies[0];
}

/** A call through uhttpd: refused unless the session may make it. */
function call(sid, method, args) {
	if (!S[sid]?.acl?.[`ubus orbo.twostep ${method}`])
		return { code: -32002 };
	return raw(sid, method, args);
}

const db = () => json(global.FAKE.files[T.FILE] ?? 'null');
const app = (secret, t) => T.hotp(T.b32dec(secret), int((t ?? global.FAKE.wall) / 30));
const err = (r) => r.data?.error?.fields?.code;
const can = (sid, what) => !!S[sid]?.acl?.[what];

/** Turns it on for `user`: { sid, secret, codes }. */
function enrol(user) {
	const sid = login(user), secret = raw(sid, 'start').data.secret;
	const r = raw(sid, 'confirm', { code: app(secret) });
	global.FAKE.wall += 30;
	return { sid, secret, codes: r.data.codes };
}

test('enrolment: nothing changes before the first right code', () => {
	reset();
	const old = login('root'), sid = login('root');
	eq(call(sid, 'start').code, 0);
	const secret = raw(sid, 'start').data.secret;
	eq([length(secret), db(), global.FAKE.uciconf.rpcd.cfg1], [32, null, ROOT]);
	eq(err(raw(sid, 'confirm', { code: app(secret, NOW + 3000) })), 'bad-code');
	eq(raw(sid, 'confirm', { code: '' }).data.error.fields, { code: 'required' });
	const r = raw(sid, 'confirm', { code: app(secret) });
	eq([length(r.data.codes), r.data.status.on, r.data.status.codes_left], [10, true, 10]);
	eq(global.FAKE.uciconf.rpcd.cfg1.read, ['*', '!orbo', '!orbo-family', 'orbo-twostep']);
	eq(global.FAKE.uciconf.rpcd.cfg1.write, ['*', '!orbo', '!orbo-family']);
	eq(global.FAKE.perms[T.FILE + '.tmp'], 0600);
	ok(can(sid, 'ubus orbo.apply apply'), 'this session stays');
	eq(S[old], null, 'the others end');
	eq(index(sprintf('%J', raw(sid, 'status').data), secret), -1, 'the secret is told once');
	eq(raw(sid, 'start').data.error.kind, 'conflict');
});

test('the password alone gets nothing from Orbo; the code opens this session only', () => {
	reset();
	const e = enrol('root'), a = login('root'), b = login('root');
	eq(filter(keys(S[a].acl), (k) => match(k, /orbo/)),
		['ubus orbo.twostep challenge', 'ubus orbo.twostep verify', 'access-group orbo-twostep read']);
	ok(can(a, 'ubus file write'), 'LuCI is as before');
	eq(call(a, 'start').code, -32002);
	eq(call(a, 'challenge').data, { username: 'root', required: true, clock: true, wait: 0 });
	eq(err(call(a, 'verify', { code: '000000' })), 'bad-code');
	ok(!can(a, 'ubus orbo.clients list'));
	eq(call(a, 'verify', { code: app(e.secret) }).data, { ok: true, codes_left: 10 });
	for (let k in ['ubus orbo.clients list', 'ubus orbo.apply apply', 'uci network read', 'uci network write', 'access-group orbo write'])
		ok(can(a, k), k);
	ok(!can(b, 'ubus orbo.clients list'), 'not the other session');
	eq(err(call(b, 'verify', { code: app(e.secret) })), 'used', 'the same code twice');
	eq(call(a, 'challenge').data.required, false);
});

test('a waiting apply does not hand the checked session to the password alone', () => {
	reset();
	const e = enrol('root'), a = login('root');
	call(a, 'verify', { code: app(e.secret) });
	for (let owner in [a, e.sid]) {
		apply_sid = owner;
		const b = login('root');
		ok(b != owner, 'a new session');
		ok(!can(b, 'ubus orbo.clients list'));
	}
});

test('a session call that fails grants nothing', () => {
	reset();
	const e = enrol('root'), a = login('root');
	global.FAKE.break_on = 'unset';
	eq(call(a, 'verify', { code: app(e.secret) }).data.error.kind, 'unknown');
	ok(!can(a, 'ubus orbo.clients list'));
	eq(S[a].data, { username: 'root' });
});

test('rpcd reload: checked sessions keep their rights, the others stay out', () => {
	reset();
	const e = enrol('root'), a = login('root'), b = login('root');
	call(a, 'verify', { code: app(e.secret) });
	rpcd_reload();
	ok(can(a, 'ubus orbo.apply apply') && can(e.sid, 'ubus orbo.apply apply'));
	ok(!can(b, 'ubus orbo.clients list'));
});

test('roles: a read-only account gets its read part only', () => {
	reset({ v: { '.type': 'login', username: 'viewer', password: '$5$x', read: ['*'] } });
	const e = enrol('viewer'), a = login('viewer');
	eq(global.FAKE.uciconf.rpcd.cfg1, ROOT, 'root untouched');
	call(a, 'verify', { code: app(e.secret) });
	ok(can(a, 'ubus orbo.clients list') && !can(a, 'ubus orbo.apply apply') && !can(a, 'uci network write'));
	eq(global.FAKE.uciconf.rpcd.v.write, null);
});

test('several login sections with one name are all gated', () => {
	reset({ again: { ...ROOT, password: '$5$other' } });
	const e = enrol('root');
	for (let s in logins()) ok('!orbo' in s.read, s.password);
	global.FAKE.wall += 30;
	eq(raw(e.sid, 'disable', { code: app(e.secret) }).data.on, false);
	for (let s in logins()) eq([s.read, s.write], [['*'], ['*']]);
});

test('wrong codes: the wait, and a recovery code all the same', () => {
	reset();
	const e = enrol('root'), a = login('root');
	for (let i = 0; i < 4; i++)
		eq(call(a, 'verify', { code: '000000' }).data.error.fields, { code: 'bad-code' });
	eq(call(a, 'verify', { code: '000000' }).data.error.fields.wait, '30');
	const r = call(a, 'verify', { code: app(e.secret) });
	eq(r.data.error.fields, { code: 'wait', wait: '30' }, 'even a right one');
	eq(call(login('root'), 'challenge').data.wait, 30, 'the account waits, not the session');
	eq(call(a, 'verify', { code: e.codes[0] }).data, { ok: true, codes_left: 9 });
	const b = login('root');
	eq(err(call(b, 'verify', { code: e.codes[0] })), 'bad-code', 'once');
	for (let i = 0; i < 5; i++) call(b, 'verify', { code: '000000' });
	global.FAKE.mono += 30;
	global.FAKE.wall += 30;
	eq(call(b, 'verify', { code: app(e.secret) }).code, 0, 'after the wait');
});

test('no time server since the start: the browser says the time', () => {
	reset();
	const e = enrol('root'), a = login('root'), real = NOW + 86400;
	global.FAKE.wall = NOW - 86400 * 30;
	eq(err(call(a, 'verify', { code: app(e.secret, real), time: real })), 'bad-code');
	delete global.FAKE.files[CLOCK];
	eq(call(a, 'challenge').data.clock, false);
	eq(call(a, 'verify', { code: '000000' }).data.error.fields, { code: 'bad-code', clock: 'unset' });
	eq(call(a, 'verify', { code: app(e.secret, real), time: real }).code, 0);
	eq(err(call(login('root'), 'verify', { code: app(e.secret, real), time: real })), 'used');
});

test('off and new recovery codes need a code; an admin turns it off for others only', () => {
	reset({ v: { '.type': 'login', username: 'viewer', password: '$5$x', read: ['*'] } });
	const v = enrol('viewer'), e = enrol('root');
	eq(err(raw(e.sid, 'disable', { code: '000000' })), 'bad-code');
	global.FAKE.files['/dev/urandom'] = join('', map(split(global.FAKE.files['/dev/urandom'], ''), (c) => chr(ord(c) ^ 85)));
	const n = raw(e.sid, 'newCodes', { code: app(e.secret) }).data;
	eq([length(n.codes), n.status.codes_left], [10, 10]);
	eq(err(raw(e.sid, 'disable', { code: e.codes[1] })), 'bad-code', 'the old ones are gone');
	eq(raw(e.sid, 'reset', { username: 'root' }).data.error.fields, { username: 'not-allowed' });
	eq(raw(e.sid, 'reset', { username: 'viewer' }).data, { ok: true });
	eq(global.FAKE.uciconf.rpcd.v.read, ['*']);
	eq(raw(e.sid, 'disable', { code: n.codes[0] }).data.on, false);
	eq([global.FAKE.uciconf.rpcd.cfg1, db().users], [ROOT, {}]);
	ok(can(login('root'), 'ubus orbo.apply apply'));
});

test('start: the gate follows the file (restored backups), a damaged file changes nothing', () => {
	reset();
	enrol('root');
	const file = global.FAKE.files[T.FILE], gated = json(sprintf('%J', global.FAKE.uciconf.rpcd.cfg1));
	// An older /etc/config/rpcd comes back: gated again.
	global.FAKE.uciconf.rpcd.cfg1 = json(sprintf('%J', ROOT));
	load_plugin();
	eq(global.FAKE.uciconf.rpcd.cfg1, gated);
	// A backup on another router has no secret: the password alone again, not a locked door.
	delete global.FAKE.files[T.FILE];
	load_plugin();
	eq(global.FAKE.uciconf.rpcd.cfg1, ROOT);
	global.FAKE.uciconf.rpcd.cfg1 = json(sprintf('%J', gated));
	global.FAKE.files[T.FILE] = substr(file, 0, 40);
	global.FAKE.commits = [];
	load_plugin();
	eq([global.FAKE.uciconf.rpcd.cfg1, global.FAKE.commits], [gated, []]);
	ok(match(call(login('root'), 'verify', { code: '000000' }).data.error.message, /orbo-twostep off root/));
});

test('lists edited by hand that name the gate: refused, nothing to undo', () => {
	reset({ h: { '.type': 'login', username: 'hand', password: '$5$x', read: ['*', '!orbo-family'] } });
	const sid = login('hand');
	eq(raw(sid, 'status').data.available, false);
	eq(raw(sid, 'start').data.error.kind, 'conflict');
});

test('accounts (#257): the role changes under the gate; a removed account leaves no secret', () => {
	reset({ v: { '.type': 'login', username: 'viewer', password: '$5$x', read: ['*'] } });
	const e = enrol('viewer'), acc = loadfile(here + '/../../ucode/orbo-accounts.uc')()['orbo.accounts'];
	const run = (m, args) => acc[m].call({ args, reply: (d) => die(sprintf('%J', d)) });
	const r = run('update', { username: 'viewer', role: 'admin' });
	eq([r.accounts[1].role, r.accounts[1].twostep, r.accounts[0].twostep], ['admin', true, false]);
	eq(global.FAKE.uciconf.rpcd.v.write, ['*', '!orbo', '!orbo-family']);
	eq(S[e.sid], null, 'its checked session ends too');
	run('remove', { username: 'viewer' });
	eq(db().users, {});
});

test('SSH: list, off, release', () => {
	reset();
	enrol('root');
	global.ORBO_TWOSTEP_TEST = true;
	const cli = loadfile(here + '/../../libexec/orbo-twostep')().main;
	const print_ = global.print, printf_ = global.printf;
	let out = '';
	const quiet = (fn) => { global.print = (...a) => { out += join('', a); }; global.printf = (...a) => { out += sprintf(...a); }; const r = fn(); global.print = print_; global.printf = printf_; return r; };
	const gated = json(sprintf('%J', global.FAKE.uciconf.rpcd.cfg1));
	eq(quiet(() => cli('list')), 0);
	eq(quiet(() => cli('release')), 0);
	eq([global.FAKE.uciconf.rpcd.cfg1, length(db().users)], [ROOT, 1], 'removal keeps the secret');
	global.FAKE.uciconf.rpcd.cfg1 = json(sprintf('%J', gated));
	eq(quiet(() => cli('off', 'nobody')), 1);
	eq(quiet(() => cli('off')), 0);
	eq([global.FAKE.uciconf.rpcd.cfg1, db().users], [ROOT, {}]);
	global.FAKE.uciconf.rpcd.cfg1 = json(sprintf('%J', gated));
	global.FAKE.files[T.FILE] = 'garbage';
	eq(quiet(() => cli('off', 'root')), 0);
	eq([global.FAKE.uciconf.rpcd.cfg1, global.FAKE.files[T.FILE]], [ROOT, null]);
	eq(quiet(() => cli()), 1);
});

done();
