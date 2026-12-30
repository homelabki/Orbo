#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/acl.uc`, exit 0 = pass.
//
// root logs in with `list read '*'` / `list write '*'` (OpenWrt default), so it also gets
// LuCI's groups and cannot prove anything about ours. This test adds a temporary rpcd login
// that holds only the "orbo" group (plus rpcd's "unauthenticated"), then checks with
// `session access` that every grant in /usr/share/rpcd/acl.d/orbo.json is allowed and
// that calls outside it are denied.

import { readfile, popen } from 'fs';
import * as ubus from 'ubus';
import { cursor } from 'uci';

// The UCI section name must be a valid uci name (no '-'); the username may differ.
const SECTION = 'orbo_acl_test', USER = 'orbo-acl-test', PASS = 'orbo-acl-test';
const ACL = json(readfile('/usr/share/rpcd/acl.d/orbo.json')).orbo;

let failures = 0;
function check(name, cond) {
	printf('%s %s\n', cond ? 'ok  ' : 'FAIL', name);
	if (!cond) failures++;
}

function sh(cmd) {
	const p = popen(cmd, 'r');
	const out = p.read('all');
	p.close();
	return trim(out);
}

const uci = cursor();
const hash = sh(`uhttpd -m '${PASS}'`);
check('uhttpd -m hashes the test password', match(hash, /^\$[0-9a-z]+\$/) != null);
check('test login written to /etc/config/rpcd',
	uci.set('rpcd', SECTION, 'login') &&
	uci.set('rpcd', SECTION, 'username', USER) &&
	uci.set('rpcd', SECTION, 'password', hash) &&
	uci.set('rpcd', SECTION, 'read', ['orbo', 'unauthenticated']) &&
	uci.set('rpcd', SECTION, 'write', ['orbo']) &&
	uci.commit('rpcd'));
// rpcd reads the login sections on every login attempt: no reload needed.

const conn = ubus.connect();
const login = conn.call('session', 'login', { username: USER, password: PASS, timeout: 60 });
check('login with an orbo-only account', login?.ubus_rpc_session != null);
const sid = login?.ubus_rpc_session;

function access(scope, object, fn) {
	const r = conn.call('session', 'access', { ubus_rpc_session: sid, scope, object, function: fn });
	return r?.access === true;
}

if (sid) {
	for (let mode in ['read', 'write']) {
		for (let obj, fns in ACL[mode]?.ubus ?? {})
			for (let fn in fns)
				check(`allowed: ubus ${obj} ${fn}`, access('ubus', obj, fn));
		for (let cfg in ACL[mode]?.uci ?? [])
			check(`allowed: uci ${cfg} ${mode}`, access('uci', cfg, mode));
	}

	// Outside the ACL: LuCI's and rpcd's own surface, file access, raw UCI writes.
	for (let c in [
		['ubus', 'file', 'read'],
		['ubus', 'file', 'exec'],
		['ubus', 'uci', 'set'],
		['ubus', 'uci', 'commit'],
		['ubus', 'uci', 'apply'],
		['ubus', 'luci', 'setPassword'],
		['ubus', 'rc', 'init'],
		['ubus', 'system', 'sysupgrade'],
		['ubus', 'iwinfo', 'scan'], // wifi scan (#45): only through orbo.wifi (DFS guard, cache)
		['ubus', 'session', 'list'],
		['uci', 'rpcd', 'read'],
		['uci', 'luci', 'write'],
		['uci', 'uhttpd', 'write'],
		['uci', 'dropbear', 'write'],
	])
		check(`denied: ${c[0]} ${c[1]} ${c[2]}`, !access(c[0], c[1], c[2]));

	conn.call('session', 'destroy', { ubus_rpc_session: sid });
}

// reconnect token (#237): the null session (no sign-in) may call orbo.apply reconnect and orbo.wifisync pull, nothing else of ours.
const NULL_SID = '00000000000000000000000000000000';
const anon = (object, fn) => conn.call('session', 'access', { ubus_rpc_session: NULL_SID, scope: 'ubus', object, function: fn })?.access === true;
check('unauthenticated: orbo.apply reconnect', anon('orbo.apply', 'reconnect'));
for (let fn in ['status', 'keep', 'revert', 'reconnectToken', 'apply'])
	check(`unauthenticated denied: orbo.apply ${fn}`, !anon('orbo.apply', fn));

// wi-fi sync (#354): an access point asks without a session; its key is checked by the method.
check('unauthenticated: orbo.wifisync pull', anon('orbo.wifisync', 'pull'));
for (let fn in ['status', 'addPeer', 'removePeer', 'join', 'leave', 'syncNow', 'plan', 'planLook', 'planSend', 'updates', 'updatesStart', 'updatesStop', 'updatesAllow'])
	check(`unauthenticated denied: orbo.wifisync ${fn}`, !anon('orbo.wifisync', fn));

uci.delete('rpcd', SECTION);
uci.commit('rpcd');

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
