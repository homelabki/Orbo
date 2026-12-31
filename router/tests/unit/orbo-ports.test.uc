// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives router/ucode/orbo-ports.uc against the fake rpcd (stubs/fakerpcd.uc), with the real
// orbo.apply plugin behind it: list (board, sysfs, FDB, "You are here"), getRoles and setRoles
// staging through orbo.apply (labels, validation, conflicts, round trip through the session delta).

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
const SYS = '/sys/class/net';

const BOARD = {
	model: { id: 'example,dsa5', name: 'Example DSA5' },
	network: { lan: { ports: ['lan1', 'lan2', 'lan3', 'lan4'], protocol: 'static' }, wan: { device: 'wan', protocol: 'dhcp' } },
};

/** struct __fdb_entry */
function fdb(mac, port, local) {
	let s = '';

	for (let b in split(mac, ':'))
		s += chr(hex(b));

	return s + chr(port, local ? 1 : 0, 0, 0, 0, 0, 0, 0, 0, 0);
}

function router() {
	const F = make();

	F.committed = {
		network: {
			loopback: { '.type': 'interface', device: 'lo', proto: 'static' },
			cfg030f15: { '.type': 'device', name: 'br-lan', type: 'bridge', ports: ['lan1', 'lan2', 'lan3', 'lan4'] },
			lan: { '.type': 'interface', device: 'br-lan', proto: 'static', ipaddr: '192.168.1.1', netmask: '255.255.255.0' },
			wan: { '.type': 'interface', device: 'wan', proto: 'dhcp' },
			wan6: { '.type': 'interface', device: 'wan', proto: 'dhcpv6' },
		},
		dhcp: {
			cfg01411c: { '.type': 'dnsmasq' },
			lan: { '.type': 'dhcp', interface: 'lan', start: '100', limit: '150', leasetime: '12h' },
		},
		firewall: {
			cfg01e63d: { '.type': 'defaults' },
			cfg02dc81: { '.type': 'zone', name: 'lan', network: ['lan'] },
			cfg03dc81: { '.type': 'zone', name: 'wan', network: ['wan', 'wan6'] },
		},
		orbo: {
			main: { '.type': 'orbo' },
			port_wan: { '.type': 'port', label: '1', name: 'Fiber ONT' },
			port_lan1: { '.type': 'port', label: '2' },
		},
	};
	F.uciconf = {
		uhttpd: { orbo: { '.type': 'uhttpd', listen_http: ['0.0.0.0:8888', '[::]:8888'], listen_https: ['0.0.0.0:8889'] } },
		dhcp: { cfg01411c: { '.type': 'dnsmasq', leasefile: '/tmp/dhcp.leases' } },
	};
	F.dump = { interface: [] };
	F.files['/etc/board.json'] = sprintf('%J', BOARD);

	// Link state: wan 1G, lan2 2.5G, lan1/lan3/lan4 unplugged.
	for (let d, l in { wan: ['1', '1000', 'full'], lan1: ['0', '-1', 'unknown'], lan2: ['1', '2500', 'full'], lan3: ['1', '100', 'half'] }) {
		F.files[`${SYS}/${d}/carrier`] = l[0] + '\n';
		F.files[`${SYS}/${d}/speed`] = l[1] + '\n';
		F.files[`${SYS}/${d}/duplex`] = l[2] + '\n';
	}

	F.listings = { [`${SYS}/br-lan/brif`]: ['lan1', 'lan2', 'lan3', 'lan4'] };

	for (let i, d in ['lan1', 'lan2', 'lan3', 'lan4'])
		F.files[`${SYS}/br-lan/brif/${d}/port_no`] = sprintf('0x%x\n', i + 1);

	// lan2: the NAS (the browser), lan3: a switch with three devices.
	F.files[`${SYS}/br-lan/brforward`] = fdb('e4:5f:01:a3:f0:10', 1, true) + fdb('aa:bb:cc:00:00:01', 2, false) +
		fdb('aa:bb:cc:00:00:02', 3, false) + fdb('aa:bb:cc:00:00:03', 3, false) + fdb('aa:bb:cc:00:00:04', 3, false);
	F.files['/proc/net/arp'] = join('\n', [
		'IP address       HW type     Flags       HW address            Mask     Device',
		'192.168.1.100    0x1         0x2         aa:bb:cc:00:00:01     *        br-lan',
		'192.168.1.101    0x1         0x2         aa:bb:cc:00:00:02     *        br-lan',
		'203.0.113.1      0x1         0x2         aa:bb:cc:00:00:09     *        wan',
		'',
	]);
	// The browser at 192.168.1.100 on 8888, an SSH session from 192.168.1.101.
	F.files['/proc/net/tcp'] = join('\n', [
		'  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode',
		'   0: 00000000:22B8 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 1001 1',
		'   1: 0101A8C0:22B8 6401A8C0:C350 01 00000000:00000000 00:00000000 00000000     0        0 2001 1',
		'   2: 0101A8C0:0016 6501A8C0:C351 01 00000000:00000000 00:00000000 00000000     0        0 2002 1',
		'',
	]);
	F.files['/tmp/dhcp.leases'] = '1795350000 aa:bb:cc:00:00:01 192.168.1.100 nas *\n';

	return F;
}

global.FAKE = router();

const dir = sourcepath(0, true) + '/../../ucode/';
const apply = loadfile(dir + 'orbo-apply.uc')()['orbo.apply'];
const api = loadfile(dir + 'orbo-ports.uc')()['orbo.ports'];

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

const ROLES = { wan: 'wan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' };

test('signature', () => {
	eq(sort(keys(api)), ['getRoles', 'health', 'list', 'resetHealth', 'setRoles']);
	eq(api.setRoles.args, { roles: {}, /* TV box port (#425) */ tv: {} });
});

test('list: panel order, labels, link, devices behind, You are here', () => {
	reset();

	const r = call('list', {}, A);

	eq(r.code, 0);
	eq(r.data.ports, [
		{ device: 'wan', label: '1', index: 0, role: 'wan', suggested: 'wan', carrier: true, devices: 1, is_request_port: false, name: 'Fiber ONT', speed: 1000, duplex: 'full' },
		{ device: 'lan1', label: '2', index: 1, role: 'lan', suggested: 'lan', carrier: false, devices: 0, is_request_port: false },
		{ device: 'lan2', label: 'LAN 2', index: 2, role: 'lan', suggested: 'lan', carrier: true, devices: 1, is_request_port: true, name: 'nas', speed: 2500, duplex: 'full' },
		{ device: 'lan3', label: 'LAN 3', index: 3, role: 'lan', suggested: 'lan', carrier: true, devices: 3, is_request_port: false, speed: 100, duplex: 'half' },
		{ device: 'lan4', label: 'LAN 4', index: 4, role: 'lan', suggested: 'lan', carrier: false, devices: 0, is_request_port: false },
	]);
});

test('list: no port when the peer cannot be resolved', () => {
	reset();
	global.FAKE.files['/proc/net/arp'] = 'IP address       HW type     Flags       HW address            Mask     Device\n';

	ok(!length(filter(call('list', {}, A).data.ports, (p) => p.is_request_port)));
});

test('list and getRoles without board.json or orbo config', () => {
	reset();
	delete global.FAKE.committed.orbo;

	eq(call('list', {}, A).data.ports[2].label, 'LAN 2');

	delete global.FAKE.files['/etc/board.json'];

	eq(call('list', {}, A).data, { ports: [] });
	eq(call('getRoles', {}, A).data, { roles: {}, suggested: {} });
});

test('list: the user order from orbo.main.port_order (#212), staged in the session first', () => {
	reset();
	global.FAKE.committed.orbo.main = { '.type': 'orbo', '.name': 'main', port_order: ['lan3', 'gone', 'wan'] };

	const devs = (sid) => map(call('list', {}, sid).data.ports, (p) => [p.device, p.index]);

	eq(devs(A), [['lan3', 0], ['wan', 1], ['lan1', 2], ['lan2', 3], ['lan4', 4]]);
	eq(call('list', {}, A).data.ports[1].label, '1', 'labels follow their port');

	const order = ['lan1', 'lan2', 'lan3', 'lan4', 'wan'];

	eq(invoke(apply, 'stage', { ops: [{ op: 'set', config: 'orbo', section: 'main', values: { port_order: order } }], label: 'Port order' }, A).data.state, 'staged');
	eq(map(devs(A), (x) => x[0]), order, 'this session sees its staged order');
	eq(map(devs(), (x) => x[0]), ['lan3', 'wan', 'lan1', 'lan2', 'lan4'], 'without a session: committed order');
});

test('getRoles', () => {
	reset();
	eq(call('getRoles', {}, A), { code: 0, data: { roles: ROLES, suggested: ROLES } });
	eq(call('getRoles').data.roles, ROLES, 'without a session: committed config');
});

test('setRoles: needs a session, validates, stages nothing on error', () => {
	reset();

	eq(call('setRoles', { roles: ROLES }).data.error.fields, { ubus_rpc_session: 'required' });

	let r = call('setRoles', { roles: { ...ROLES, lan9: 'lan', lan1: 'dmz', wan: 'lan' } }, A);

	eq(r.code, 2);
	eq(r.data.error, { kind: 'invalid', message: 'invalid port roles, nothing was staged',
		fields: { 'roles.lan1': 'bad-value', 'roles.lan9': 'not-found', roles: 'no-wan' } });

	r = call('setRoles', { roles: { ...ROLES, lan2: 'off' } }, A);
	eq(r.data.error.fields, { roles: 'request-port' }, 'the browser port cannot be turned off');

	eq(call('setRoles', { roles: 'wan' }, A).data.error.fields, { roles: 'required' });
	eq(global.FAKE.delta, {}, 'nothing staged');
});

test('setRoles: unchanged roles stage nothing', () => {
	reset();
	eq(call('setRoles', { roles: ROLES }, A), { code: 0, data: { state: 'idle', changes: 0, checks: [] } });
	ok(!('uci.set' in global.FAKE.log) && !('uci.add' in global.FAKE.log));
});

test('setRoles: stages through orbo.apply with the label, round-trips through getRoles', () => {
	reset();

	const roles = { wan: 'lan', lan1: 'wan', lan2: 'lan', lan3: 'guest', lan4: 'off' };
	const r = call('setRoles', { roles }, A);

	eq(r.code, 0);
	eq(r.data.state, 'staged');
	ok(r.data.changes > 10, 'network, dhcp and firewall changes');
	ok('orbo.apply.stage' in global.FAKE.log, 'went through orbo.apply stage');

	eq(call('getRoles', {}, A).data.roles, roles, 'caller sees the staged roles');
	eq(call('getRoles').data.roles, ROLES, 'committed config unchanged');
	eq(map(call('list', {}, A).data.ports, (p) => p.role), ['lan', 'wan', 'lan', 'guest', 'off']);

	const diff = invoke(apply, 'diff', {}, A).data.changes;

	eq(sort(uniq(map(diff, (c) => c.config))), ['dhcp', 'firewall', 'network']);
	eq(uniq(map(diff, (c) => c.label)), ['Port roles']);

	// Same roles again: nothing more to stage.
	const n = r.data.changes;

	eq(call('setRoles', { roles }, A).data.changes, n);

	// Back to the original roles: the session delta reads as the original roles again.
	eq(call('setRoles', { roles: ROLES }, A).data.state, 'staged');
	eq(call('getRoles', {}, A).data.roles, ROLES);
});

test('setRoles: conflict while a change set waits for confirmation', () => {
	reset();
	call('setRoles', { roles: { ...ROLES, lan4: 'iot' } }, A);
	eq(invoke(apply, 'apply', {}, A).data.state, 'confirming');

	const r = call('setRoles', { roles: { ...ROLES, lan4: 'guest' } }, A);

	eq([r.code, r.data.error.kind], [9, 'conflict']);
});

/* ── repeater mode (#182): no wan port with a Wi-Fi uplink ──────────── */

/** Section values the session sees (committed + staged), as rpcd's `uci get`. */
function view(config) {
	let out = null;

	global.FAKE.defer('uci', 'get', { config, ubus_rpc_session: A }, (rc, d) => { out = d?.values; });
	global.FAKE.flush();

	return out;
}

const WWAN_OPS = [
	{ op: 'add', config: 'wireless', type: 'wifi-iface', name: 'wwan', values: { device: 'radio0', mode: 'sta', network: 'wwan', ssid: 'Upstairs', encryption: 'psk2', key: 'upstairs-pass' } },
	{ op: 'add', config: 'network', type: 'interface', name: 'wwan', values: { proto: 'dhcp', metric: '30' } },
	{ op: 'add', config: 'firewall', type: 'zone', name: 'orbo_wwan', values: { name: 'wwan', network: ['wwan'], input: 'REJECT', output: 'ACCEPT', forward: 'REJECT', masq: '1', mtu_fix: '1' } },
	{ op: 'add', config: 'firewall', type: 'forwarding', name: 'orbo_lan_wwan', values: { src: 'lan', dest: 'wwan' } },
];

const REPEATER = { wan: 'lan', lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' };

function with_mwan3() {
	reset();
	global.FAKE.committed.wireless = {
		radio0: { '.type': 'wifi-device', type: 'mac80211', band: '2g' },
		default_radio0: { '.type': 'wifi-iface', device: 'radio0', mode: 'ap', network: 'lan', ssid: 'Home' },
	};
	global.FAKE.committed.mwan3 = {
		globals: { '.type': 'globals', mmx_mask: '0x3F00' },
		wan: { '.type': 'interface', enabled: '1', family: 'ipv4', track_ip: ['1.1.1.1'], reliability: '1' },
		wan_m1_w3: { '.type': 'member', interface: 'wan', metric: '1', weight: '3' },
		wan_only: { '.type': 'policy', use_member: ['wan_m1_w3'] },
		default_rule_v4: { '.type': 'rule', dest_ip: '0.0.0.0/0', use_policy: 'wan_only', family: 'ipv4' },
	};
}

test('setRoles: no wan port is refused without a Wi-Fi uplink', () => {
	with_mwan3();

	const r = call('setRoles', { roles: REPEATER }, A);

	eq([r.code, r.data.error.fields], [2, { roles: 'no-wan' }]);
	eq(global.FAKE.delta, {}, 'nothing staged');
});

test('setRoles: no wan port with a Wi-Fi uplink staged in the session (repeater mode)', () => {
	with_mwan3();
	eq(invoke(apply, 'stage', { ops: WWAN_OPS, label: 'Repeater mode: internet from Upstairs' }, A).data.state, 'staged');

	const r = call('setRoles', { roles: REPEATER }, A);

	eq([r.code, r.data.state], [0, 'staged']);
	eq(call('getRoles', {}, A).data.roles, REPEATER, 'the Internet port is a LAN port');

	const n = view('network');

	eq([n.wan.disabled, n.wan6.device], ['1', '@wan']);
	ok('wan' in n.cfg030f15.ports, 'the old Internet port joins br-lan');

	// mwan3 like the wizard's wwan mode: wan disabled, policy `single` on the Wi-Fi uplink.
	const m = view('mwan3');

	eq(m.wan.enabled, '0');
	eq([m.wwan['.type'], m.wwan.enabled], ['interface', '1']);
	eq([m.wwan_m1_w1.interface, m.single.use_member, m.single.last_resort], ['wwan', ['wwan_m1_w1'], 'default']);
	eq(m.default_rule_v4.use_policy, 'single');

	const labels = uniq(map(invoke(apply, 'diff', {}, A).data.changes, (c) => c.label));

	eq(labels, ['Repeater mode: internet from Upstairs', 'Port roles'], 'one session, two labelled change sets');

	// The way back: a port gets the Internet role again, mwan3 follows it.
	const back = { ...REPEATER, wan: 'wan' };

	eq(call('setRoles', { roles: back }, A).data.state, 'staged');
	eq(call('getRoles', {}, A).data.roles, back);

	const n2 = view('network'), m2 = view('mwan3');

	eq([n2.wan.disabled, n2.wan6.device], [null, '@wan']);
	eq([m2.wan.enabled, m2.wwan.enabled, m2.default_rule_v4.use_policy, m2.single.use_member], ['1', '0', 'single', ['wan_m1_w1']], 'policy back on wan');
});

test('setRoles: no wan port with a committed Wi-Fi uplink, no mwan3', () => {
	reset();
	global.FAKE.committed.wireless = { wwan: { '.type': 'wifi-iface', device: 'radio0', mode: 'sta', network: 'wwan', ssid: 'Up' } };
	global.FAKE.committed.network.wwan = { '.type': 'interface', proto: 'dhcp', metric: '30' };

	eq(call('setRoles', { roles: REPEATER }, A).data.state, 'staged');
	eq(view('mwan3'), null, 'mwan3 not installed: nothing to do');

	// A disabled Wi-Fi uplink does not count.
	reset();
	global.FAKE.committed.wireless = { wwan: { '.type': 'wifi-iface', device: 'radio0', mode: 'sta', network: 'wwan', ssid: 'Up', disabled: '1' } };
	global.FAKE.committed.network.wwan = { '.type': 'interface', proto: 'dhcp', metric: '30' };
	eq(call('setRoles', { roles: REPEATER }, A).data.error.fields, { roles: 'no-wan' });

	// The request-port guard stays: the browser's port cannot be turned off.
	reset();
	global.FAKE.committed.wireless = { wwan: { '.type': 'wifi-iface', device: 'radio0', mode: 'sta', network: 'wwan', ssid: 'Up' } };
	global.FAKE.committed.network.wwan = { '.type': 'interface', proto: 'dhcp', metric: '30' };
	eq(call('setRoles', { roles: { ...REPEATER, lan2: 'off' } }, A).data.error.fields, { roles: 'request-port' });
});

/* ── switch mode (#401): the Realtek layout ──────────────────────────── */

function as_switch() {
	reset();

	const F = global.FAKE;

	F.committed.network = {
		switch: { '.type': 'device', name: 'switch', type: 'bridge' },
		lan_vlan: { '.type': 'bridge-vlan', device: 'switch', vlan: '1', ports: 'lan1 lan2 lan3 lan4' },
		lan: { '.type': 'interface', device: 'switch.1', proto: 'static', ipaddr: '192.168.254.1/24' },
		satellite: { '.type': 'interface', device: 'switch.1', proto: 'dhcp' },
	};
	F.committed.dhcp = {};
	F.committed.firewall = {};
	F.committed.orbo.mesh = { '.type': 'mesh', role: 'switch' };
	F.files['/etc/board.json'] = sprintf('%J', { network: { lan: BOARD.network.lan } });
	F.listings = { [`${SYS}/switch/brif`]: ['lan1', 'lan2', 'lan3', 'lan4'] };

	for (let i, d in ['lan1', 'lan2', 'lan3', 'lan4'])
		F.files[`${SYS}/switch/brif/${d}/port_no`] = sprintf('0x%x\n', i + 1);

	F.files[`${SYS}/switch/brforward`] = F.files[`${SYS}/br-lan/brforward`];
	F.files['/proc/net/arp'] = replace(F.files['/proc/net/arp'], /br-lan/g, 'switch.1');
	F.files[`${SYS}/lan2/statistics/rx_bytes`] = '1200\n';
	F.files[`${SYS}/lan2/statistics/tx_bytes`] = '3400\n';
	// The main router is behind lan3, the browser on lan2.
	F.objects['network.interface.satellite.status'] = () => ({ up: true, route: [{ target: '0.0.0.0', mask: 0, nexthop: '192.168.1.101' }] });

	return F;
}

test('switch: list says who is where, the uplink and the counters', () => {
	as_switch();

	const p = call('list', {}, A).data.ports;

	eq(map(p, (x) => [x.device, x.role, x.suggested, x.is_request_port, x.uplink]), [
		['lan1', 'lan', 'lan', false, null], ['lan2', 'lan', 'lan', true, null], ['lan3', 'lan', 'lan', false, true], ['lan4', 'lan', 'lan', false, null],
	]);
	eq([p[1].rx_bytes, p[1].tx_bytes], [1200, 3400]);
	eq(call('getRoles').data.suggested, { lan1: 'lan', lan2: 'lan', lan3: 'lan', lan4: 'lan' });
});

test('switch: setRoles stages VLANs only, on the bridge there is', () => {
	as_switch();

	const roles = { lan1: 'guest', lan2: 'lan', lan3: 'trunk', lan4: 'off' };
	const r = call('setRoles', { roles }, A);

	eq(r.data.state, 'staged');
	eq(call('getRoles', {}, A).data.roles, roles);

	const net = view('network');

	eq(sort(keys(net)), ['lan', 'lan_vlan', 'orbo_port_lan4', 'orbo_vlan_guest', 'orbo_vlan_iot', 'satellite', 'switch']);
	eq(net.orbo_vlan_guest.ports, ['lan1:u*', 'lan3:t']);
	eq(net.lan.device, 'switch.1');
	eq([length(view('dhcp') ?? {}), length(view('firewall') ?? {})], [0, 0]);
});

test('switch: the own port, or the uplink of a caller on another network, is never turned off', () => {
	const F = as_switch();
	const roles = { lan1: 'lan', lan2: 'off', lan3: 'lan', lan4: 'lan' };

	eq(call('setRoles', { roles }, A).data.error.fields, { roles: 'request-port' });
	F.files['/proc/net/tcp'] = replace(F.files['/proc/net/tcp'], '6401A8C0', '6407A8C0');
	eq(call('setRoles', { roles: { ...roles, lan2: 'lan', lan3: 'off' } }, A).data.error.fields, { roles: 'request-port' });
	eq(call('setRoles', { roles: { ...roles, lan2: 'lan', lan3: 'wan' } }, A).data.error.fields, { 'roles.lan3': 'bad-value' });
	eq(call('setRoles', { roles }, A).data.state, 'staged');
});

/* ── TV box port (#425) ──────────────────────────────────────────────── */

test('TV port: offered with the provider of the line, staged with the serial number, taken back', () => {
	reset();

	const roles = { ...ROLES, lan4: 'tv' };

	eq(call('setRoles', { roles }, A).data.error.fields, { 'roles.lan4': 'no-tv' });

	global.FAKE.committed.orbo.provider_wan = { '.type': 'provider', provider: 'orange', login: 'fti/test' };
	global.FAKE.committed.network.wan.device = 'wan.832';
	eq(call('getRoles', {}, A).data.tv, { provider: 'orange', uplink: 'wan', serial: '', installed: false });
	eq(call('setRoles', { roles, tv: { serial: 'a b' } }, A).data.error.fields, { 'tv.serial': 'bad-value' });

	eq(call('setRoles', { roles, tv: { serial: 'TEST00000000001' } }, A).data.state, 'staged');
	eq(call('getRoles', {}, A).data.roles, roles);
	eq(call('getRoles', {}, A).data.tv.serial, 'TEST00000000001');
	eq([view('network').orbo_tv_dev.name, view('network').orbo_tv_br.ports], ['wan.840', ['lan4']]);

	eq(call('setRoles', { roles: ROLES }, A).data.state, 'idle', 'nothing left to apply');
});

done();
