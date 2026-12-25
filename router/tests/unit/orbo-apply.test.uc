// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives router/ucode/orbo-apply.uc against the fake rpcd (stubs/fakerpcd.uc): every method,
// the async `uci` call chains, state file, health-check rollback and rpcd's own timer.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as R from 'orbo.reconnect';	// reconnect token (#237)

// What rpcd's ucode host puts in the script scope.
for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

// Router clocks are under test control.
global.clock = (monotonic) => [global.FAKE.now, 0];
global.time = () => global.FAKE.wall;

const STATE = '/var/run/orbo/apply.json';
const A = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', B = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

const DUMP = {
	interface: [
		{ interface: 'lan', up: true, 'ipv4-address': [{ address: '192.168.1.1', mask: 24 }], route: [] },
		{ interface: 'wan', up: true, 'ipv4-address': [{ address: '203.0.113.7', mask: 24 }],
			route: [{ target: '0.0.0.0', mask: 0, nexthop: '203.0.113.1' }] },
	],
};

function router() {
	const F = make();

	F.committed = {
		network: { lan: {}, wan: {} },
		wireless: { radio0: {}, radio1: {}, default_radio0: {} },
		dhcp: { lan: {} },
	};
	F.uciconf = { uhttpd: { orbo: { '.type': 'uhttpd', listen_http: ['0.0.0.0:8888', '[::]:8888'], listen_https: ['0.0.0.0:8889'] } } };
	F.dump = DUMP;
	F.services = {
		uhttpd: { instance2: { running: true, command: ['/usr/sbin/uhttpd', '-f', '-h', '/www/orbo', '-p', '0.0.0.0:8888'] } },
		dnsmasq: { cfg01411c: { running: true } },
	};
	F.files['/proc/net/tcp'] = '  sl  local_address rem_address   st\n   0: 00000000:22B8 00000000:0000 0A 0\n';
	F.files['/proc/net/udp'] = '  sl  local_address rem_address   st\n   0: 00000000:0035 00000000:0000 07 0\n';

	return F;
}

global.FAKE = router();

const plugin = loadfile(sourcepath(0, true) + '/../../ucode/orbo-apply.uc')();
const api = plugin['orbo.apply'];

/** Calls a method like rpcd would; runs the fake event loop; returns { code, data }. */
function call(method, args, sid) {
	const replies = [];
	const req = {
		args: { ...(args ?? {}) },
		reply: (data, code) => {
			if (length(replies))
				die('Reply has already been sent');

			push(replies, { code: code ?? 0, data });
		},
		defer: () => 'deferred',
	};

	if (sid)
		req.args.ubus_rpc_session = sid;

	const ret = api[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	global.FAKE.flush();

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

function reset() {
	global.FAKE = router();
}

function state() {
	return json(global.FAKE.files[STATE] ?? 'null');
}

const WIFI = [
	{ op: 'set', config: 'wireless', section: 'radio1', values: { channel: '44' } },
	{ op: 'set', config: 'wireless', section: 'default_radio0', values: { disabled: '0' } },
];

test('signature: methods and argument types', () => {
	eq(sort(keys(api)), ['apply', 'diff', 'discard', 'keep', 'reconnect', 'reconnectToken', 'revert', 'stage', 'status']);
	eq(api.reconnect.args, { token: '', action: '' });
	eq(api.stage.args, { ops: [], label: '' });
	eq(api.apply.args, { timeout: 60, routine: false });
});

test('idle status, with and without a session', () => {
	reset();
	eq(call('status', {}, A), { code: 0, data: { state: 'idle', changes: 0, checks: [] } });
	eq(call('status'), { code: 0, data: { state: 'idle', changes: 0, checks: [] } });
});

test('writes need a session', () => {
	reset();
	const r = call('stage', { ops: WIFI });

	eq(r.code, 2);
	eq(r.data.error.kind, 'invalid');
	eq(r.data.error.fields, { ubus_rpc_session: 'required' });
});

test('stage: shape errors stage nothing', () => {
	reset();
	const r = call('stage', { ops: [WIFI[0], { op: 'set', config: 'rpcd', section: 'x', values: { a: '1' } }] }, A);

	eq(r.code, 2);
	eq(r.data.error, { kind: 'invalid', message: 'invalid change set', fields: { 'ops.1.config': 'not-allowed' } });
	eq(global.FAKE.delta, {});
	eq(length(global.FAKE.log), 0, 'no ubus call at all');
});

test('stage: missing sections stage nothing', () => {
	reset();
	const r = call('stage', { ops: [WIFI[0], { op: 'set', config: 'wireless', section: 'nope', values: { a: '1' } }] }, A);

	eq(r.code, 2);
	eq(r.data.error.fields, { 'ops.1.section': 'not-found' });
	eq(global.FAKE.delta, {});
});

test('stage: unknown config is reported on the first op that uses it', () => {
	reset();
	const r = call('stage', { ops: [WIFI[0], { op: 'set', config: 'system', section: 'x', values: { a: '1' } }] }, A);

	eq(r.data.error.fields, { 'ops.1.config': 'not-found' });
	eq(global.FAKE.delta, {});
});

test('stage: a change set lands in the caller session with its label', () => {
	reset();
	eq(call('stage', { ops: WIFI, label: 'Wi-Fi channel' }, A), { code: 0, data: { state: 'staged', changes: 2, checks: [] } });
	eq(global.FAKE.delta[A].wireless, [['set', 'radio1', 'channel', '44'], ['set', 'default_radio0', 'disabled', '0']]);
	eq(call('status', {}, B).data.state, 'idle', 'other sessions do not see it');

	eq(call('stage', { ops: [{ op: 'add', config: 'network', type: 'interface', name: 'guest', values: { proto: 'static' } }] }, A).data.changes, 4);

	eq(call('diff', {}, A), { code: 0, data: { changes: [
		{ config: 'network', op: 'set', section: 'guest', value: 'interface' },	// rpcd: a named add is a section set
		{ config: 'network', op: 'set', section: 'guest', option: 'proto', value: 'static' },
		{ config: 'wireless', op: 'set', section: 'radio1', option: 'channel', value: '44', label: 'Wi-Fi channel' },
		{ config: 'wireless', op: 'set', section: 'default_radio0', option: 'disabled', value: '0', label: 'Wi-Fi channel' },
	] } });
	eq(global.FAKE.perms[`${STATE}.tmp`], 0600, 'state file is written root-only, then renamed');
});

test('stage: anonymous add gets its label under the section rpcd created', () => {
	reset();
	call('stage', { ops: [{ op: 'add', config: 'dhcp', type: 'host', values: { name: 'tv' } }], label: 'Reserve address' }, A);
	eq(state().labels[A], { 'dhcp.cfg000001': 'Reserve address' });
});

test('stage: a later op may target a section added earlier in the same set', () => {
	reset();
	const r = call('stage', { ops: [
		{ op: 'add', config: 'network', type: 'interface', name: 'guest' },
		{ op: 'set', config: 'network', section: 'guest', values: { proto: 'static' } },
	] }, A);

	eq(r.code, 0);
	eq(r.data.changes, 2);
});

test('stage: an op rpcd rejects undoes the configs this call touched first', () => {
	reset();
	call('stage', { ops: [WIFI[0]] }, A);
	global.FAKE.inject.order = 9;

	const r = call('stage', { ops: [
		{ op: 'set', config: 'network', section: 'lan', values: { ipaddr: '192.168.2.1' } },
		{ op: 'order', config: 'network', sections: ['wan', 'lan'] },
	] }, A);

	eq(r.code, 2);
	eq(r.data.error.fields, { 'ops.1': 'rejected' });
	eq(global.FAKE.delta[A].network, null, 'network reverted');
	eq(length(global.FAKE.delta[A].wireless), 1, 'earlier staged config kept');
});

/* ── idempotent staging (#245) ─────────────────────────────────────── */

function adblock() {
	reset();
	global.FAKE.committed.orbo = { dns: { '.type': 'dns', filtering: '0' } };
	global.FAKE.committed.dhcp = { cfg00cd3a: { '.type': 'dnsmasq', server: ['1.1.1.1'] } };
}

function filtering(on) {
	return call('stage', { label: 'Ad blocking', ops: [
		{ op: 'set', config: 'orbo', section: 'dns', values: { filtering: on ? '1' : '0' } },
		on
			? { op: 'set', config: 'dhcp', section: 'cfg00cd3a', values: { serversfile: '/tmp/orbo/adblock.servers' } }
			: { op: 'delete', config: 'dhcp', section: 'cfg00cd3a', options: ['serversfile'] },
	] }, A);
}

test('stage #245: on → off → on leaves one change per option', () => {
	adblock();
	eq(filtering(true).data.changes, 2);
	eq(filtering(false).data, { state: 'idle', changes: 0, checks: [] }, 'back to the committed values: nothing pending');
	eq(global.FAKE.delta[A], {});
	eq(state().labels[A], null, 'labels of what no longer changes are forgotten');

	filtering(true);
	filtering(false);
	eq(filtering(true).data.changes, 2);
	eq(global.FAKE.delta[A].orbo, [['set', 'dns', 'filtering', '1']]);
	eq(global.FAKE.delta[A].dhcp, [['set', 'cfg00cd3a', 'serversfile', '/tmp/orbo/adblock.servers']]);
	eq(call('diff', {}, A).data.changes, [
		{ config: 'dhcp', op: 'set', section: 'cfg00cd3a', option: 'serversfile', value: '/tmp/orbo/adblock.servers', label: 'Ad blocking' },
		{ config: 'orbo', op: 'set', section: 'dns', option: 'filtering', value: '1', label: 'Ad blocking' },
	]);
});

test('stage #245: a new value replaces the pending one; other options stay', () => {
	reset();
	call('stage', { ops: [{ op: 'set', config: 'wireless', section: 'radio1', values: { channel: '36', txpower: '20' } }] }, A);
	call('stage', { ops: [{ op: 'set', config: 'wireless', section: 'radio1', values: { channel: '44' } }] }, A);
	eq(global.FAKE.delta[A].wireless, [['set', 'radio1', 'channel', '44'], ['set', 'radio1', 'txpower', '20']]);
	eq(call('status', {}, A).data.changes, 2);
});

test('stage #245: list options', () => {
	adblock();
	const dns = (v) => call('stage', { ops: [{ op: 'set', config: 'dhcp', section: 'cfg00cd3a', values: { server: v } }] }, A);

	eq(dns(['9.9.9.9', '1.1.1.1']).data.changes, 1);
	eq(dns(['1.1.1.1', '9.9.9.9']).data.changes, 1);
	eq(global.FAKE.delta[A].dhcp, [['set', 'cfg00cd3a', 'server', ['1.1.1.1', '9.9.9.9']]]);
	eq(dns(['1.1.1.1']).data.changes, 0, 'the committed list again');
});

test('stage #245: delete then re-add an option', () => {
	adblock();
	call('stage', { ops: [{ op: 'delete', config: 'orbo', section: 'dns', options: ['filtering'] }] }, A);
	eq(global.FAKE.delta[A].orbo, [['remove', 'dns', 'filtering']]);
	eq(call('stage', { ops: [{ op: 'set', config: 'orbo', section: 'dns', values: { filtering: '0' } }] }, A).data.changes, 0);
	eq(call('stage', { ops: [{ op: 'delete', config: 'orbo', section: 'dns', options: ['filtering', 'nope'] }] }, A).data.changes, 1,
		'deleting an option that is not there stages nothing for it');
	eq(global.FAKE.delta[A].orbo, [['remove', 'dns', 'filtering']]);
});

test('stage #245: last write of an option wins within one call', () => {
	adblock();
	eq(call('stage', { ops: [
		{ op: 'delete', config: 'orbo', section: 'dns', options: ['filtering'] },
		{ op: 'set', config: 'orbo', section: 'dns', values: { filtering: '0' } },
	] }, A).data.changes, 0);
});

test('stage #245: adding then removing a section cancels out', () => {
	reset();
	call('stage', { ops: [WIFI[0]] }, A);
	call('stage', { label: 'Reserve address', ops: [{ op: 'add', config: 'dhcp', type: 'host', values: { name: 'tv', ip: '192.168.1.50' } }] }, A);
	eq(state().labels[A]['dhcp.cfg000001'], 'Reserve address');

	// Replayed: rpcd gives the anonymous section a new name, its label follows.
	call('stage', { ops: [{ op: 'set', config: 'dhcp', section: 'cfg000001', values: { ip: '192.168.1.51' } }] }, A);
	eq(global.FAKE.delta[A].dhcp, [['add', 'cfg000002', 'host'], ['set', 'cfg000002', 'name', 'tv'], ['set', 'cfg000002', 'ip', '192.168.1.51']]);
	eq(state().labels[A]['dhcp.cfg000002'], 'Reserve address');
	eq(state().labels[A]['dhcp.cfg000001'], null);
	eq(call('status', {}, A).data.changes, 4);

	eq(call('stage', { ops: [{ op: 'delete', config: 'dhcp', section: 'cfg000002' }] }, A).data.changes, 1);
	eq(global.FAKE.delta[A].dhcp, null);
	eq(state().labels[A], null);

	// A committed section: its pending edits go, one delete stays.
	call('stage', { ops: [{ op: 'set', config: 'network', section: 'wan', values: { proto: 'pppoe' } }] }, A);
	call('stage', { ops: [{ op: 'delete', config: 'network', section: 'wan' }] }, A);
	eq(global.FAKE.delta[A].network, [['remove', 'wan']]);
});

test('stage #245: a named section added in the session keeps its name', () => {
	reset();
	call('stage', { ops: [{ op: 'add', config: 'network', type: 'interface', name: 'guest', values: { proto: 'static' } }] }, A);
	call('stage', { ops: [{ op: 'set', config: 'network', section: 'guest', values: { proto: 'dhcp' } }] }, A);
	eq(global.FAKE.delta[A].network, [['set', 'guest', 'interface'], ['set', 'guest', 'proto', 'dhcp']]);
	call('stage', { ops: [{ op: 'delete', config: 'network', section: 'guest' }] }, A);
	eq(global.FAKE.delta[A].network, null);
});

test('stage #245: the plugin never looks for rpcd\'s delta files (random savedir, not the session id)', () => {
	reset();
	call('stage', { ops: [WIFI[0]] }, A);
	call('stage', { ops: [{ ...WIFI[0], values: { channel: '36' } }] }, A);
	eq(global.FAKE.delta[A].wireless, [['set', 'radio1', 'channel', '36']]);
	eq(global.FAKE.files[`/var/run/rpcd/uci-${A}/wireless`], null);
	ok(global.FAKE.files[`${global.FAKE.savedirs[A]}/wireless`] != null, 'rpcd keeps it elsewhere');
});

test('stage #245: an order that changes nothing is not staged, a new one replaces the old', () => {
	reset();
	eq(call('stage', { ops: [{ op: 'order', config: 'network', sections: ['lan', 'wan'] }] }, A).data.changes, 0);
	call('stage', { ops: [{ op: 'order', config: 'network', sections: ['wan', 'lan'] }] }, A);
	call('stage', { ops: [{ op: 'order', config: 'network', sections: ['wan', 'lan'] }] }, A);
	eq(global.FAKE.delta[A].network, [['order', 'wan', 0], ['order', 'lan', 1]]);
});

test('stage #245: a rejected op puts the pending delta back as it was', () => {
	adblock();
	filtering(true);
	call('stage', { ops: [{ op: 'set', config: 'dhcp', section: 'cfg00cd3a', values: { domain: 'home' } }] }, A);

	const before = json(sprintf('%J', global.FAKE.delta[A]));

	// orbo.dns.filtering back to 0 needs no call; the dhcp set (op 1) is refused.
	global.FAKE.inject.set = 9;
	eq(call('stage', { ops: [
		{ op: 'set', config: 'orbo', section: 'dns', values: { filtering: '0' } },
		{ op: 'set', config: 'dhcp', section: 'cfg00cd3a', values: { serversfile: '/tmp/other' } },
	] }, A).data.error.fields, { 'ops.1': 'rejected' });
	eq(global.FAKE.delta[A], before, 'filtering=1 is pending again');
});

test('stage #245: a refused replay restores anonymous sections, labels included', () => {
	reset();
	call('stage', { label: 'Reserve address', ops: [{ op: 'add', config: 'dhcp', type: 'host', values: { name: 'tv' } }] }, A);
	global.FAKE.inject.set = 9;
	eq(call('stage', { ops: [{ op: 'set', config: 'dhcp', section: 'lan', values: { start: '100' } }] }, A).data.error.fields, { 'ops.0': 'rejected' });
	eq(global.FAKE.delta[A].dhcp, [['add', 'cfg000003', 'host'], ['set', 'cfg000003', 'name', 'tv']]);
	eq(state().labels[A], { 'dhcp.cfg000003': 'Reserve address' });
	eq(call('status', {}, A).data.state, 'staged', 'not busy any more');
});

test('apply: validation', () => {
	reset();
	eq(call('apply', { timeout: 10 }, A).data.error.fields, { timeout: 'out-of-range' });
	eq(call('apply', { timeout: 301 }, A).code, 2);
	eq(call('apply', {}, A).data.error, { kind: 'invalid', message: 'nothing staged', fields: { changes: 'none' } });
});

test('apply: a copy of the config first, not for a routine change (#360)', () => {
	const was = global.system;

	for (let routine in [false, true]) {
		const cmds = [];

		reset();
		global.FAKE.files['/usr/libexec/orbo-backup'] = '';
		global.system = (cmd) => { push(cmds, cmd); return 0; };
		call('stage', { ops: WIFI, label: 'Wi-Fi channel' }, A);
		eq(call('apply', { routine }, A).data.state, 'confirming');
		eq(length(cmds), routine ? 0 : 1);
	}

	global.system = was;
});

test('apply → confirming → keep', () => {
	reset();
	call('stage', { ops: WIFI, label: 'Wi-Fi channel' }, A);

	const r = call('apply', {}, A);

	eq(r.code, 0);
	eq(r.data, { state: 'confirming', changes: 2, timeout: 60, seconds_left: 60, checks: [
		{ id: 'wan', status: 'pending' }, { id: 'lan', status: 'pending' }, { id: 'ui', status: 'pending' }, { id: 'dns', status: 'pending' },
	] });
	eq(global.FAKE.apply_sid, A, 'rpcd holds the apply for the caller');
	eq(global.FAKE.timeout, 60);

	global.FAKE.now += 18;
	const s = call('status', {}, A).data;

	eq(s.seconds_left, 42);
	eq(map(s.checks, (c) => c.status), ['ok', 'ok', 'ok', 'ok']);
	eq(call('status', {}, B).data.state, 'confirming', 'a second tab or session sees it');

	eq(call('stage', { ops: WIFI }, A).data.error, { kind: 'conflict', message: 'a change set is waiting for confirmation' });
	eq(call('stage', { ops: WIFI }, A).code, 9);
	eq(call('discard', {}, A).data.error.kind, 'conflict');
	eq(call('apply', {}, A).data.error.kind, 'conflict');
	eq(call('keep', {}, B).data.error, { kind: 'conflict', message: 'the change set belongs to another session' });

	global.FAKE.wall = 1795350018;
	eq(call('keep', {}, A), { code: 0, data: { state: 'idle', changes: 0, checks: [], last: { outcome: 'kept', at: 1795350018, changes: 2, labels: ['Wi-Fi channel'] } } });
	eq(global.FAKE.apply_sid, null);
	eq(state().labels, {}, 'labels of kept changes are dropped');
	eq(call('keep', {}, A).data.error, { kind: 'conflict', message: 'nothing is waiting for confirmation' });
});

test('revert: the change set comes back as staged', () => {
	reset();
	call('stage', { ops: WIFI, label: 'Wi-Fi channel' }, A);
	call('apply', { timeout: 30 }, A);
	global.FAKE.now += 5;

	eq(call('revert', {}, A).data, { state: 'staged', changes: 2, checks: [], last: { outcome: 'reverted', at: 1795350000, changes: 2, labels: ['Wi-Fi channel'] } });
	eq(call('diff', {}, A).data.changes[0].label, 'Wi-Fi channel');
	eq(call('discard', {}, A).data, { state: 'idle', changes: 0, checks: [], last: { outcome: 'reverted', at: 1795350000, changes: 2, labels: ['Wi-Fi channel'] } });
	eq(global.FAKE.delta[A], {});
});

test('a required check failing rolls back before the timer ends', () => {
	reset();
	call('stage', { ops: WIFI }, A);
	call('apply', {}, A);

	global.FAKE.dump = { interface: [DUMP.interface[0], { interface: 'wan', up: false, route: [] }] };
	global.FAKE.now += 10;

	const pending = call('status', {}, A).data;

	eq(pending.state, 'confirming');
	eq(pending.checks[0], { id: 'wan', status: 'pending', detail: 'down' });
	ok(global.FAKE.apply_sid, 'not yet');

	global.FAKE.now += 20;
	const r = call('status', {}, B).data;

	eq(global.FAKE.apply_sid, null, 'rolled back with the owner session even when another session polls');
	eq(r.last, { outcome: 'rolled-back', at: 1795350000, changes: 2, reason: 'check:wan' });
	eq(call('status', {}, A).data.state, 'staged', 'rpcd restored the delta');
	eq(state().checks, null, 'confirming data cleared');
});

test('a check that was failing before apply never rolls back', () => {
	reset();
	global.FAKE.dump = { interface: [DUMP.interface[0], { interface: 'wan', up: false, route: [] }] };
	call('stage', { ops: WIFI }, A);
	call('apply', {}, A);
	global.FAKE.now += 50;

	const s = call('status', {}, A).data;

	eq(s.state, 'confirming');
	eq(s.checks[0], { id: 'wan', status: 'skipped', detail: 'down-before' });
	ok(global.FAKE.apply_sid);
});

test("rpcd's own timer: status reports rolled-back / timeout", () => {
	reset();
	call('stage', { ops: WIFI }, A);
	call('apply', {}, A);
	global.FAKE.now += 61;
	global.FAKE.expire();

	const s = call('status', {}, A).data;

	eq(s.state, 'staged');
	eq(s.last, { outcome: 'rolled-back', at: 1795350000, changes: 2, reason: 'timeout' });
	eq(state().state, 'idle');
});

test('keep after the timer fired is a conflict and records the rollback', () => {
	reset();
	call('stage', { ops: WIFI }, A);
	call('apply', {}, A);
	global.FAKE.now += 60;
	global.FAKE.expire();

	eq(call('keep', {}, A).data.error, { kind: 'conflict', message: 'the change set was already rolled back' });
	eq(state().last.reason, 'timeout');
});

test('another apply pending in rpcd (LuCI) blocks apply', () => {
	reset();
	global.FAKE.apply_sid = 'luci-session';
	call('stage', { ops: WIFI }, A);

	eq(call('apply', {}, A).data.error, { kind: 'conflict', message: 'another change set is waiting for confirmation' });
	eq(length(global.FAKE.delta[A].wireless), 2, 'still staged');
});

test('a failing rpcd call becomes a structured error, never an exception', () => {
	reset();
	call('stage', { ops: WIFI }, A);
	global.FAKE.inject.changes = 6;

	eq(call('diff', {}, A), { code: 6, data: { error: { kind: 'permission-denied', message: 'uci changes failed (ubus status 6)' } } });

	global.FAKE.inject.apply = 6;
	eq(call('apply', {}, A).data.error.kind, 'permission-denied');
	eq(call('status', {}, A).data.state, 'staged', 'engine not left busy');
});

test('a corrupt state file reads as idle', () => {
	reset();
	global.FAKE.files[STATE] = '{ not json';
	eq(call('status', {}, A).data.state, 'idle');
});

/* ── reconnect token (#237) ──────────────────────────────────────────── */

const NULL_SID = '00000000000000000000000000000000';
const RANDOM = 'ABCDEFGHIJKLMNOP';
const TOKEN = '4142434445464748494a4b4c4d4e4f50';

test('sha256 matches the standard vectors', () => {
	eq(R.sha256(''), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
	eq(R.sha256('abc'), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
	eq(R.sha256('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'),
		'248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1');
});

/** Stage and apply WIFI as A (timeout 60); the fake /dev/urandom gives RANDOM. */
function pending() {
	reset();
	global.FAKE.files['/dev/urandom'] = RANDOM;
	call('stage', { ops: WIFI, label: 'Wi-Fi channel' }, A);
	call('apply', {}, A);
}

test('reconnectToken: only the applying session, only while confirming', () => {
	reset();
	global.FAKE.files['/dev/urandom'] = RANDOM;
	eq(call('reconnectToken', {}, A).data.error, { kind: 'conflict', message: 'nothing is waiting for confirmation' });
	eq(call('reconnectToken').data.error.fields, { ubus_rpc_session: 'required' });

	pending();
	eq(call('reconnectToken', {}, B).data.error, { kind: 'conflict', message: 'the change set belongs to another session' });

	global.FAKE.now += 10;
	eq(call('reconnectToken', {}, A), { code: 0, data: { token: TOKEN, expires_in: 50 } });

	const st = state();

	eq(st.reconnect, { hash: R.sha256(TOKEN), set: st.started, expires: st.deadline, fails: 0 }, 'only the hash is stored');
	ok(index(global.FAKE.files[STATE], TOKEN) < 0, 'the token itself is never written');

	global.FAKE.now += 1;
	call('status', {}, A);
	eq(state().reconnect?.hash, R.sha256(TOKEN), 'a status poll keeps the token');
});

test('reconnect: a valid token keeps the change set with the applying session, once', () => {
	pending();
	const tok = call('reconnectToken', {}, A).data.token;

	global.FAKE.wall = 1795350020;
	eq(call('reconnect', { token: tok, action: 'keep' }, NULL_SID), { code: 0, data: {
		state: 'idle', changes: 0, checks: [], last: { outcome: 'kept', at: 1795350020, changes: 2, labels: ['Wi-Fi channel'] },
	} });
	eq(global.FAKE.apply_sid, null, 'rpcd confirmed');
	eq(state().reconnect, null, 'token gone with the change set');

	// Single use: the same token, even for a new change set.
	call('stage', { ops: [WIFI[0]] }, A);
	call('apply', {}, A);
	const r = call('reconnect', { token: tok, action: 'keep' });

	eq(r.code, 6);
	eq(r.data.error, { kind: 'permission-denied', message: 'reconnect token refused', fields: { token: 'invalid' } });
	ok(global.FAKE.apply_sid, 'the new change set still waits');
});

test('reconnect: revert by token brings the changes back staged for the applying session', () => {
	pending();
	const tok = call('reconnectToken', {}, A).data.token;

	eq(call('reconnect', { token: tok, action: 'revert' }).data.last.outcome, 'reverted');
	eq(call('status', {}, A).data.state, 'staged');
});

test('reconnect: a token for an earlier change set is refused', () => {
	pending();
	const tok = call('reconnectToken', {}, A).data.token;

	call('keep', {}, A);
	call('stage', { ops: [WIFI[0]] }, A);
	call('apply', {}, A);
	eq(call('reconnect', { token: tok, action: 'keep' }).data.error.fields, { token: 'invalid' });

	// A stored token bound to another change set (state rewritten in between) is dropped.
	call('reconnectToken', {}, A);
	const st = state();

	st.reconnect.set = st.started - 1;
	global.FAKE.files[STATE] = sprintf('%J', st);
	eq(call('reconnect', { token: TOKEN, action: 'keep' }).data.error.fields, { token: 'invalid' });
	eq(state().reconnect, null);
});

test('reconnect: expires with the confirm deadline', () => {
	pending();
	const tok = call('reconnectToken', {}, A).data.token;

	global.FAKE.now += 60;
	eq(call('reconnect', { token: tok, action: 'keep' }).data.error.fields, { token: 'expired' });
	eq(state().reconnect, null, 'deleted');
	ok(global.FAKE.apply_sid, 'nothing kept');
});

test('reconnect: bad tokens are refused, counted, and burn the token', () => {
	pending();
	const tok = call('reconnectToken', {}, A).data.token;

	eq(call('reconnect', { token: tok, action: 'delete' }).data.error, { kind: 'invalid', message: 'action must be keep or revert', fields: { action: 'bad-value' } });

	for (let bad in ['ffffffffffffffffffffffffffffffff', uc(tok), substr(tok, 1), null])
		eq(call('reconnect', { token: bad, action: 'keep' }).data.error.fields, { token: 'invalid' }, `refused: ${bad}`);

	eq(state().reconnect.fails, 4);
	eq(call('reconnect', { token: '0', action: 'keep' }).data.error.fields, { token: 'locked' });
	eq(call('reconnect', { token: tok, action: 'keep' }).data.error.fields, { token: 'locked' }, 'even the right one now');
	ok(global.FAKE.apply_sid, 'nothing kept');

	// The applying session can still keep, or issue a new token.
	const fresh = call('reconnectToken', {}, A).data.token;

	eq(call('reconnect', { token: fresh, action: 'keep' }).data.last.outcome, 'kept');
});

test('reconnect: nothing waiting', () => {
	reset();
	eq(call('reconnect', { token: TOKEN, action: 'keep' }).data.error.fields, { token: 'invalid' });
	eq(global.FAKE.files[STATE], null, 'no state written');
});

done();
