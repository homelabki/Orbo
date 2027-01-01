// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives `orbo.wan setUplink` (#425) against the fake rpcd with the real orbo.apply plugin behind it: checks,
// staging, and that the Orange password and authentication value stay out of answers and logs.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

global.clock = (monotonic) => [global.FAKE.now, 0];
global.time = () => global.FAKE.wall;

const A = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

const PASSWORD = 'xyz9876';
// python3 hashlib, for the random bytes below.
const MD5 = '9b0d96201c19532379f40a12c1d6e785';

function router() {
	const F = make();

	F.committed = {
		network: {
			loopback: { '.type': 'interface', device: 'lo', proto: 'static' },
			brlan: { '.type': 'device', name: 'br-lan', type: 'bridge', ports: ['lan1', 'lan2'] },
			lan: { '.type': 'interface', device: 'br-lan', proto: 'static', ipaddr: '192.168.8.1/24' },
			wan: { '.type': 'interface', device: 'wan', proto: 'dhcp', metric: '10' },
			wan6: { '.type': 'interface', device: 'wan', proto: 'dhcpv6' },
		},
		firewall: {
			cfg01: { '.type': 'defaults' },
			cfg02: { '.type': 'zone', name: 'wan', network: ['wan', 'wan6'] },
		},
		orbo: { main: { '.type': 'orbo' } },
	};
	F.dump = { interface: [{ interface: 'wan', up: true, 'ipv4-address': [{ address: '172.19.3.4', mask: 16 }] }] };
	F.files['/dev/urandom'] = 'ABCDEFGHIJKLMNOPQ';
	F.egress = 0;
	F.popen = (cmd, input) => index(cmd, 'nft -c') == 0 ? { out: '', rc: F.egress } : null;

	return F;
}

const dir = sourcepath(0, true) + '/../../ucode/';

global.FAKE = router();

const apply = loadfile(dir + 'orbo-apply.uc')()['orbo.apply'];
const api = loadfile(dir + 'orbo-wan.uc')()['orbo.wan'];

function reset() {
	global.FAKE = router();
	global.FAKE.serve('orbo.apply', apply);
}

function invoke(obj, method, args, sid) {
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

	const ret = obj[method].call(req);

	if (type(ret) == 'object')
		push(replies, { code: 0, data: ret });

	global.FAKE.flush();

	if (length(replies) != 1)
		die(`${method}: expected exactly one reply, got ${length(replies)}`);

	return replies[0];
}

const call = (method, args, sid) => invoke(api, method, args, sid);

const ORANGE = { interface: 'wan', name: 'Fiber', proto: 'dhcp',
	orange: { username: 'fti/abc1234', password: PASSWORD, macaddr: '02:11:22:AA:BB:CC' } };

const with_orange = (o) => ({ ...ORANGE, orange: { ...ORANGE.orange, ...o } });

test('signature', () => {
	eq(api.setUplink.args, { uplink: {}, label: '' });
});

test('checks: session, uplink, fields, kernel', () => {
	reset();
	eq(call('setUplink', { uplink: ORANGE }).data.error.fields, { ubus_rpc_session: 'required' });
	eq(call('setUplink', {}, A).data.error.fields, { uplink: 'required' });
	eq(call('setUplink', { uplink: { ...ORANGE, interface: 'lan' } }, A).data.error.fields, { interface: 'bad-value' });
	eq(call('setUplink', { uplink: { ...ORANGE, interface: 'wan2' } }, A).data.error.kind, 'not-found');
	eq(call('setUplink', { uplink: with_orange({ password: '', macaddr: 'x' }) }, A).data.error.fields,
		{ 'orange.password': 'required', 'orange.macaddr': 'bad-value' });

	global.FAKE.egress = 1;
	eq(call('setUplink', { uplink: ORANGE }, A).data.error.fields, { proto: 'not-supported' });
	eq(call('setUplink', { uplink: { interface: 'wan', proto: 'dhcp', vlan: 100 } }, A).code, 0, 'a plain VLAN needs no such thing');
});

test('Orange is staged; the password and the value are in no answer', () => {
	reset();

	// A value sent by the caller is not used.
	const r = call('setUplink', { uplink: with_orange({ auth: 'dead' }), label: 'Internet: Fiber' }, A);

	eq(r.code, 0);

	ok(index(sprintf('%J', global.FAKE.sessions ?? global.FAKE), MD5) >= 0, 'the value is staged');

	const diff = invoke(apply, 'diff', {}, A);
	const said = sprintf('%J %J', r, diff);

	ok(index(said, 'sendopts') >= 0 && index(said, 'secretopts') >= 0);
	ok(index(said, MD5) < 0 && index(said, PASSWORD) < 0);
	ok(index(sprintf('%J', global.FAKE.cmds), PASSWORD) < 0, 'not on a command line');
});

test('status: refused, with the code the DHCP hook kept', () => {
	reset();
	global.FAKE.committed.orbo.provider_wan = { '.type': 'provider', provider: 'orange', login: 'fti/abc1234' };
	global.FAKE.uciconf = { network: global.FAKE.committed.network, orbo: global.FAKE.committed.orbo };
	global.FAKE.files['/var/run/orbo/orange-wan.v4'] = '0001000201ffffffffff\n';

	const u = call('status', {}, A).data.uplinks[0];

	eq([u.provider, u.refused], ['orange', { code: '0201' }]);
});

done();
