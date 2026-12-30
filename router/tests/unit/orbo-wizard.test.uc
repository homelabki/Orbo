// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives router/ucode/orbo-wizard.uc against the fake rpcd, with the real orbo-apply.uc serving
// `orbo.apply`: status on a fresh install, validate, stage as one change set replacing earlier
// changes, all-or-nothing when rpcd refuses an op, finish only after Keep, and the revert path.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as F from 'wizardfx';
import * as WZ from 'orbo.wizard';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

global.clock = (monotonic) => [global.FAKE.now, 0];
global.time = () => global.FAKE.wall;
global.system = (cmd) => { push(global.FAKE.systems ??= [], cmd); return 0; };

const A = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const HELD = '/var/run/orbo/wizard.json';
const FRESH_SHADOW = 'root:::0:99999:7:::\ndaemon:*:0:0:99999:7:::\n';

function router(shadow, cfg) {
	const R = make();

	R.uciconf = {
		...(cfg ?? F.stock_router()),
		uhttpd: { orbo: { '.type': 'uhttpd', '.name': 'orbo', listen_http: ['0.0.0.0:8888', '[::]:8888'], listen_https: ['0.0.0.0:8889'] } },
		dropbear: { cfg014dd4: { '.type': 'dropbear', '.name': 'cfg014dd4', PasswordAuth: 'on', RootPasswordAuth: 'on', Port: '22' } },
	};

	// rpcd's view of the committed configs: section names.
	for (let c in ['dhcp', 'firewall', 'mwan3', 'network', 'orbo', 'system', 'wireless']) {
		R.committed[c] = {};

		for (let n in keys(R.uciconf[c]))
			R.committed[c][n] = {};
	}

	R.wireless = { radio0: { up: false, config: { band: '2g' } }, radio1: { up: false, config: { band: '5g' } } };
	R.dump = {
		interface: [
			{ interface: 'lan', up: true, 'ipv4-address': [{ address: '192.168.1.1', mask: 24 }], route: [] },
			{ interface: 'wan', up: true, 'ipv4-address': [{ address: '203.0.113.7', mask: 24 }], route: [{ target: '0.0.0.0', mask: 0, nexthop: '203.0.113.1' }] },
		],
	};
	R.services = {
		uhttpd: { instance2: { running: true, command: ['/usr/sbin/uhttpd', '-f', '-h', '/www/orbo', '-p', '0.0.0.0:8888'] } },
		dnsmasq: { cfg01411c: { running: true } },
	};
	R.files['/proc/net/tcp'] = '  sl  local_address rem_address   st\n   0: 00000000:22B8 00000000:0000 0A 0\n';
	R.files['/proc/net/udp'] = '  sl  local_address rem_address   st\n   0: 00000000:0035 00000000:0000 07 0\n';
	R.files['/etc/board.json'] = sprintf('%J', F.ROUTER_BOARD);
	R.files['/etc/shadow'] = shadow ?? FRESH_SHADOW;
	R.files['/etc/dropbear/authorized_keys'] = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExistingKeyExistingKeyExistingKeyExisting ci\n';
	R.files['/etc/init.d/https-dns-proxy'] = '#!/bin/sh /etc/rc.common\n';

	// `passwd root` reads the new password twice on stdin.
	R.popen = (cmd, input) => {
		if (match(cmd, /^passwd root/)) {
			const l = split(input, '\n');

			if (l[0] != l[1] || !length(l[0]))
				return { rc: 1 };

			R.files['/etc/shadow'] = replace(R.files['/etc/shadow'], /^root:[^:]*:/, `root:$6$fake$${l[0]}:`);
			push(R.passwords ??= [], l[0]);
		}

		return { rc: 0 };
	};

	return R;
}

global.FAKE = router();

const base = sourcepath(0, true) + '/../../ucode/';
const apply_api = loadfile(base + 'orbo-apply.uc')()['orbo.apply'];
const api = loadfile(base + 'orbo-wizard.uc')()['orbo.wizard'];

function call_on(methods, method, args, sid) {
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

	const ret = methods[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	global.FAKE.flush();

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

function call(method, args, sid) {
	return call_on(api, method, args, sid);
}

function apply(method, args) {
	return call_on(apply_api, method, args, A);
}

function reset(shadow, cfg) {
	global.FAKE = router(shadow, cfg);
	global.FAKE.serve('orbo.apply', apply_api);
}

function staged() {
	let n = 0;

	for (let c, list in global.FAKE.delta[A] ?? {})
		n += length(list);

	return n;
}

reset();

test('signature', () => {
	eq(sort(keys(api)), ['defaults', 'finish', 'restore', 'stage', 'status', 'timezones', 'validate']);
	eq(api.stage.args, { plan: {} });
	eq(api.restore.args, { archive: '', upload: false });
});

test('status on a fresh install: not configured, no password', () => {
	reset();
	eq(call('status').data, {
		configured: false,
		password_set: false,
		steps: ['welcome', 'admin', 'ports', 'internet', 'lan', 'wifi', 'system', 'review'],
		radios: [{ radio: 'radio0', band: '2g' }, { radio: 'radio1', band: '5g' }],
		pending: false,
	});

	reset('root:$1$abc$def:19000:0:99999:7:::\n');
	ok(call('status').data.configured, 'a router with a password that never ran the wizard counts as set up');
});

test('timezones and defaults', () => {
	reset();

	const z = call('timezones').data.zones;

	ok(length(z) > 300, 'the whole zoneinfo table');
	ok(length(filter(z, (x) => x.name == 'Europe/Paris' && x.tz == 'CET-1CEST,M3.5.0,M10.5.0/3')) == 1, 'Europe/Paris');
	ok(length(filter(z, (x) => x.name == 'UTC')) == 1, 'UTC');

	const p = call('defaults').data.plan;

	eq(p.ports.roles, { wan: 'wan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' });
	eq(p.admin, { ssh: { key_only: false, keys: ['ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExistingKeyExistingKeyExistingKeyExisting ci'] } });
});

test('validate: errors in the result, invalid only for a non-object', () => {
	reset();

	let r = call('validate', { plan: 'x' });

	eq([r.code, r.data.error.kind, r.data.error.fields], [2, 'invalid', { plan: 'required' }]);

	const bad = F.router_plan();

	delete bad.admin.password;
	r = call('validate', { plan: bad }).data;
	eq([r.valid, r.errors, r.changes], [false, [{ step: 'admin', field: 'admin.password', code: 'required' }], []]);

	r = call('validate', { plan: F.router_plan() }).data;
	ok(r.valid && length(r.changes) > 20, 'valid, with the changes');
	ok(length(filter(r.changes, (c) => c.label != 'Setup wizard')) == 0, 'every change labelled');
	eq(r.reconnect?.ssid, 'Orbo-Home', 'home Wi-Fi changes → reconnect');
	eq(global.FAKE.delta, {}, 'validate never touches the session delta');
});

test('stage: invalid plan stages nothing', () => {
	reset();

	const p = F.router_plan();

	p.lan.dhcp.leasetime = 999;

	const r = call('stage', { plan: p }, A);

	eq([r.code, r.data.error.kind, r.data.error.fields], [2, 'invalid', { 'lan.dhcp.leasetime': 'out-of-range' }]);
	eq([staged(), global.FAKE.files[HELD]], [0, null]);
	eq(call('stage', { plan: F.router_plan() }).data.error.fields, { ubus_rpc_session: 'required' });
});

test('stage → apply → keep → finish', () => {
	reset();

	// Something else staged earlier in this session: the wizard replaces it.
	apply('stage', { ops: [{ op: 'set', config: 'system', section: 'cfg01e48a', values: { description: 'x' } }], label: 'Description' });
	eq(staged(), 1);

	let r = call('stage', { plan: F.router_plan() }, A);

	eq([r.code, r.data.state], [0, 'staged']);

	const diff = apply('diff').data.changes;

	ok(length(diff) > 20, 'the plan is staged');
	eq(filter(diff, (c) => c.label != 'Setup wizard'), [], 'one change set, earlier changes dropped');
	eq(filter(diff, (c) => c.option == 'description'), [], 'earlier change gone');

	const h = json(global.FAKE.files[HELD]);

	eq([h.sid, h.empty, h.admin.password, length(h.admin.ssh.keys)], [A, false, 'copper-lantern-river-42', 1]);
	eq(global.FAKE.perms[HELD + '.tmp'], 0600, 'held file is 0600');
	ok(call('status').data.pending, 'pending');

	r = call('finish', {}, A);
	eq([r.code, r.data.error.kind], [9, 'conflict'], 'finish before apply');

	eq(apply('apply', { timeout: 60 }).data.state, 'confirming');

	r = call('stage', { plan: F.router_plan() }, A);
	eq(r.data.error.kind, 'conflict', 'stage while confirming');

	r = call('finish', {}, A);
	eq(r.data.error.kind, 'conflict', 'finish while confirming');
	eq(global.FAKE.passwords, null, 'no password written before Keep');

	eq(apply('keep').data.last.outcome, 'kept');

	r = call('finish', {}, A);
	eq(r.code, 0, 'finish after Keep');
	// router packages (#403): none is in the fake apk database.
	eq(json(global.FAKE.files['/etc/orbo/packages.json'] ?? '{}').features, ['mwan3', 'sqm', 'wireguard', 'doh']);
	ok(length(filter(global.FAKE.systems ?? [], (c) => index(c, 'orbo-packages tick now') >= 0)) == 1, 'starts now');
	eq([r.data.configured, r.data.password_set, r.data.pending, r.data.finished_at], [true, true, false, global.FAKE.wall]);
	eq(global.FAKE.passwords, ['copper-lantern-river-42']);
	eq(global.FAKE.files['/etc/dropbear/authorized_keys'], F.KEY + '\n');
	eq([global.FAKE.uciconf.orbo.main.configured, global.FAKE.uciconf.dropbear.cfg014dd4.PasswordAuth], ['1', 'on']);
	eq(global.FAKE.files[HELD], null, 'held file deleted');
	eq(call('finish', {}, A).data.error.kind, 'not-found', 'nothing held any more');
});

test('a refused op leaves nothing staged', () => {
	reset();
	global.FAKE.inject.add = UBUS_STATUS_INVALID_ARGUMENT;

	const r = call('stage', { plan: F.router_plan() }, A);

	eq([r.code, r.data.error.kind], [2, 'invalid']);
	ok(length(filter(keys(r.data.error.fields), (k) => match(k, /^[a-z0-9]+\.[A-Za-z0-9_]+$/))) == 1, `UCI key in fields: ${sprintf('%J', r.data.error.fields)}`);
	eq([staged(), global.FAKE.files[HELD]], [0, null]);
});

test('revert: the wizard change set comes back staged and finish refuses', () => {
	reset();
	call('stage', { plan: F.dual_plan() }, A);
	apply('apply', { timeout: 60 });
	eq(apply('revert').data.state, 'staged');

	const r = call('finish', {}, A);

	eq(r.data.error.kind, 'conflict');
	eq([global.FAKE.passwords, global.FAKE.uciconf.orbo.main.configured], [null, null], 'nothing written');
	ok(call('status').data.pending, 'still pending');
});

test('a plan that changes nothing stages nothing; finish runs right away', () => {
	// A router the wizard already set up.
	const setup = F.apply_ops(F.stock_router(), WZ.plan_ops(F.router_plan(), F.ctx_of(F.stock_router(), F.ROUTER_PORTS)));

	reset('root:$1$abc$def:19000:0:99999:7:::\n', setup);

	const plan = call('defaults').data.plan;
	const v = call('validate', { plan }).data;

	eq([v.valid, v.changes, v.errors], [true, [], []]);

	const r = call('stage', { plan }, A);

	eq([r.code, r.data.state, staged()], [0, 'idle', 0]);
	ok(json(global.FAKE.files[HELD]).empty, 'held, nothing in UCI');

	const f = call('finish', {}, A);

	eq([f.code, f.data.configured, global.FAKE.passwords], [0, true, null], 'no new password: the current one stays');
});

test('switch mode (#401): proposed on a device with many ports, no WAN and no radio', () => {
	reset();

	const F = global.FAKE;

	eq(call('status', {}).data.switch, null);
	F.files['/etc/board.json'] = sprintf('%J', { network: { lan: { ports: ['lan1', 'lan2', 'lan3', 'lan4', 'lan5', 'lan6', 'lan7', 'lan8'] } } });
	F.uciconf.wireless = {};
	F.wireless = {};

	const s = call('status', {}).data;

	eq([s.switch, s.steps], [true, ['welcome', 'admin', 'ports', 'system', 'review']]);
	F.uciconf.orbo.mesh = { '.type': 'mesh', '.name': 'mesh', role: 'ap' };
	eq(call('status', {}).data.switch, null, 'the role someone chose stands');
	F.uciconf.orbo.mesh.role = 'switch';
	eq(call('status', {}).data.switch, true);
});

done();
