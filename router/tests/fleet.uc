#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/fleet.uc`, exit 0 = pass.
//
// fleet (#79): orbo.fleet list/add/rename/remove through ubus (stored in /etc/orbo/fleet.json), and
// "Let another Orbo router show this one" as the UI does it: orbo.main.fleet_cors staged through safe
// apply and kept, which /etc/init.d/orbo-https copies to uhttpd.orbo.ubus_cors. With it on, Orbo's
// /ubus answers a cross-origin preflight with Access-Control-Allow-Origin; with it off it does not.
// uhttpd.main is never touched.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, unlink } from 'fs';

const conn = ubus.connect();
const FILE = '/etc/orbo/fleet.json';
const ORIGIN = 'http://192.168.1.99:8888';
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

// Over the local ubus socket an error status comes without the plugin's body (rpcd drops it), so
// these checks look at the status only; the error bodies are covered by the host unit tests.
function call(obj, method, args) {
	const r = conn.call(obj, method, args ?? {});
	return [conn.error(true) ?? 0, r];
}

function sh(cmd) {
	const p = popen(cmd, 'r');
	const out = p.read('all');
	p.close();
	return out;
}

/* ── the list ────────────────────────────────────────────────────────── */

const saved = readfile(FILE);
unlink(FILE);

let res = call('orbo.fleet', 'list');
check('list without a file', res[0] == 0 && length(res[1]?.routers) == 0, res);

res = call('orbo.fleet', 'add', { address: '192.168.1.2', name: 'Garage' });
check('add Garage', res[0] == 0 && res[1]?.id == 'r1' && res[1]?.address == '192.168.1.2', res);
const garage = res[1]?.id;

res = call('orbo.fleet', 'add', { address: '[FD00::20]:8889' });
check('add an IPv6 address with a port', res[0] == 0 && res[1]?.address == '[fd00::20]:8889', res);
const cabin = res[1]?.id;

res = call('orbo.fleet', 'add', { address: '192.168.1.2' });
check('a duplicate is refused', res[0] == 2, res);

res = call('orbo.fleet', 'add', { address: 'http://x' });
check('a URL is refused', res[0] == 2, res);

res = call('orbo.fleet', 'rename', { id: cabin, name: 'Cabin' });
check('rename', res[0] == 0 && res[1]?.name == 'Cabin', res);

res = call('orbo.fleet', 'list');
check('list shows both', res[0] == 0 && join(',', map(res[1]?.routers ?? [], (r) => r.name)) == 'Garage,Cabin', res);
check('stored with mode 0600', trim(sh(`ls -l ${FILE} | cut -c1-10`)) == '-rw-------');

res = call('orbo.fleet', 'remove', { id: garage });
check('remove', res[0] == 0 && res[1]?.id == garage, res);
res = call('orbo.fleet', 'remove', { id: garage });
check('remove an unknown id', res[0] == 4, res);
call('orbo.fleet', 'remove', { id: cabin });
check('empty again', length(call('orbo.fleet', 'list')[1]?.routers ?? [1]) == 0);

if (saved != null)
	writefile(FILE, saved);
else
	unlink(FILE);

/* ── cross-origin access through safe apply ──────────────────────────── */

const s = conn.call('session', 'create', { timeout: 300 });
const sid = s.ubus_rpc_session;
const main_before = sprintf('%J', cursor().get_all('uhttpd', 'main'));
conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects: [['orbo', 'read'], ['orbo', 'write']] });

function set_cors(v) {
	let r = call('orbo.apply', 'stage', { ubus_rpc_session: sid, label: 'Routers', ops: [
		{ op: 'set', config: 'orbo', section: 'main', values: { fleet_cors: v } },
	] });
	check(`fleet_cors=${v} staged`, r[0] == 0 && r[1]?.state == 'staged', r);
	r = call('orbo.apply', 'apply', { ubus_rpc_session: sid, timeout: 60 });
	check('confirming', r[1]?.state == 'confirming', r);
	for (let i = 0; i < 40; i++) {
		const x = call('orbo.apply', 'status', { ubus_rpc_session: sid })[1];
		if (x?.state != 'confirming' || !length(filter(x?.checks ?? [], (c) => c.status == 'pending')))
			break;
		sh('sleep 1');
	}
	r = call('orbo.apply', 'keep', { ubus_rpc_session: sid });
	check('kept', r[1]?.last?.outcome == 'kept', r);
	let got = null;
	for (let i = 0; i < 20; i++) {
		got = cursor().get('uhttpd', 'orbo', 'ubus_cors');
		if (got == v)
			break;
		sh('sleep 1');
	}
	// uhttpd restarts after the change.
	sh('sleep 2');
	return got;
}

/** The preflight a browser sends before calling /ubus from another origin; the response head. */
function preflight() {
	let socket = null;

	try {
		socket = require('socket');
	}
	catch (e) {
		return null;
	}

	for (let i = 0; i < 10; i++) {
		const c = socket.connect('127.0.0.1', '8888');

		if (!c) {
			sh('sleep 1');
			continue;
		}

		c.send('OPTIONS /ubus HTTP/1.1\r\nHost: 127.0.0.1:8888\r\n' +
			`Origin: ${ORIGIN}\r\nAccess-Control-Request-Method: POST\r\n` +
			'Access-Control-Request-Headers: content-type\r\nConnection: close\r\n\r\n');

		let out = '';

		for (let chunk = c.recv(4096); chunk != null && length(chunk); chunk = c.recv(4096))
			out += chunk;

		c.close();
		return split(out, '\r\n\r\n')[0];
	}

	return null;
}

const allows = (head) => index(lc(head ?? ''), lc(`access-control-allow-origin: ${ORIGIN}`)) >= 0;

let head = preflight();
check('off: no CORS header', head != null && !allows(head), head);

check('on reaches uhttpd.orbo.ubus_cors', set_cors('1') == '1');
head = preflight();
check('on: the preflight allows the other origin', allows(head), head);

check('off again', set_cors('0') == '0');
head = preflight();
check('off: no CORS header again', head != null && !allows(head), head);

check('uhttpd.main untouched', sprintf('%J', cursor().get_all('uhttpd', 'main')) == main_before);
conn.call('session', 'destroy', { ubus_rpc_session: sid });

printf('%s\n', failures ? `${failures} failed` : 'all passed');
exit(failures ? 1 : 0);
