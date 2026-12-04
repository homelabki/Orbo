#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/accounts.uc`, exit 0 = pass.
//
// accounts (#257): orbo.accounts writes rpcd login sections, and rpcd (the same sign-in LuCI uses)
// enforces them: a read-only account signs in, may read everything (Orbo's and LuCI's groups) and
// is denied every write; an admin account gets the writes; an account made by hand for LuCI is
// listed and signs in. root's section is never touched. tests/integration/run.sh repeats the
// read-only check over HTTP, through Orbo's /ubus and LuCI's sign-in page.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen } from 'fs';

const conn = ubus.connect();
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
	const p = popen(cmd, 'r');
	const out = p.read('all');
	p.close();
	return trim(out);
}

function root_section() {
	let out = null;
	cursor().foreach('rpcd', 'login', (s) => { if (s.username == 'root') out = sprintf('%J', s); });
	return out;
}

function login(user, pass) {
	return conn.call('session', 'login', { username: user, password: pass, timeout: 120 })?.ubus_rpc_session;
}

function access(sid, scope, object, fn) {
	return conn.call('session', 'access', { ubus_rpc_session: sid, scope, object, function: fn })?.access === true;
}

const PASS = 'quiet-harbor-lantern-58', PASS2 = 'amber-meadow-copper-19';
const root_before = root_section();
check('root has a login section', root_before != null);

// Leftovers of an earlier run.
for (let u in ['orbo-ro', 'orbo-adm', 'orbo-hand'])
	call('orbo.accounts', 'remove', { username: u });
const c0 = cursor();
c0.delete('rpcd', 'orbo_hand');
c0.commit('rpcd');

const t0 = clock();
let res = call('orbo.accounts', 'add', { username: 'orbo-ro', password: PASS, role: 'readonly' });
const t1 = clock();
check('add a read-only account', res[0] == 0 && length(filter(res[1]?.accounts ?? [], (a) => a.username == 'orbo-ro' && a.role == 'readonly')) == 1, res);
printf('     (hashing took %.2f s)\n', (t1[0] - t0[0]) + (t1[1] - t0[1]) / 1e9);
check('a taken name is refused', call('orbo.accounts', 'add', { username: 'orbo-ro', password: PASS, role: 'admin' })[0] == 2);
check('root cannot be removed', call('orbo.accounts', 'remove', { username: 'root' })[0] == 2);
check('root cannot be changed', call('orbo.accounts', 'update', { username: 'root', role: 'readonly' })[0] == 2);

// The read-only account, through rpcd itself.
check('a wrong password is refused', login('orbo-ro', 'not-the-password') == null);
let sid = login('orbo-ro', PASS);
check('the read-only account signs in (session login, as LuCI does)', sid != null);

if (sid) {
	for (let c in [['orbo.apply', 'status'], ['orbo.accounts', 'list'], ['orbo.clients', 'list'], ['uci', 'get'], ['system', 'board']])
		check(`read-only may call ${c[0]} ${c[1]}`, access(sid, 'ubus', c[0], c[1]));
	check('read-only may read uci network', access(sid, 'uci', 'network', 'read'));
	check('read-only gets the orbo group read only', access(sid, 'access-group', 'orbo', 'read') && !access(sid, 'access-group', 'orbo', 'write'));
	for (let c in [['orbo.apply', 'stage'], ['orbo.apply', 'apply'], ['orbo.accounts', 'add'], ['orbo.admin', 'setPassword'],
		['orbo.terminal', 'open'], ['system', 'reboot'], ['uci', 'set'], ['luci', 'setPassword'], ['file', 'write']])
		check(`read-only is denied ${c[0]} ${c[1]}`, !access(sid, 'ubus', c[0], c[1]));
	check('read-only may not write uci network', !access(sid, 'uci', 'network', 'write'));

	// LuCI's own groups (installed in the test image): read, never write.
	const lg = sh("ls /usr/share/rpcd/acl.d/ | grep -c '^luci'");
	if (+lg > 0) {
		check('read-only gets luci-base read', access(sid, 'access-group', 'luci-base', 'read'));
		check('read-only does not get luci-base write', !access(sid, 'access-group', 'luci-base', 'write'));
	}

	// A write as this session, the way uhttpd passes it: orbo.apply stage checks the session's uci rights.
	res = call('orbo.apply', 'stage', { ubus_rpc_session: sid, label: 'accounts test',
		ops: [{ op: 'set', config: 'dhcp', section: 'lan', values: { leasetime: '11h' } }] });
	check('a write staged with the read-only session is refused', res[0] != 0, res);
	call('orbo.apply', 'discard', { ubus_rpc_session: sid });
	conn.call('session', 'destroy', { ubus_rpc_session: sid });
}

// Change it to admin with a new password: the old password stops working.
res = call('orbo.accounts', 'update', { username: 'orbo-ro', role: 'admin', password: PASS2 });
check('update role and password', res[0] == 0, res);
check('the old password is refused', login('orbo-ro', PASS) == null);
sid = login('orbo-ro', PASS2);
check('signs in with the new password', sid != null);
if (sid) {
	check('now an admin: may stage', access(sid, 'ubus', 'orbo.apply', 'stage'));
	check('now an admin: luci-base write', !(+sh("ls /usr/share/rpcd/acl.d/ | grep -c '^luci'")) || access(sid, 'access-group', 'luci-base', 'write'));
	conn.call('session', 'destroy', { ubus_rpc_session: sid });
}

// An account made by hand, as the OpenWrt wiki shows for LuCI (uhttpd -m hash): listed and signs in.
const hash = sh(`uhttpd -m '${PASS}'`);
const c = cursor();
c.set('rpcd', 'orbo_hand', 'login');
c.set('rpcd', 'orbo_hand', 'username', 'orbo-hand');
c.set('rpcd', 'orbo_hand', 'password', hash);
c.set('rpcd', 'orbo_hand', 'read', ['*']);
c.commit('rpcd');
res = call('orbo.accounts', 'list');
check('a hand-made LuCI account is listed as read-only',
	length(filter(res[1]?.accounts ?? [], (a) => a.username == 'orbo-hand' && a.role == 'readonly' && a.password == 'hash')) == 1, res);
sid = login('orbo-hand', PASS);
check('and signs in', sid != null && access(sid, 'ubus', 'orbo.apply', 'status') && !access(sid, 'ubus', 'orbo.apply', 'stage'));
if (sid)
	conn.call('session', 'destroy', { ubus_rpc_session: sid });

// Removing an account ends its open sessions (rpcd would keep their rights until they time out).
const open_sid = login('orbo-ro', PASS2);
check('signed in before the removal', open_sid != null && access(open_sid, 'ubus', 'orbo.apply', 'stage'));
for (let u in ['orbo-ro', 'orbo-hand'])
	check(`remove ${u}`, call('orbo.accounts', 'remove', { username: u })[0] == 0);
sleep(1500);
check('the removed account\'s open session is gone', open_sid != null && !access(open_sid, 'ubus', 'orbo.apply', 'status'));
check('a removed account cannot sign in', login('orbo-ro', PASS2) == null);
check('root section unchanged', root_section() == root_before, [root_before, root_section()]);

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
