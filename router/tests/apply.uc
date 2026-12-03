#!/usr/bin/ucode
// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Runs on the router (QEMU image, orbo installed): `ucode /path/to/apply.uc`, exit 0 = pass.
// Takes about 90 s: two waits for rollbacks.
//
// Exercises orbo.apply end to end against the real rpcd, netifd and procd:
//   1. stage → diff (labels) → apply → status → revert (changes come back staged) → apply → keep
//   2. the browser goes away: the session is destroyed while confirming, rpcd's timer rolls back
//   3. a health check fails (dnsmasq moved off port 53): rollback before the timer, reason check:dns
//   4. reconnect token (#237): Keep / Revert over /ubus with no session, only with the one-time token
// Sessions are created with `session create` + `session grant` (as the UI would get from the
// orbo ACL group), so no password is needed.

import * as ubus from 'ubus';
import { cursor } from 'uci';
import { popen, readfile, writefile, unlink } from 'fs';

const conn = ubus.connect();
let failures = 0;

function check(name, cond, detail) {
	printf('%s %s%s\n', cond ? 'ok  ' : 'FAIL', name, (!cond && detail != null) ? sprintf(' — %J', detail) : '');
	if (!cond) failures++;
	return cond;
}

function session() {
	const s = conn.call('session', 'create', { timeout: 300 });
	const sid = s.ubus_rpc_session;
	const objects = [];

	for (let c in ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless'])
		push(objects, [c, 'read'], [c, 'write']);

	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'uci', objects });
	conn.call('session', 'grant', { ubus_rpc_session: sid, scope: 'ubus', objects: [['orbo.apply', '*']] });
	return sid;
}

function api(sid, method, args) {
	return conn.call('orbo.apply', method, { ...(args ?? {}), ubus_rpc_session: sid });
}

function committed(config, section, option) {
	return cursor().get(config, section, option);
}

function first_section(config, type_) {
	let name = null;

	cursor().foreach(config, type_, (s) => { name ??= s['.name']; });
	return name;
}

function wait_until(what, fn, seconds) {
	for (let i = 0; i < seconds; i++) {
		const v = fn();

		if (v)
			return v;

		sleep(1000);
	}

	return check(`${what} within ${seconds} s`, false);
}

const sys = first_section('system', 'system');
const before = committed('system', sys, 'description');
const set_desc = (v) => [{ op: 'set', config: 'system', section: sys, values: { description: v } }];

/* 1. happy path ─────────────────────────────────────────────────────── */

let A = session();

check('idle', api(A, 'status')?.state == 'idle');
check('invalid change set is refused', api(A, 'stage', { ops: [{ op: 'set', config: 'rpcd', section: 'x', values: { a: '1' } }] }) == null);

// Through uhttpd's /ubus on 8888, as the browser sees it: the plugin's error body must arrive
// next to the non-zero status ([2, { error: { kind, message, fields } }]).
function http_call(sid, object, method, args) {
	const body = sprintf('%J', { jsonrpc: '2.0', id: 1, method: 'call', params: [sid, object, method, args] });
	writefile('/tmp/orbo-test-req.json', body);
	const p = popen("uclient-fetch -q -O - --header 'Content-Type: application/json' --post-file /tmp/orbo-test-req.json http://127.0.0.1:8888/ubus 2>/dev/null", 'r');
	const out = p.read('all');
	p.close();
	unlink('/tmp/orbo-test-req.json');
	try { return json(out); } catch (e) { return out; }
}

let h = http_call(A, 'orbo.apply', 'stage', { ops: [{ op: 'set', config: 'rpcd', section: 'x', values: { a: '1' } }] });
check('over /ubus: invalid → [2, error body]',
	h?.result?.[0] == 2 && h?.result?.[1]?.error?.kind == 'invalid' && h?.result?.[1]?.error?.fields?.['ops.0.config'] == 'not-allowed', h);
h = http_call(A, 'orbo.apply', 'status', {});
check('over /ubus: status answers through a deferred reply', h?.result?.[0] == 0 && h?.result?.[1]?.state == 'idle', h);
check('nothing staged after a refusal', api(A, 'status')?.changes == 0);

let s = api(A, 'stage', { ops: set_desc('orbo-test'), label: 'Router description' });
check('staged', s?.state == 'staged' && s?.changes == 1, s);

const diff = api(A, 'diff');
check('diff carries the label', diff?.changes?.[0]?.label == 'Router description', diff);

s = api(A, 'apply', { timeout: 30 });
check('confirming', s?.state == 'confirming' && s?.seconds_left > 25, s);
check('change is live while confirming', committed('system', sys, 'description') == 'orbo-test');

s = wait_until('checks ok', () => {
	const st = api(A, 'status');
	return length(filter(st?.checks ?? [], (c) => c.status == 'pending')) == 0 ? st : null;
}, 25);
check('no required check failed', s && !length(filter(s.checks, (c) => c.status == 'fail')), s);
for (let id in ['wan', 'lan', 'ui', 'dns'])
	check(`check ${id} is ok in the VM`, length(filter(s?.checks ?? [], (c) => c.id == id && c.status == 'ok')) == 1, s?.checks);

s = api(A, 'revert');
check('revert: staged again', s?.state == 'staged' && s?.last?.outcome == 'reverted', s);
check('revert: config restored', committed('system', sys, 'description') == before);

api(A, 'apply', { timeout: 30 });
s = api(A, 'keep');
check('keep', s?.state == 'idle' && s?.last?.outcome == 'kept', s);
check('kept value persists', committed('system', sys, 'description') == 'orbo-test');

api(A, 'stage', { ops: before == null
	? [{ op: 'delete', config: 'system', section: sys, options: ['description'] }]
	: set_desc(before) });
api(A, 'apply', { timeout: 30 });
api(A, 'keep');

/* 2. browser gone: rpcd's timer rolls back ──────────────────────────── */

api(A, 'stage', { ops: set_desc('orbo-timeout') });
s = api(A, 'apply', { timeout: 30 });
check('confirming (timer test)', s?.state == 'confirming', s);
conn.call('session', 'destroy', { ubus_rpc_session: A });

wait_until('rpcd rolled back', () => committed('system', sys, 'description') != 'orbo-timeout', 40);

const B = session();
s = api(B, 'status');
check('another session reads rolled-back / timeout', s?.last?.outcome == 'rolled-back' && s?.last?.reason == 'timeout', s);

/* 3. health check failure reverts before the timer ──────────────────── */

const dnsmasq = first_section('dhcp', 'dnsmasq');

api(B, 'stage', { ops: [{ op: 'set', config: 'dhcp', section: dnsmasq, values: { port: '5353' } }], label: 'Break DNS' });
s = api(B, 'apply', { timeout: 120 });
check('confirming (check test)', s?.state == 'confirming', s);

s = wait_until('check:dns rollback', () => {
	const st = api(B, 'status');
	return st?.last?.reason == 'check:dns' ? st : null;
}, 60);
check('rolled back by the dns check', s?.last?.outcome == 'rolled-back', s);
check('dnsmasq port restored', committed('dhcp', dnsmasq, 'port') != '5353');
check('rolled-back change is staged again', s?.state == 'staged', s);

api(B, 'discard');
check('discarded', api(B, 'status')?.state == 'idle');

/* 4. reconnect token (#237) ─────────────────────────────────────────── */

const NULL_SID = '00000000000000000000000000000000';
const anon = (method, args) => http_call(NULL_SID, 'orbo.apply', method, args ?? {});

h = anon('status');
check('over /ubus, no session: status is denied (only reconnect is open)', h?.error?.code == -32002, h);
h = anon('keep');
check('over /ubus, no session: keep is denied', h?.error?.code == -32002, h);

api(B, 'stage', { ops: set_desc('orbo-reconnect'), label: 'Router description' });
api(B, 'apply', { timeout: 60 });
const C = session();
check('another session gets no token', api(C, 'reconnectToken') == null);
conn.call('session', 'destroy', { ubus_rpc_session: C });

let tk = api(B, 'reconnectToken');
check('token issued to the applying session', match(tk?.token, /^[0-9a-f]{32}$/) && tk?.expires_in > 50, tk);
check('the state file holds only its hash', index(readfile('/var/run/orbo/apply.json') ?? '', tk?.token ?? '-') < 0);

h = anon('reconnect', { token: 'ffffffffffffffffffffffffffffffff', action: 'keep' });
check('over /ubus, no session: a wrong token is refused', h?.result?.[0] == 6 && h?.result?.[1]?.error?.fields?.token == 'invalid', h);
h = anon('reconnect', { token: tk?.token, action: 'keep' });
check('over /ubus, no session: the token keeps the change set', h?.result?.[0] == 0 && h?.result?.[1]?.last?.outcome == 'kept', h);
check('kept by token: committed', committed('system', sys, 'description') == 'orbo-reconnect');
h = anon('reconnect', { token: tk?.token, action: 'keep' });
check('single use', h?.result?.[0] == 6, h);

api(B, 'stage', { ops: set_desc('orbo-reconnect-2') });
api(B, 'apply', { timeout: 60 });
check('an earlier token does not work for a new change set', anon('reconnect', { token: tk?.token, action: 'keep' })?.result?.[0] == 6);
tk = api(B, 'reconnectToken');
h = anon('reconnect', { token: tk?.token, action: 'revert' });
check('over /ubus, no session: the token reverts', h?.result?.[0] == 0 && h?.result?.[1]?.last?.outcome == 'reverted', h);
check('reverted by token: back as before', committed('system', sys, 'description') == 'orbo-reconnect');

api(B, 'discard');
api(B, 'stage', { ops: before == null
	? [{ op: 'delete', config: 'system', section: sys, options: ['description'] }]
	: set_desc(before) });
api(B, 'apply', { timeout: 30 });
api(B, 'keep');
check('description restored', committed('system', sys, 'description') == before);
conn.call('session', 'destroy', { ubus_rpc_session: B });

printf('%s\n', failures ? `${failures} failure(s)` : 'all passed');
exit(failures ? 1 : 0);
