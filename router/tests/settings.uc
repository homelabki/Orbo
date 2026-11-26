#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/settings.uc`, exit 0 = pass.
//
// Settings (#64): orbo.admin status and its refusals (the root password is not changed here, other
// tests sign in with it), and Force HTTPS as the UI does it: orbo.main.force_https through safe
// apply, which /etc/init.d/orbo-https copies to uhttpd.orbo.redirect_https; uhttpd.main untouched.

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

let rc, st;
let res = call('orbo.admin', 'status');
rc = res[0]; st = res[1];
check('orbo.admin status', rc == 0 && st?.password_set === true && type(st?.ssh?.keys) == 'int', res);

res = call('orbo.admin', 'setPassword', { password: 'short' });
check('a short password is refused', res[0] == 2 && res[1]?.error?.fields?.password == 'too-short', res);

const s = conn.call('session', 'create', { timeout: 300 });
const sid = s.ubus_rpc_session;

const main_before = sprintf('%J', cursor().get_all('uhttpd', 'main'));
conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects: [['orbo', 'read'], ['orbo', 'write']] });

function popen_sh(cmd) {
	const p = popen(cmd, 'r');
	const out = p.read('all');
	p.close();
	return out;
}

/** Force HTTPS as the UI does it: orbo.main.force_https through safe apply, kept. */
function set_https(v) {
	let r = call('orbo.apply', 'stage', { ubus_rpc_session: sid, label: 'Force HTTPS', ops: [
		{ op: 'set', config: 'orbo', section: 'main', values: { force_https: v } },
	] });
	check(`force_https=${v} staged`, r[0] == 0 && r[1]?.state == 'staged', r);
	r = call('orbo.apply', 'apply', { ubus_rpc_session: sid, timeout: 60 });
	check('confirming', r[1]?.state == 'confirming', r);
	for (let i = 0; i < 40; i++) {
		const x = call('orbo.apply', 'status', { ubus_rpc_session: sid })[1];
		if (x?.state != 'confirming' || !length(filter(x?.checks ?? [], (c) => c.status == 'pending')))
			break;
		popen_sh('sleep 1');
	}
	r = call('orbo.apply', 'keep', { ubus_rpc_session: sid });
	check('kept', r[1]?.last?.outcome == 'kept', r);
	let got = null;
	for (let i = 0; i < 20; i++) {
		got = cursor().get('uhttpd', 'orbo', 'redirect_https');
		if (got == v)
			break;
		popen_sh('sleep 1');
	}
	return got;
}

check('Force HTTPS on reaches uhttpd.orbo.redirect_https', set_https('1') == '1');
check('Force HTTPS off again', set_https('0') == '0');
check('uhttpd.main untouched', sprintf('%J', cursor().get_all('uhttpd', 'main')) == main_before);
conn.call('session', 'destroy', { ubus_rpc_session: sid });

printf('%s\n', failures ? `${failures} failed` : 'all passed');
exit(failures ? 1 : 0);
