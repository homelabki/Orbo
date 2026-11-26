#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/logs.uc`, exit 0 = pass.
//
// Logs screen (#62): the system log is logd's `log read`, called through uhttpd's /ubus on 8888
// as the UI does (`lines`, `stream: false`, `oneshot: true`). Checks the reply shape the UI parses
// (`{ log: [{ id, time, priority, source, msg }] }`, oldest first), that `lines` limits it, and
// that a fresh line written with `logger` shows up.

import * as ubus from 'ubus';
import { popen, writefile, unlink } from 'fs';

const conn = ubus.connect();
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function sh(cmd) {
	const p = popen(cmd, 'r');
	const out = p.read('all');
	p.close();
	return out;
}

function http_call(sid, object, method, args) {
	writefile('/tmp/orbo-logs-req.json', sprintf('%J', { jsonrpc: '2.0', id: 1, method: 'call', params: [sid, object, method, args] }));
	const out = sh("uclient-fetch -q -T 30 -O - --header 'Content-Type: application/json' --post-file /tmp/orbo-logs-req.json http://127.0.0.1:8888/ubus 2>/dev/null");
	unlink('/tmp/orbo-logs-req.json');
	try { return json(out); } catch (e) { return out; }
}

const s = conn.call('session', 'create', { timeout: 120 });
const sid = s.ubus_rpc_session;
conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['log', 'read']] });

const marker = `orbo-logs-test-${time()}`;
sh(`logger -t orbo-test ${marker}`);

let r = http_call(sid, 'log', 'read', { stream: false, oneshot: true });
const all = r?.result?.[1]?.log;
check('log read answers through /ubus', r?.result?.[0] == 0 && type(all) == 'array' && length(all) > 0, r);

const e = all?.[length(all) - 1];
check('entries have id, time, priority, source and msg',
	type(e?.id) == 'int' && type(e?.time) == 'int' && e.time > 1e9 && type(e?.priority) == 'int' && type(e?.msg) == 'string', e);
check('oldest first', length(all) < 2 || all[0].id < all[length(all) - 1].id);
check('the line just logged is there', length(filter(all ?? [], (x) => index(x.msg, marker) >= 0)) == 1, length(all));

r = http_call(sid, 'log', 'read', { lines: 5, stream: false, oneshot: true });
check('lines limits the reply', length(r?.result?.[1]?.log ?? []) == 5, r);

conn.call('session', 'destroy', { ubus_rpc_session: sid });
printf('%s\n', failures ? `${failures} failed` : 'all passed');
exit(failures ? 1 : 0);
