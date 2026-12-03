// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives `orbo.wan setBridge` (#232) against the fake rpcd with the real orbo.apply plugin behind it:
// checks (session, relayd, Wi-Fi uplink, wired uplink, fallback), staging with its label, the reply
// (hostname, addresses) and the way back to router mode.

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

const BOARD = {
	model: { id: 'example,dsa5', name: 'Example DSA5' },
	network: { lan: { ports: ['lan1', 'lan2', 'lan3'], protocol: 'static' }, wan: { device: 'wan', protocol: 'dhcp' } },
};

/** A repeater: Wi-Fi uplink only, every port LAN. */
function router() {
	const F = make();

	F.committed = {
		network: {
			loopback: { '.type': 'interface', device: 'lo', proto: 'static' },
			brlan: { '.type': 'device', name: 'br-lan', type: 'bridge', ports: ['lan1', 'lan2', 'lan3', 'wan'] },
			lan: { '.type': 'interface', device: 'br-lan', proto: 'static', ipaddr: '192.168.8.1/24' },
			wwan: { '.type': 'interface', proto: 'dhcp', metric: '30' },
		},
		wireless: {
			radio0: { '.type': 'wifi-device', band: '5g' },
			wwan: { '.type': 'wifi-iface', device: 'radio0', mode: 'sta', network: 'wwan', ssid: 'Box', encryption: 'psk2', key: 'box-secret-1' },
		},
		dhcp: {
			cfg01: { '.type': 'dnsmasq' },
			lan: { '.type': 'dhcp', interface: 'lan', start: '100', limit: '150', dhcpv4: 'server', dhcpv6: 'server', ra: 'server' },
		},
		firewall: {
			cfg01: { '.type': 'defaults' },
			cfg02: { '.type': 'zone', name: 'lan', network: ['lan'] },
			orbo_wwan: { '.type': 'zone', name: 'wwan', network: ['wwan'], input: 'REJECT', output: 'ACCEPT', forward: 'REJECT', masq: '1', mtu_fix: '1' },
			orbo_lan_wwan: { '.type': 'forwarding', src: 'lan', dest: 'wwan' },
		},
		mwan3: {
			wwan: { '.type': 'interface', enabled: '1', family: 'ipv4' },
		},
		orbo: { main: { '.type': 'orbo' } },
		system: { cfg01: { '.type': 'system', hostname: 'Orbo-Attic' } },
	};
	F.uciconf = {
		uhttpd: { orbo: { '.type': 'uhttpd', listen_http: ['0.0.0.0:8888'], listen_https: ['0.0.0.0:8889'] } },
	};
	F.dump = { interface: [
		{ interface: 'lan', up: true, 'ipv4-address': [{ address: '192.168.8.1', mask: 24 }] },
		{ interface: 'wwan', up: true, 'ipv4-address': [{ address: '192.168.1.37', mask: 24 }] },
	] };
	F.files['/etc/board.json'] = sprintf('%J', BOARD);
	F.files['/usr/sbin/relayd'] = '';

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

test('signature', () => {
	eq(api.setBridge.args, { enabled: false, fallback: {} });
});

test('setBridge: needs a session, relayd, a Wi-Fi uplink and no wired uplink', () => {
	reset();
	eq(call('setBridge', { enabled: true }).data.error.fields, { ubus_rpc_session: 'required' });

	delete global.FAKE.files['/usr/sbin/relayd'];
	eq(call('setBridge', { enabled: true }, A).data.error.fields, { relayd: 'not-found' });

	reset();
	global.FAKE.committed.network.wan = { '.type': 'interface', device: 'wan', proto: 'dhcp' };
	global.FAKE.committed.network.brlan.ports = ['lan1', 'lan2', 'lan3'];

	const r = call('setBridge', { enabled: true }, A);

	eq(r.code, 2);
	eq(r.data.error.fields, { wan: 'not-allowed' });

	reset();
	eq(call('setBridge', { enabled: true, fallback: { address: '192.168.1.2', mask: 24 } }, A).data.error.fields, { 'fallback.address': 'overlap' });
	ok(!('orbo.apply.stage' in global.FAKE.log), 'nothing staged');
});

test('setBridge on: staged with its label, the reply says where Orbo will be', () => {
	reset();

	const r = call('setBridge', { enabled: true }, A);

	eq(r.code, 0);
	eq(r.data.status.state, 'staged');
	eq(r.data.hostname, 'Orbo-Attic');
	eq(r.data.address, '192.168.1.37');
	eq(r.data.fallback, '192.168.254.1');
	eq(r.data.port, 8888);

	const diff = invoke(apply, 'diff', {}, A).data.changes;

	eq(uniq(map(diff, (c) => c.label)), ['Bridge mode']);
	eq(sort(uniq(map(diff, (c) => c.config))), ['dhcp', 'firewall', 'mwan3', 'network', 'orbo']);
	ok(length(filter(diff, (c) => c.config == 'network' && c.section == 'relay' && c.op == 'set' && c.option == null)) == 1, 'relay interface');
});

test('setBridge off on a bridged router: back to the saved LAN address', () => {
	reset();

	const F = global.FAKE;

	F.committed.network.lan.ipaddr = '192.168.254.1/24';
	F.committed.network.relay = { '.type': 'interface', proto: 'relay', network: ['lan', 'wwan'], forward_dhcp: '1', forward_bcast: '1' };
	F.committed.orbo.bridge = { '.type': 'bridge', lan_ipaddr: '192.168.8.1/24', mwan3_wwan: '1', dhcp_dhcpv4: 'server', dhcp_dhcpv6: 'server', dhcp_ra: 'server' };

	const r = call('setBridge', { enabled: false }, A);

	eq(r.code, 0);
	eq(r.data.status.state, 'staged');
	eq(r.data.fallback, '192.168.8.1', 'the address the router gets back');
	eq(r.data.address, null);

	const diff = invoke(apply, 'diff', {}, A).data.changes;

	eq(uniq(map(diff, (c) => c.label)), ['Router mode']);
	ok(length(filter(diff, (c) => c.config == 'network' && c.section == 'lan' && c.option == 'ipaddr' && c.value == '192.168.8.1/24')) == 1, 'lan address');

	// Not bridged: nothing to stage.
	reset();
	eq(call('setBridge', { enabled: false }, A).data.status.state, 'idle');
});

done();
