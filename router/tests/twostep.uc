#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/twostep.uc`, exit 0 = pass.
//
// Two-step sign-in (#395) against the real rpcd: with the password alone a session has none of Orbo's
// rights (LuCI's stay), a code or a recovery code gives them to that session only, a waiting `uci apply`
// does not hand the checked session to the next sign-in, a reload of rpcd keeps the rights of checked
// sessions and gives none to the others, `sysupgrade -b` leaves the secret out, and the SSH command turns
// it off. tests/integration/run.sh repeats the sign-in over HTTP.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, stat, readfile, writefile, unlink } from 'fs';
import * as T from 'orbo.twostep';

const conn = ubus.connect();
const USER = 'orbo-2step', PASS = 'quiet-harbor-lantern-58';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function call(obj, method, args) {
	const r = conn.call(obj, method, args ?? {});
	return [conn.error(true) ?? 0, r];
}

function sh(cmd) {
	const p = popen(cmd + ' 2>&1', 'r');
	const out = p.read('all');
	p.close();
	return trim(out);
}

const login = () => conn.call('session', 'login', { username: USER, password: PASS, timeout: 300 })?.ubus_rpc_session;
const access = (sid, scope, object, fn) =>
	conn.call('session', 'access', { ubus_rpc_session: sid, scope, object, function: fn })?.access === true;
const two = (sid, method, args) => call('orbo.twostep', method, { ...(args ?? {}), ubus_rpc_session: sid });
const lists = () => {
	let out = null;
	cursor().foreach('rpcd', 'login', (s) => { if (s.username == USER) out = [s.read, s.write]; });
	return out;
};

/** `verify` through uhttpd, as the browser does: conn.call() drops the body of an error. Its fields. */
function refused(sid, args) {
	const body = sprintf('%J', { jsonrpc: '2.0', id: 1, method: 'call', params: [sid, 'orbo.twostep', 'verify', args] });
	const out = sh(`uclient-fetch -q -O - --header 'Content-Type: application/json' --post-data='${body}' http://127.0.0.1:8888/ubus`);

	try {
		const r = json(out)?.result;
		return r?.[0] == 2 ? r[1]?.error?.fields : { unexpected: out };
	}
	catch (e) {
		return { unexpected: out };
	}
}

let secret = null, last = 0;
/** The app's next code: waits for a new time step, a code is never taken twice. */
function code() {
	while (int(time() / 30) <= last)
		sleep(1000);
	last = int(time() / 30);
	return T.hotp(T.b32dec(secret), last);
}

function orbo_rights(sid) {
	return access(sid, 'ubus', 'orbo.clients', 'list') && access(sid, 'ubus', 'orbo.apply', 'apply') &&
		access(sid, 'uci', 'network', 'write') && access(sid, 'access-group', 'orbo', 'write');
}

function no_orbo_rights(sid) {
	const acl = json(readfile(T.ACL_FILE));
	const bad = [];

	for (let group in ['orbo', 'orbo-family'])
		for (let perm in ['read', 'write'])
			for (let o, fns in acl[group][perm]?.ubus ?? {})
				if (index(o, 'orbo.') == 0)
					for (let f in fns)
						if (access(sid, 'ubus', o, f))
							push(bad, `${o} ${f}`);

	for (let g in ['orbo', 'orbo-family'])
		if (access(sid, 'access-group', g, 'read') || access(sid, 'access-group', g, 'write'))
			push(bad, g);

	return bad;
}

/** A change waiting for `uci confirm`, applied by `sid`, as orbo.apply does it. */
function waiting(sid, fn) {
	const set = call('uci', 'set', { config: 'orbo', section: 'main', values: { twostep_test: '1' }, ubus_rpc_session: sid });
	const applied = call('uci', 'apply', { rollback: true, timeout: 30, ubus_rpc_session: sid });

	check('a change waits for Keep', set[0] == 0 && applied[0] == 0, [set, applied]);
	fn();
	call('uci', 'rollback', { ubus_rpc_session: sid });
	sleep(2000);
}

call('orbo.accounts', 'remove', { username: USER });
check('an admin account', call('orbo.accounts', 'add', { username: USER, password: PASS, role: 'admin' })[0] == 0);
const root_before = sh('uci show rpcd | grep -v 2step');

/* ── before: rpcd's own behaviour this feature has to live with ─────────── */

let own = login();
check('without two-step the password opens Orbo', orbo_rights(own));
waiting(own, () => check('rpcd hands the applying session to the next sign-in (why T.MARK exists)', login() == own));

/* ── turning it on ──────────────────────────────────────────────────────── */

const other = login();
let r = two(own, 'start');
secret = r[1]?.secret;
check('start: a secret and its address', length(secret) == 32 && index(r[1]?.uri, 'otpauth://totp/') == 0, r[0]);
check('start alone changes nothing', lists()?.[0]?.[0] == '*' && length(lists()[0]) == 1, lists());
check('a wrong code is refused', two(own, 'confirm', { code: '12345' })[0] == 2);
r = two(own, 'confirm', { code: code(), time: time() });
const codes = r[1]?.codes ?? [];
check('confirm: ten recovery codes', r[0] == 0 && length(codes) == 10, r[0]);
check('the login section has the gate', lists()?.[0]?.[1] == '!orbo', lists());
check('the file is root only', stat(T.FILE)?.mode == 0600 && stat(T.FILE)?.uid == 0, stat(T.FILE));
check('no other account changed', sh('uci show rpcd | grep -v 2step') == root_before);
sleep(1000);
check('this session stays signed in', orbo_rights(own));
check('the other one has ended', call('session', 'get', { ubus_rpc_session: other })[0] != 0);

/* ── the password alone ─────────────────────────────────────────────────── */

let sid = login();
check('the password still signs in (LuCI needs it)', sid != null && sid != own);
check('but gives none of Orbo\'s rights', length(no_orbo_rights(sid)) == 0, no_orbo_rights(sid));
check('LuCI\'s rights are untouched', access(sid, 'access-group', 'luci-base', 'read') && access(sid, 'uci', 'network', 'read'));
check('challenge: a code is required', two(sid, 'challenge')[1]?.required === true);
check('a wrong code gives nothing', two(sid, 'verify', { code: '000000' })[0] == 2 && length(no_orbo_rights(sid)) == 0);

const c = code();
r = two(sid, 'verify', { code: c, time: time() });
check('the right code opens this session', r[0] == 0 && orbo_rights(sid), r);
let next = login();
check('and no other', length(no_orbo_rights(next)) == 0);
r = refused(next, { code: c, time: time() });
check('a code works once', r?.code == 'used' && length(no_orbo_rights(next)) == 0, r);

waiting(sid, () => {
	const s = login();
	check('a waiting change does not hand the checked session to the password alone', s != null && s != sid && length(no_orbo_rights(s)) == 0);
});

/* ── rpcd reloads at every package install ──────────────────────────────── */

next = login();
sh('/etc/init.d/rpcd reload');
sleep(5000);
for (let i = 0; i < 20 && call('orbo.twostep', 'challenge', { ubus_rpc_session: sid })[0] != 0; i++)
	sleep(1000);
check('after a reload the checked session keeps its rights', orbo_rights(sid));
check('and the others still have none', length(no_orbo_rights(next)) == 0, no_orbo_rights(next));

/* ── recovery codes, wrong codes ────────────────────────────────────────── */

// Before the wrong ones: waiting for a new time step could outlast the 30 seconds.
const good = code();
for (let i = 0; i < 5; i++)
	r = refused(next, { code: '000000' });
check('the fifth wrong code makes the account wait', r?.code == 'bad-code' && r?.wait == '30', r);
r = refused(next, { code: good, time: time() });
check('even with a right code', r?.code == 'wait' && length(no_orbo_rights(next)) == 0, r);
check('a recovery code still works', two(next, 'verify', { code: codes[0] })[1]?.codes_left == 9 && orbo_rights(next));
check('once', two(login(), 'verify', { code: codes[0] })[0] == 2);

/* ── backups ────────────────────────────────────────────────────────────── */

const tar = '/tmp/orbo-twostep-test.tar.gz';
sh(`sysupgrade -b ${tar}`);
const listed = sh(`tar -tzf ${tar}`);
check('sysupgrade -b keeps Orbo\'s files', index(listed, 'etc/orbo/orbo.key') >= 0 && index(listed, 'etc/config/rpcd') >= 0);
check('but not the secrets', index(listed, 'twostep') < 0, listed);
check('sysupgrade -l neither', index(sh('sysupgrade -l'), 'twostep') < 0);
unlink(tar);
// A firmware upgrade (no CONF_BACKUP) keeps them.
writefile('/tmp/orbo-twostep-list', `${T.FILE}\n/etc/orbo/orbo.key\n`);
sh('. /lib/upgrade/orbo-twostep.sh; orbo_twostep_conffiles /tmp/orbo-twostep-list');
check('an upgrade keeps them', index(readfile('/tmp/orbo-twostep-list'), T.FILE) >= 0);
unlink('/tmp/orbo-twostep-list');

/* ── the way back over SSH ──────────────────────────────────────────────── */

check('orbo-twostep list', index(sh('/usr/libexec/orbo-twostep list'), `${USER}: two-step sign-in is on`) >= 0);
check('orbo-twostep off', index(sh(`/usr/libexec/orbo-twostep off ${USER}`), 'is off for') >= 0);
check('the login section is as before', sprintf('%J', lists()) == sprintf('%J', [['*'], ['*']]), lists());
check('the password alone opens Orbo again', orbo_rights(login()));

call('orbo.accounts', 'remove', { username: USER });
sh('uci -q delete orbo.main.twostep_test; uci commit orbo');
check('root is as it was', sh('uci show rpcd | grep -v 2step') == root_before);

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
