// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives router/ucode/orbo-vpn.uc against the fake rpcd (stubs/fakerpcd.uc) with the real
// orbo.apply plugin behind it: keys from (fake) `wg`, staging with labels, private keys kept out
// of every reply except the one-time peer config, `orbo.apply diff` redaction, client import and
// devices, validation, conflicts.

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

function key(c, n) {
	return sprintf('%s%041dA=', c, n ?? 0);
}

/** Fake `wg`: genkey hands out k1, k2…; pubkey maps "k…" to "P…" (written where the shell redirects). */
function wg(F) {
	F.keyseq = 0;
	F.popen = (cmd, input) => {
		if (match(cmd, /^wg genkey/))
			return { out: key('k', ++F.keyseq) + '\n', rc: 0 };

		const m = match(cmd, /^wg pubkey >([^ ]+)/);

		if (m) {
			F.files[m[1]] = 'P' + substr(trim(input), 1) + '\n';
			return { out: '', rc: 0 };
		}

		if (match(cmd, /^wg show all dump/))
			return { out: F.wgdump ?? '', rc: 0 };

		return { out: '', rc: 127 };
	};
}

function router() {
	const F = make();

	F.committed = {
		network: {
			loopback: { '.type': 'interface', device: 'lo', proto: 'static' },
			lan: { '.type': 'interface', device: 'br-lan', proto: 'static', ipaddr: '192.168.1.1', netmask: '255.255.255.0' },
			wan: { '.type': 'interface', device: 'wan', proto: 'dhcp' },
		},
		firewall: {
			cfg02dc81: { '.type': 'zone', name: 'lan', network: ['lan'] },
			cfg03dc81: { '.type': 'zone', name: 'wan', network: ['wan'] },
		},
		dhcp: { cfg01411c: { '.type': 'dnsmasq' } },
		orbo: { main: { '.type': 'orbo' } },
	};
	F.uciconf = { dhcp: { cfg01411c: { '.type': 'dnsmasq', leasefile: '/tmp/dhcp.leases' } } };
	F.dump = { interface: [
		{ interface: 'lan', up: true, 'ipv4-address': [{ address: '192.168.1.1', mask: 24 }], route: [] },
		{ interface: 'wan', up: true, 'ipv4-address': [{ address: '203.0.113.7', mask: 24 }], route: [{ target: '0.0.0.0', mask: 0, nexthop: '203.0.113.1' }] },
	] };
	F.files['/tmp/dhcp.leases'] = '1795350000 f0:18:98:4c:9e:10 192.168.1.23 Work-MacBook-Pro *\n';
	wg(F);

	return F;
}

global.FAKE = router();

const dir = sourcepath(0, true) + '/../../ucode/';
const apply = loadfile(dir + 'orbo-apply.uc')()['orbo.apply'];
const api = loadfile(dir + 'orbo-vpn.uc')()['orbo.vpn'];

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
const has = (v, s) => index(sprintf('%J', v), s) >= 0;

const OFFICE = `[Interface]\nPrivateKey = ${key('c', 9)}\nAddress = 10.66.0.7/32\n\n[Peer]\nPublicKey = ${key('Q', 9)}\nAllowedIPs = 0.0.0.0/0, ::/0\nEndpoint = vpn.office.example:51820\n`;

test('signature', () => {
	eq(sort(keys(api)), ['addPeer', 'importClient', 'removeClient', 'removePeer', 'renewPeer', 'setServer', 'status', 'updateClient', 'updatePeer']);
});

test('status without a server', () => {
	reset();
	eq(call('status', {}, A), { code: 0, data: { server: null, peers: [], clients: [] } });
});

test('writes need a session', () => {
	reset();

	for (let m in ['setServer', 'addPeer', 'renewPeer', 'updatePeer', 'removePeer', 'importClient', 'updateClient', 'removeClient'])
		eq(call(m, { enabled: true }).data.error.fields, { ubus_rpc_session: 'required' }, m);
});

test('setServer: key made on the router, staged with the label, never returned', () => {
	reset();

	let r = call('setServer', { enabled: false }, A);

	eq(r.code, 0);
	eq(r.data.state, 'staged');
	ok('orbo.apply.stage' in global.FAKE.log);
	eq(global.FAKE.cmds[0], 'wg genkey 2>/dev/null');

	const staged = global.FAKE.delta[A].network;

	ok(has(staged, key('k', 1)), 'the private key is in the session delta (as LuCI would stage it)');

	const diff = invoke(apply, 'diff', {}, A).data.changes;

	ok(!has(diff, key('k', 1)), 'diff never shows the private key');
	eq(filter(diff, (c) => c.option == 'private_key')[0].value, '(hidden)');
	eq(uniq(map(diff, (c) => c.label)), ['VPN server']);
	eq(sort(uniq(map(diff, (c) => c.config))), ['firewall', 'network']);

	r = call('status', {}, A);
	eq(r.data.server, { interface: 'wg0', enabled: false, up: false, port: 51820, address: '10.8.0.1', subnet: '10.8.0.0/24',
		wan_address: '203.0.113.7', public_key: 'P' + substr(key('k', 1), 1) });
	ok(!has(r.data, key('k', 1)), 'status never shows the private key');

	// Turning it on keeps the key: no second genkey.
	r = call('setServer', { enabled: true, endpoint: 'orbo-home.duckdns.org' }, A);
	eq(r.data.state, 'staged');
	eq(global.FAKE.keyseq, 1);
	eq(call('status', {}, A).data.server.endpoint, 'orbo-home.duckdns.org');
	eq(call('status').data.server, null, 'committed config unchanged');
});

test('setServer: validation stages nothing', () => {
	reset();

	const r = call('setServer', { enabled: true, port: 0, subnet: '192.168.1.0/24' }, A);

	eq(r.code, 2);
	eq(r.data.error.fields, { port: 'out-of-range', subnet: 'not-allowed' });
	eq(global.FAKE.delta, {});
	eq(global.FAKE.cmds ?? [], [], 'no key made for a refused change');
});

test('addPeer: one-time config, then only the public key', () => {
	reset();

	eq(call('addPeer', { name: 'Phone' }, A).data.error.fields, { server: 'not-found' });

	call('setServer', { enabled: true }, A);

	let r = call('addPeer', { name: "Sam's phone" }, A);

	eq(r.code, 0);
	eq(r.data.status.state, 'staged');
	eq(r.data.peer, { id: 'orbo_peer_1', name: "Sam's phone", address: '10.8.0.2', access: 'full', enabled: true,
		public_key: 'P' + substr(key('k', 2), 1), connected: false, rx_bytes: 0, tx_bytes: 0 });

	const conf = r.data.config;

	ok(index(conf, `PrivateKey = ${key('k', 2)}\n`) > 0, 'the device key, once');
	ok(index(conf, `PublicKey = P${substr(key('k', 1), 1)}\n`) > 0, 'the server public key');
	ok(index(conf, 'Endpoint = 203.0.113.7:51820\n') > 0, 'WAN address when no endpoint is set');
	ok(index(conf, 'AllowedIPs = 0.0.0.0/0, ::/0\n') > 0);
	ok(!has(global.FAKE.delta, key('k', 2)), 'the device private key is not kept');

	r = call('addPeer', { name: 'Travel laptop', access: 'lan' }, A);
	eq(r.data.peer.address, '10.8.0.3');
	ok(index(r.data.config, 'AllowedIPs = 10.8.0.0/24, 192.168.1.0/24\n') > 0, r.data.config);

	// Live data from `wg show all dump`.
	global.FAKE.wgdump = `wg0\t${key('k', 1)}\tP\t51820\toff\nwg0\tP${substr(key('k', 2), 1)}\t(none)\t198.51.100.4:6000\t10.8.0.2/32\t${global.FAKE.wall - 60}\t5000\t7000\toff\n`;

	const s = call('status', {}, A).data;

	eq(map(s.peers, (p) => [p.id, p.name, p.access, p.connected, p.rx_bytes]), [
		['orbo_peer_1', "Sam's phone", 'full', true, 5000],
		['orbo_peer_2', 'Travel laptop', 'lan', false, 0],
	]);
	eq(s.peers[0].remote, '198.51.100.4:6000');
	ok(!has(s, key('k', 1)) && !has(s, key('k', 2)), 'no private key in status');

	// Rename, access, remove.
	eq(call('updatePeer', { id: 'orbo_peer_2', name: 'Work laptop', access: 'full' }, A).data.state, 'staged');
	eq(map(call('status', {}, A).data.peers, (p) => [p.name, p.access]), [["Sam's phone", 'full'], ['Work laptop', 'full']]);
	eq(call('updatePeer', { id: 'nope', name: 'x' }, A).data.error.fields, { id: 'not-found' });
	eq(call('removePeer', { id: 'orbo_peer_1' }, A).data.state, 'staged');
	eq(map(call('status', {}, A).data.peers, (p) => p.id), ['orbo_peer_2']);
	eq(call('removePeer', { id: 'orbo_peer_1' }, A).code, 4);
});

test('renewPeer: a new key pair, the config once more, the old key replaced', () => {
	reset();

	eq(call('renewPeer', { id: 'orbo_peer_1' }, A).data.error.fields, { server: 'not-found' });

	call('setServer', { enabled: true, endpoint: 'orbo-home.duckdns.org' }, A);
	call('addPeer', { name: 'Travel laptop', access: 'lan' }, A);

	const old = 'P' + substr(key('k', 2), 1);

	eq(call('status', {}, A).data.peers[0].public_key, old);

	let r = call('renewPeer', { id: 'orbo_peer_1' }, A);

	eq(r.code, 0);
	eq(r.data.status.state, 'staged');
	eq(r.data.peer, { id: 'orbo_peer_1', name: 'Travel laptop', address: '10.8.0.2', access: 'lan', enabled: true,
		public_key: 'P' + substr(key('k', 3), 1), connected: false, rx_bytes: 0, tx_bytes: 0 });
	ok(index(r.data.config, `PrivateKey = ${key('k', 3)}\n`) > 0, 'the new device key, once');
	ok(index(r.data.config, 'Address = 10.8.0.2/32\n') > 0, 'same address');
	ok(index(r.data.config, 'Endpoint = orbo-home.duckdns.org:51820\n') > 0, 'the endpoint');
	ok(index(r.data.config, 'AllowedIPs = 10.8.0.0/24, 192.168.1.0/24\n') > 0, 'same access');
	ok(!has(global.FAKE.delta, key('k', 3)), 'the new device private key is not kept');

	const s = call('status', {}, A).data;

	eq(map(s.peers, (p) => [p.id, p.public_key]), [['orbo_peer_1', 'P' + substr(key('k', 3), 1)]]);
	ok(!has(s, old), 'the old public key is gone');
	eq(uniq(map(invoke(apply, 'diff', {}, A).data.changes, (c) => c.label)), ['VPN server']);

	r = call('renewPeer', { id: 'nope' }, A);
	eq([r.code, r.data.error.fields], [4, { id: 'not-found' }]);
});

test('addPeer: no endpoint and no WAN address', () => {
	reset();
	global.FAKE.dump = { interface: [] };
	call('setServer', { enabled: true }, A);
	eq(call('addPeer', { name: 'Phone' }, A).data.error.fields, { endpoint: 'required' });
});

test('clients: import, devices with kill switch, remove', () => {
	reset();

	let r = call('importClient', { name: 'Office VPN', config: 'nonsense' }, A);

	eq(r.code, 2);
	eq(r.data.error.fields, { config: 'bad-value', 'config.interface': 'required', 'config.peer': 'required' });

	r = call('importClient', { name: 'Office VPN', config: OFFICE, enabled: false }, A);
	eq(r.code, 0);
	eq(r.data.client, { id: 'orbo_vpnc1', name: 'Office VPN', enabled: false, up: false, endpoint: 'vpn.office.example:51820',
		addresses: ['10.66.0.7/32'], devices: [], connected: false, rx_bytes: 0, tx_bytes: 0 });
	eq(r.data.status.state, 'staged');
	ok(!has(r.data, key('c', 9)), 'the imported private key is not echoed');
	ok(!has(invoke(apply, 'diff', {}, A).data.changes, key('c', 9)), 'nor shown by diff');

	r = call('updateClient', { id: 'orbo_vpnc1', enabled: true, devices: [{ mac: 'f0:18:98:4c:9e:10', kill_switch: true }] }, A);
	eq(r.data.state, 'staged');

	const s = call('status', {}, A).data;

	eq(s.clients[0].devices, [{ mac: 'F0:18:98:4C:9E:10', ip: '192.168.1.23', kill_switch: true }], 'address from the DHCP lease');
	eq(s.clients[0].enabled, true);

	const fw = invoke(apply, 'diff', {}, A).data.changes;

	ok(length(filter(fw, (c) => c.section == 'orbo_vpnc1_kf018984c9e10' && c.option == 'src_mac')), 'kill switch rule staged');
	ok(length(filter(fw, (c) => c.section == 'orbo_vpnc1_tf018984c9e10' && c.option == 'lookup' && c.value == '1001')), 'policy rule staged');
	ok(length(filter(fw, (c) => c.section == 'orbo_pin_f018984c9e10')), 'address pinned');
	eq(uniq(map(filter(fw, (c) => c.config != 'orbo' || true), (c) => c.label)), ['VPN client']);

	eq(call('updateClient', { id: 'orbo_vpnc1', devices: [{ mac: 'aa:bb:cc:dd:ee:ff' }] }, A).data.error.fields, { 'devices.0.ip': 'required' });
	eq(call('updateClient', { id: 'x' }, A).data.error.fields, { id: 'not-found' });

	// #245: the client was only staged, so removing it cancels its sections out: nothing left.
	eq(call('removeClient', { id: 'orbo_vpnc1' }, A).data.state, 'idle');
	eq(call('status', {}, A).data.clients, []);
});

test('conflict while a change set waits for confirmation', () => {
	reset();
	call('setServer', { enabled: true }, A);
	eq(invoke(apply, 'apply', {}, A).data.state, 'confirming');

	const r = call('setServer', { enabled: true, port: 51821 }, A);

	eq([r.code, r.data.error.kind], [9, 'conflict']);
});

done();
