// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// The rpcd plugin router/ucode/orbo-mesh.uc (#30) against fakes: two instances, a main router and
// a node, sharing one fake file system under different state directories. The node's HTTPS call
// (uclient-fetch) is routed to the main router's `pair` method like uhttpd's /ubus would.

'use strict';

import { test, eq, ok, done } from 't';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

global.clock = (monotonic) => [global.FAKE.now, 0];
global.time = () => global.FAKE.wall;

const SID = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const MAIN_ADDR = '192.168.50.1';
const URANDOM = '/dev/urandom';

const WIRELESS = {
	radio0: { '.type': 'wifi-device', '.name': 'radio0', '.index': 0, band: '2g', channel: '1', country: 'FR' },
	radio1: { '.type': 'wifi-device', '.name': 'radio1', '.index': 1, band: '5g', channel: '36' },
	home_2g: { '.type': 'wifi-iface', '.name': 'home_2g', '.index': 2, device: 'radio0', mode: 'ap', network: 'lan', ssid: 'Orbo-Home', encryption: 'sae-mixed', key: 'maple-harbor-7319', ieee80211r: '1', mobility_domain: '4f57' },
	home_5g: { '.type': 'wifi-iface', '.name': 'home_5g', '.index': 3, device: 'radio1', mode: 'ap', network: 'lan', ssid: 'Orbo-Home', encryption: 'sae-mixed', key: 'maple-harbor-7319' },
	guest_2g: { '.type': 'wifi-iface', '.name': 'guest_2g', '.index': 4, device: 'radio0', mode: 'ap', network: 'guest', ssid: 'Orbo-Guest', encryption: 'sae-mixed', key: 'sunny-guest-2026' },
};

function clone(v) {
	return json(sprintf('%J', v));
}

/** Fake router pair. `F.staged` collects orbo.apply stage calls. */
function world() {
	const F = {
		now: 1000,
		wall: 1795350000,
		files: {
			'/lib/apk/db/installed': 'P:orbo\nV:0.2.0\n\nP:wpad-mesh-mbedtls\nV:2025.08.26\n',
			// Deterministic "random" bytes: code 066051 first.
			[URANDOM]: '\x01\x02\x03' + join('', map(split('abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijkl', ''), (c) => c)),
		},
		uciconf: {
			system: { cfg01: { '.type': 'system', '.name': 'cfg01', hostname: 'orbo-home' } },
			wireless: clone(WIRELESS),
			usteer: { cfg02: { '.type': 'usteer', '.name': 'cfg02', network: 'lan', min_snr: '20' } },
		},
		staged: [],
		stage_reply: null,
		queue: [],
		scans: {},
		dump: { interface: [
			{ interface: 'lan', up: true, 'ipv4-address': [{ address: '192.168.1.1', mask: 24 }], route: [] },
			{ interface: 'wan', up: true, 'ipv4-address': [{ address: '10.0.0.7', mask: 24 }],
				route: [{ target: '0.0.0.0', mask: 0, nexthop: '10.0.0.1' }] },
		] },
		cmds: [],
		reachable: {},
	};

	F.call = (object, method) => {
		if (object == 'network.interface' && method == 'dump')
			return F.dump;

		if (object == 'system' && method == 'board')
			return { hostname: 'upstairs', model: 'Orbo Demo AX3000' };

		die(`unexpected sync call ${object}.${method}`);
	};

	F.defer = (object, method, args, cb) => {
		push(F.queue, () => {
			if (object == 'uci' && method == 'get') {
				const c = F.uciconf[args.config];

				return c ? cb(0, { values: clone(c) }) : cb(4, null);
			}

			if (object == 'orbo.apply' && method == 'stage') {
				push(F.staged, clone(args));

				return F.stage_reply ? cb(F.stage_reply[0], F.stage_reply[1]) : cb(0, { state: 'staged', changes: length(args.ops) });
			}

			if (object == 'iwinfo' && method == 'scan')
				return F.scans[args.device] ? cb(0, { results: F.scans[args.device] }) : cb(4, null);

			die(`unexpected defer ${object}.${method}`);
		});

		return 'deferred';
	};

	F.flush = () => {
		while (length(F.queue))
			shift(F.queue)();
	};

	return F;
}

global.FAKE = world();

const here = sourcepath(0, true);
const real_getenv = getenv;

function load(dir) {
	global.getenv = (k) => k == 'ORBO_STATE_DIR' ? dir : real_getenv(k);

	const p = loadfile(here + '/../../ucode/orbo-mesh.uc')()['orbo.mesh'];

	global.getenv = real_getenv;
	return p;
}

const main = load('/main/run');
const node = load('/node/run');

/** Calls a method like rpcd; runs the fake event loop; { code, data }. */
function call(api, method, args, sid) {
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

/** uclient-fetch to https://<addr>:8889/ubus → the main router's `pair`, as uhttpd-mod-ubus would. */
function route_fetch() {
	global.FAKE.popen = (cmd) => {
		const m = match(cmd, /'https:\/\/([0-9.]+):8889\/ubus'/);
		const f = match(cmd, /--post-file ([^ ]+)/);

		if (!m || !f || !global.FAKE.reachable[m[1]])
			return { out: '', rc: 4 };

		const body = json(global.FAKE.files[f[1]]);
		const p = body.params;

		if (p[0] != '00000000000000000000000000000000' || p[1] != 'orbo.mesh' || p[2] != 'pair')
			return { out: '{"jsonrpc":"2.0","id":1,"error":{"code":-32002,"message":"Access denied"}}', rc: 0 };

		const r = call(main, 'pair', { ...p[3] }, p[0]);

		return { out: sprintf('%J', { jsonrpc: '2.0', id: 1, result: [r.code, r.data] }), rc: 0 };
	};
}

function reset() {
	global.FAKE = world();
	route_fetch();
	global.FAKE.reachable[MAIN_ADDR] = true;
	global.FAKE.reachable['10.0.0.1'] = true;
}

function pairing_file() {
	return json(global.FAKE.files['/main/run/pairing.json'] ?? 'null');
}

test('signature', () => {
	eq(sort(keys(main)), ['cancelPairing', 'createPairing', 'join', 'pair', 'pairing', 'scan']);
	eq(main.join.args, { mesh_id: '', code: '', backhaul: '', address: '' });
	eq(main.pair.args, { mesh_id: '', code: '', node: {} });
});

test('createPairing: code, file 0600, backhaul staged through orbo.apply', () => {
	reset();

	const r = call(main, 'createPairing', {}, SID);

	eq(r.code, 0);
	eq(r.data, { code: '066051', expires: 1795350600, seconds_left: 600, state: 'waiting' });
	eq(global.FAKE.perms['/main/run/pairing.json.tmp'], 0600);

	const p = pairing_file();

	ok(match(p.mesh_id, /^orbo-orbo-home-[0-9a-f]{4}$/), p.mesh_id);
	eq(length(p.mesh_key), 32);

	eq(length(global.FAKE.staged), 1);

	const st = global.FAKE.staged[0];

	eq(st.label, 'Mesh backhaul');
	eq(st.ubus_rpc_session, SID);
	eq(st.ops, [{ op: 'add', config: 'wireless', type: 'wifi-iface', name: 'mesh0', values: {
		device: 'radio1', mode: 'mesh', mesh_id: p.mesh_id, encryption: 'sae', key: p.mesh_key, network: 'lan', mesh_fwding: '1',
	} }]);
});

test('createPairing: an existing mesh is reused, nothing staged', () => {
	reset();
	global.FAKE.uciconf.wireless.mesh0 = { '.type': 'wifi-iface', '.name': 'mesh0', '.index': 9, device: 'radio1', mode: 'mesh', mesh_id: 'orbo-orbo-home-abcd', encryption: 'sae', key: 'secretsecret' };

	eq(call(main, 'createPairing', {}, SID).code, 0);
	eq(global.FAKE.staged, []);
	eq(pairing_file().mesh_id, 'orbo-orbo-home-abcd');
	eq(pairing_file().mesh_key, 'secretsecret');
});

test('createPairing: no radio → wired only, nothing staged; errors', () => {
	reset();
	delete global.FAKE.uciconf.wireless;
	eq(call(main, 'createPairing', {}, SID).code, 0);
	eq(global.FAKE.staged, []);

	reset();
	global.FAKE.files['/lib/apk/db/installed'] = 'P:wpad-basic-mbedtls\n';
	eq(call(main, 'createPairing', {}, SID), { code: 4, data: { error: { kind: 'not-found', message: 'wpad-mesh is not installed', fields: { feature: 'mesh' } } } });

	reset();
	eq(call(main, 'createPairing', {}).data.error.fields, { ubus_rpc_session: 'required' });

	reset();
	global.FAKE.stage_reply = [9, { error: { kind: 'conflict', message: 'a change set is waiting for confirmation' } }];
	eq(call(main, 'createPairing', {}, SID), { code: 9, data: { error: { kind: 'conflict', message: 'a change set is waiting for confirmation' } } });
	eq(pairing_file(), null, 'no code when the backhaul could not be staged');
});

test('pairing, expiry and cancel', () => {
	reset();
	eq(call(main, 'pairing').code, 4, 'not-found before any code');
	call(main, 'createPairing', {}, SID);
	global.FAKE.now += 599;
	eq(call(main, 'pairing').data.seconds_left, 1);
	global.FAKE.now += 1;
	eq(call(main, 'pairing').data, { code: '066051', expires: 1795350600, seconds_left: 0, state: 'expired' });
	eq(call(main, 'cancelPairing'), { code: 0, data: {} });
	eq(call(main, 'pairing').code, 4);
});

test('join: pairs with the main router, writes the wizard ticket', () => {
	reset();
	call(main, 'createPairing', {}, SID);

	const mesh_id = pairing_file().mesh_id;
	const r = call(node, 'join', { mesh_id, code: '066 051', backhaul: 'wireless', address: MAIN_ADDR });

	eq(r.code, 0);
	eq(r.data.mesh_id, mesh_id);
	eq(r.data.main, { hostname: 'orbo-home', address: MAIN_ADDR });
	eq(r.data.networks, ['Orbo-Home', 'Orbo-Guest']);
	eq(r.data.expires, 1795350600);
	ok(match(r.data.ticket, /^[0-9a-f]{32}$/), r.data.ticket);

	const t = json(global.FAKE.files['/node/run/mesh-join.json']);

	eq(global.FAKE.perms['/node/run/mesh-join.json.tmp'], 0600);
	eq(sort(keys(t)), ['expires', 'main', 'mesh_id', 'mesh_key', 'ticket', 'wifi']);
	eq(t.ticket, r.data.ticket);
	eq(t.mesh_key, pairing_file().mesh_key);
	eq(t.wifi.networks[0].key, 'maple-harbor-7319');
	eq(t.wifi.roaming, { ap: { ieee80211r: '1', mobility_domain: '4f57' }, usteer: { network: 'lan', min_snr: '20' } });
	eq(t.wifi.mesh, { band: '5g', channel: '36' });

	// The main router shows the node; the code is spent.
	const p = call(main, 'pairing').data;

	eq(p.state, 'paired');
	eq(p.node, { hostname: 'upstairs', mac: '00:00:00:00:00:00', model: 'Orbo Demo AX3000' });
	eq(call(node, 'join', { mesh_id, code: '066051', backhaul: 'wireless', address: MAIN_ADDR }).data.error.fields, { code: 'rejected' });

	// No secret on a command line, request file removed.
	for (let c in global.FAKE.cmds)
		ok(index(c, '066051') < 0 && index(c, 'maple') < 0, 'no secret in the command');

	eq(global.FAKE.files['/node/run/pair-request.json'], null);
});

test('join: finds the main router through the default gateway', () => {
	reset();
	global.FAKE.reachable = { '10.0.0.1': true };
	call(main, 'createPairing', {}, SID);

	const r = call(node, 'join', { mesh_id: pairing_file().mesh_id, code: '066051', backhaul: 'wired' });

	eq(r.code, 0);
	eq(r.data.main.address, '10.0.0.1');
});

test('join: wrong code, lockout, expired, unknown mesh, timeout', () => {
	reset();
	call(main, 'createPairing', {}, SID);

	const mesh_id = pairing_file().mesh_id;
	const j = (code, extra) => call(node, 'join', { mesh_id, code, backhaul: 'wireless', address: MAIN_ADDR, ...(extra ?? {}) });

	eq(j('111111'), { code: 2, data: { error: { kind: 'invalid', message: 'pairing refused', fields: { code: 'rejected' } } } });
	eq(global.FAKE.files['/node/run/mesh-join.json'], null);

	for (let i = 2; i <= 5; i++) {
		global.FAKE.now += 2;
		eq(j('111111').data.error.fields, { code: 'rejected' });
	}

	eq(call(main, 'pairing').code, 4, '5 wrong codes cancel the pairing');
	global.FAKE.now += 2;
	eq(j('066051').data.error.fields, { code: 'rejected' }, 'the right code is useless after the lockout');

	reset();
	call(main, 'createPairing', {}, SID);
	global.FAKE.now += 600;
	eq(j('066051').data.error.fields, { code: 'expired' });

	reset();
	call(main, 'createPairing', {}, SID);
	eq(j('066051', { mesh_id: 'orbo-elsewhere-0000' }).data.error.fields, { mesh_id: 'not-found' });
	eq(pairing_file().failures, 0, 'another mesh id is not a guess');

	reset();
	global.FAKE.reachable = {};
	eq(j('066051').code, 7, 'nobody answers: timeout');
	eq(j('066051').data.error.kind, 'timeout');

	reset();
	eq(call(node, 'join', { mesh_id: '', code: '12', backhaul: 'x' }).data.error.fields, { mesh_id: 'required', code: 'bad-value', backhaul: 'bad-value' });
});

test('pair: unauthenticated call, the code is the only secret', () => {
	reset();
	call(main, 'createPairing', {}, SID);

	const mesh_id = pairing_file().mesh_id;

	eq(call(main, 'pair', { mesh_id, code: 'abcdef' }).data.error.fields, { code: 'bad-value' });
	eq(pairing_file().failures, 0, 'malformed codes do not count');
	eq(call(main, 'pair', { mesh_id, code: '000000' }).data.error.fields, { code: 'rejected' });
	eq(call(main, 'pair', { mesh_id, code: '066051' }).data.error.fields, { code: 'rejected' }, 'within 2 s of a wrong code');
	global.FAKE.now += 2;

	const r = call(main, 'pair', { mesh_id, code: '066051', node: { hostname: 'upstairs', mac: '02:00:00:00:00:09' } });

	eq(r.code, 0);
	eq(sort(keys(r.data)), ['main', 'mesh_id', 'mesh_key', 'wifi']);
	eq(call(main, 'pairing').data.node, { hostname: 'upstairs', mac: '02:00:00:00:00:09' });
});

test('scan: Orbo meshes heard by any radio', () => {
	reset();
	global.FAKE.scans = {
		radio1: [
			{ ssid: 'orbo-orbo-home-3fa2', mode: 'Mesh Point', channel: 36, signal: -58, quality: 52, quality_max: 70 },
			{ ssid: 'Orbo-Home', mode: 'Master', channel: 36, signal: -40, quality: 70, quality_max: 70 },
		],
	};
	eq(call(node, 'scan'), { code: 0, data: { results: [
		{ mesh_id: 'orbo-orbo-home-3fa2', name: 'orbo-home mesh', main: { hostname: 'orbo-home' }, band: '5g', signal: -58, quality: 74 },
	] } });

	delete global.FAKE.uciconf.wireless;
	eq(call(node, 'scan'), { code: 0, data: { results: [] } });
});

done();
