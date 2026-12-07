// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// The client inventory: router/lib/orbo/clients.uc (parsers, merge, change sets, magic packet),
// the generated OUI table, and router/ucode/orbo-clients.uc driven against the fake rpcd, with the
// real orbo-apply.uc behind `orbo.apply stage` so staged changes land in the caller's session.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as C from 'orbo.clients';
import OUI from 'orbo.oui';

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

const IPAD = '3C:22:FB:90:11:AE', NAS = '00:11:32:8E:4F:02', LAPTOP = 'F0:18:98:4C:9E:10';
const OLD = '60:D2:62:7A:13:C4', PHONE = '9A:2E:A1:05:6B:D2', ESP = '24:6F:28:3F:2A:9B';
const ROUTER = 'A0:40:A0:00:00:01';

/* ── fixtures ────────────────────────────────────────────────────────── */

function fdb_entry(mac, port, local) {
	let s = '';

	for (let h in split(mac, ':'))
		s += chr(hex(h));

	return s + chr(port & 255) + chr(local ? 1 : 0) + chr(0, 0, 0, 0) + chr(port >> 8) + chr(0, 0, 0);
}

const DUMP = {
	interface: [
		{ interface: 'loopback', up: true, proto: 'static', l3_device: 'lo', 'ipv4-address': [{ address: '127.0.0.1', mask: 8 }], route: [] },
		{ interface: 'lan', up: true, proto: 'static', l3_device: 'br-lan', 'ipv4-address': [{ address: '192.168.1.1', mask: 24 }], route: [] },
		{ interface: 'guest', up: true, proto: 'static', l3_device: 'br-guest', 'ipv4-address': [{ address: '192.168.40.1', mask: 24 }], route: [] },
		{ interface: 'wan', up: true, proto: 'dhcp', l3_device: 'wan', 'ipv4-address': [{ address: '203.0.113.7', mask: 24 }],
			route: [{ target: '0.0.0.0', mask: 0, nexthop: '203.0.113.1' }] },
	],
};

const WIRELESS = {
	radio0: { config: { band: '2g' }, interfaces: [
		{ section: 'default_radio0', ifname: 'phy0-ap0', config: { mode: 'ap', ssid: 'Home', network: ['lan'] } },
		{ section: 'guest_radio0', ifname: 'phy0-ap1', config: { mode: 'ap', ssid: 'Home Guest', network: ['guest'] } },
	] },
	radio1: { config: { band: '5g' }, interfaces: [
		{ section: 'default_radio1', ifname: 'phy1-ap0', config: { mode: 'ap', ssid: 'Home', network: ['lan'] } },
	] },
};

const DEVICES = {
	'br-lan': { type: 'bridge', up: true, macaddr: lc(ROUTER), 'bridge-members': ['lan1', 'lan2', 'phy0-ap0', 'phy1-ap0'] },
	'br-guest': { type: 'bridge', up: true, macaddr: lc(ROUTER), 'bridge-members': ['phy0-ap1'] },
	lan1: { type: 'Network device', up: true, macaddr: lc(ROUTER) },
	wan: { type: 'Network device', up: true, macaddr: 'a0:40:a0:00:00:02' },
};

const STATIONS = {
	'phy1-ap0': [{ mac: LAPTOP, signal: -47, noise: -92, inactive: 10, connected_time: 3600,
		rx: { rate: 864800, packets: 10, bytes: 1000 }, tx: { rate: 1200900, packets: 20, bytes: 5000 } },
		{ mac: IPAD, signal: -63, inactive: 20, connected_time: 600,
			rx: { rate: 433300, packets: 5, bytes: 200 }, tx: { rate: 390000, packets: 6, bytes: 300 } }],
	'phy0-ap1': [{ mac: PHONE, signal: -60, inactive: 100, connected_time: 120, rx: { rate: 72000, packets: 1 }, tx: { rate: 86000, packets: 1 } }],
	'phy0-ap0': [],
};

const LEASES = {
	dhcp_leases: [
		{ expires: 40000, hostname: 'Kids-iPad', macaddr: lc(IPAD), ipaddr: '192.168.1.57' },
		{ expires: 30000, hostname: 'nas', macaddr: lc(NAS), ipaddr: '192.168.1.10' },
		{ expires: 20000, hostname: 'Work-MacBook-Pro', macaddr: lc(LAPTOP), ipaddr: '192.168.1.23' },
		{ expires: 7000, hostname: 'Galaxy-S24', macaddr: lc(PHONE), ipaddr: '192.168.40.101' },
	],
	dhcp6_leases: [{ expires: 40000, hostname: 'Kids-iPad', macaddr: lc(IPAD), ip6addr: 'fd00::57' }],
};

const HINTS = {};

HINTS[lc(ESP)] = { name: 'ESP-3F2A', ipaddrs: ['192.168.1.44'] };
HINTS[lc(IPAD)] = { ip6addrs: ['fd00::57', 'fe80::1'] };

const UCI = {
	dhcp: {
		lan: { '.type': 'dhcp', interface: 'lan' },
		cfg01: { '.type': 'host', name: 'nas', mac: NAS, ip: '192.168.1.10' },
	},
	firewall: {
		cfg_zone_lan: { '.type': 'zone', name: 'lan', network: ['lan'] },
		cfg_zone_wan: { '.type': 'zone', name: 'wan', network: ['wan', 'wan6'] },
		cfg_old: { '.type': 'rule', name: 'Block Old tablet', src: 'lan', dest: 'wan', src_mac: OLD, target: 'REJECT' },
		cfg_kids: { '.type': 'rule', name: 'Kids nights', src: 'lan', dest: 'wan', src_mac: [IPAD], weekdays: 'Sun Mon', start_time: '21:00:00', target: 'REJECT' },
	},
};

let apply_api = null;

function router() {
	const F = make();

	F.uciconf = json(sprintf('%J', UCI));
	F.committed = { dhcp: {}, firewall: {} };

	// What rpcd's `uci get` sees matches the cursor's view (#245: staging compares against it).
	for (let c, secs in F.uciconf)
		for (let n, sec in secs)
			F.committed[c][n] = { ...sec };

	F.dump = DUMP;
	F.services = {};
	F.wireless = WIRELESS;
	F.objects = {
		'network.device.status': () => DEVICES,
	};
	F.files['/proc/net/arp'] = join('\n', [
		'IP address       HW type     Flags       HW address            Mask     Device',
		'192.168.1.57     0x1         0x2         3c:22:fb:90:11:ae     *        br-lan',
		'192.168.1.10     0x1         0x2         00:11:32:8e:4f:02     *        br-lan',
		'192.168.1.88     0x1         0x2         60:d2:62:7a:13:c4     *        br-lan',
		'192.168.1.44     0x1         0x2         24:6f:28:3f:2a:9b     *        br-lan',
		'192.168.1.99     0x1         0x0         00:00:00:00:00:00     *        br-lan',
		'203.0.113.1      0x1         0x2         00:00:5e:00:01:01     *        wan',
	]) + '\n';
	F.dirs = { '/sys/class/net/br-lan/brif': ['lan1', 'lan2', 'phy0-ap0', 'phy1-ap0'], '/sys/class/net/br-guest/brif': ['phy0-ap1'] };

	const ports = { lan1: 1, lan2: 2, 'phy0-ap0': 3, 'phy1-ap0': 4 };

	for (let p, n in ports)
		F.files[`/sys/class/net/br-lan/brif/${p}/port_no`] = sprintf('0x%x\n', n);

	F.files['/sys/class/net/br-guest/brif/phy0-ap1/port_no'] = '0x1\n';
	// The old tablet's ARP entry is stale: it is not in the forwarding database any more.
	F.files['/sys/class/net/br-lan/brforward'] = fdb_entry(ROUTER, 1, true) + fdb_entry(NAS, 2, false) +
		fdb_entry(LAPTOP, 4, false) + fdb_entry(IPAD, 4, false) + fdb_entry(ESP, 3, false);
	F.files['/sys/class/net/br-guest/brforward'] = fdb_entry(PHONE, 1, false);
	F.deferred = {
		'luci-rpc': (method, args, cb) => cb(0, method == 'getDHCPLeases' ? LEASES : HINTS),
		'iwinfo': (method, args, cb) => cb(0, { results: STATIONS[args.device] ?? [] }),
		// access points (#346): no other Orbo announced.
		'umdns': (method, args, cb) => cb(0, {}),
		'orbo.apply': (method, args, cb) => {
			const req = { args, reply: (data, code) => cb(code ?? 0, data), defer: () => 'deferred' };
			const ret = apply_api[method].call(req);

			if (type(ret) == 'object')
				cb(0, ret);
		},
	};

	return F;
}

global.FAKE = router();

const dir = sourcepath(0, true) + '/../../ucode';
apply_api = loadfile(dir + '/orbo-apply.uc')()['orbo.apply'];
const api = loadfile(dir + '/orbo-clients.uc')()['orbo.clients'];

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

function client(list, mac) {
	return filter(list, (c) => c.mac == mac)[0];
}

/* ── helpers ─────────────────────────────────────────────────────────── */

test('MAC and IPv4 helpers', () => {
	eq(C.norm_mac('3c-22-fb-90-11-ae'), IPAD);
	eq(C.norm_mac('3c22.fb90.11ae'), IPAD);
	eq(C.norm_mac('00:00:00:00:00:00'), null);
	eq(C.norm_mac('3C:22:FB:90:11'), null);
	eq(C.norm_mac(42), null);
	eq(C.mac12(IPAD), '3c22fb9011ae');
	ok(C.is_random(PHONE), '9A has the local bit');
	ok(!C.is_random(IPAD));
	eq(C.ip4('192.168.1.57'), 0xc0a80139);
	eq(C.ip4('192.168.1.256'), null);
	eq(C.ip4('192.168.01.5'), null, 'no leading zeros');
	eq(C.ip4_str(0xc0a80139), '192.168.1.57');
	ok(C.in_subnet('192.168.1.200', '192.168.1.1', 24));
	ok(!C.in_subnet('192.168.2.1', '192.168.1.1', 24));
	eq(C.broadcast('192.168.1.1', 24), '192.168.1.255');
	eq(C.broadcast('10.0.0.1', 8), '10.255.255.255');
	eq(C.dns_name("Sam's iPhone"), 'Sam-s-iPhone');
	eq(C.dns_name('  '), null);
});

test('OUI table: generated, small, decodes to known vendors', () => {
	const t = C.oui_decode(OUI);
	let n = 0, size = 0;

	for (let v in t)
		n += length(v.prefixes);

	for (let l in OUI)
		size += length(l);

	ok(length(t) > 100, 'more than 100 vendors');
	ok(n > 10000, 'more than 10,000 prefixes');
	ok(size < 60 * 1024, 'under 60 KB');

	for (let v in t)
		for (let i = 1; i < length(v.prefixes); i++)
			if (v.prefixes[i] <= v.prefixes[i - 1])
				die(`${v.name}: prefixes not sorted`);

	eq(C.vendor(t, IPAD), 'Apple');
	eq(C.vendor(t, LAPTOP), 'Apple');
	eq(C.vendor(t, NAS), 'Synology');
	eq(C.vendor(t, ESP), 'Espressif');
	eq(C.vendor(t, '8C:79:F5:1A:22:41'), 'Samsung');
	eq(C.vendor(t, '7C:ED:8D:4A:77:10'), 'Microsoft');
	// access points (#346): makers of dedicated APs.
	eq(C.vendor(t, '78:8A:20:00:00:01'), 'Ubiquiti');
	eq(C.vendor(t, '1C:98:EC:00:00:01'), 'HPE Aruba');
	eq(C.vendor(t, 'D4:BD:4F:00:00:01'), 'Ruckus');
	eq(C.vendor(t, '88:DC:96:00:00:01'), 'EnGenius');
	eq(C.vendor(t, 'FC:11:65:00:00:01'), 'Cambium');
	eq(C.vendor(t, PHONE), null, 'random MACs have no vendor');
	eq(C.vendor(t, '00:00:5E:00:01:01'), null, 'IANA is not in the table');
});

test('parsers: ARP, dnsmasq leases, bridge FDB', () => {
	const arp = C.parse_arp(router().files['/proc/net/arp']);

	eq(length(arp), 5, 'all-zero MAC skipped');
	eq(arp[0], { ip: '192.168.1.57', mac: IPAD, device: 'br-lan', complete: true });
	eq(C.parse_leases('1795350000 3c:22:fb:90:11:ae 192.168.1.57 Kids-iPad 01:3c\n0 00:11:32:8e:4f:02 192.168.1.10 * *\nduid 00:01\n'), [
		{ expires: 1795350000, mac: IPAD, ip: '192.168.1.57', hostname: 'Kids-iPad' },
		{ expires: 0, mac: NAS, ip: '192.168.1.10', hostname: null },
	]);

	const fdb = C.parse_fdb(fdb_entry(NAS, 2, false) + fdb_entry(ROUTER, 1, true) + fdb_entry(ESP, 0x102, false) + fdb_entry(NAS, 7, true));

	eq(fdb[ESP], { port: 0x102, local: false }, 'port_hi counts');
	eq(fdb[NAS], { port: 2, local: false }, 'a non-local entry wins');
	eq(fdb[ROUTER], { port: 1, local: true });
	eq(C.parse_fdb(null), {});
});

test('rules: blocks, schedules are not blocks, limits', () => {
	const b = C.block_rules(UCI.firewall);

	eq(keys(b), [OLD]);
	eq(b[OLD], [{ section: 'cfg_old', macs: [OLD] }]);
	eq(C.wan_zone(UCI.firewall), 'wan');
	eq(C.limit_includes({ orbo_limit_3c22fb9011ae: { '.type': 'include', path: '/etc/orbo/limits/3c22fb9011ae-c0a80139-20000-5000.nft' } }),
		{ '3c22fb9011ae': { section: 'orbo_limit_3c22fb9011ae', down: 20000, up: 5000 } });
});

/* ── merge ───────────────────────────────────────────────────────────── */

test('bridge mode: wired devices take their address from the box network (#316)', () => {
	const network = {
		lan: { '.type': 'interface', proto: 'static' },
		wwan: { '.type': 'interface', proto: 'dhcp' },
		relay: { '.type': 'interface', proto: 'relay', network: ['lan', 'wwan'] },
		old: { '.type': 'interface', proto: 'relay', network: 'guest', disabled: '1' },
	};

	eq(C.relayed_networks(network), ['lan', 'wwan']);
	eq(C.relayed_networks({ relay: { '.type': 'interface', proto: 'relay', network: 'lan wwan' } }), ['lan', 'wwan']);
	eq(C.relayed_networks(null), []);

	const dump = { interface: [
		{ interface: 'lan', proto: 'static', up: true, l3_device: 'br-lan', 'ipv4-address': [{ address: '192.168.254.1', mask: 24 }] },
		{ interface: 'wwan', proto: 'dhcp', up: true, l3_device: 'phy0-sta0', 'ipv4-address': [{ address: '192.168.1.20', mask: 24 }] },
		{ interface: 'relay', proto: 'relay', up: true },
		{ interface: 'loopback', proto: 'static', up: true, 'ipv4-address': [{ address: '127.0.0.1', mask: 8 }] },
	] };
	const nets = C.client_networks(dump, C.relayed_networks(network));

	eq(nets, [
		{ name: 'lan', device: 'br-lan', address: '192.168.254.1', mask: 24 },
		{ name: 'lan', device: 'phy0-sta0', address: '192.168.1.20', mask: 24, relayed: true },
	]);
	eq(length(C.client_networks(dump)), 1, 'router mode: a DHCP uplink is not a client network');

	const DECK = '10:82:86:00:3D:EC', BOX = '00:37:B7:00:00:01';
	const L = C.merge({
		now: 1795350000, nets,
		arp: [
			{ ip: '192.168.1.42', mac: DECK, device: 'br-lan', complete: true },
			{ ip: '192.168.1.1', mac: BOX, device: 'phy0-sta0', complete: true },
		],
		fdb: { 'br-lan': { fdb: { [DECK]: { port: 3, local: false } }, ports: { '3': 'lan3' } } },
	});

	eq(map(L, (c) => [c.mac, c.ipv4, c.network, c.online, c.connection]),
		[[DECK, '192.168.1.42', 'lan', true, { type: 'wired', device: 'lan3' }]], 'the box itself is not a client');
	eq(C.fixed_ip_ops(DECK, '192.168.1.50', L[0], [], nets, []).fields, { ip: 'out-of-range' },
		'no fixed address on the box network: its DHCP server hands them out');
});

test('list: one merged inventory', () => {
	reset();

	const r = call('list');

	eq(r.code, 0);

	const L = r.data.clients;

	eq(map(L, (c) => c.mac), [ESP, PHONE, IPAD, NAS, LAPTOP, OLD], 'online first, by name; the router left out');

	eq(client(L, LAPTOP), {
		mac: LAPTOP, name: 'Work-MacBook-Pro', hostname: 'Work-MacBook-Pro', vendor: 'Apple', random_mac: false,
		ipv4: '192.168.1.23', ipv6: [], network: 'lan', online: true,
		connection: { type: 'wifi', band: '5g', ifname: 'phy1-ap0', ssid: 'Home', signal: -47, rx_rate: 864800,
			tx_rate: 1200900, rx_bytes: 1000, tx_bytes: 5000, connected_time: 3600 },
		lease_expires: 20000, blocked: false, sources: ['dhcp', 'wifi'], first_seen: 1795350000,
	});

	const ipad = client(L, IPAD);

	eq(ipad.connection, { type: 'wifi', band: '5g', ifname: 'phy1-ap0', ssid: 'Home', signal: -63, rx_rate: 433300,
		tx_rate: 390000, rx_bytes: 200, tx_bytes: 300, connected_time: 600 }, 'associated here, via iwinfo');
	eq(ipad.ipv6, ['fd00::57', 'fe80::1']);
	ok(!ipad.blocked, 'a schedule is not a block');

	const nas = client(L, NAS);

	eq(nas.connection, { type: 'wired', device: 'lan2' });
	eq(nas.fixed_ip, '192.168.1.10');
	eq(nas.vendor, 'Synology');
	eq(nas.sources, ['dhcp', 'neigh', 'static']);

	const phone = client(L, PHONE);

	eq([phone.network, phone.random_mac, phone.vendor, phone.connection.band], ['guest', true, null, '2g']);

	const esp = client(L, ESP);

	eq([esp.name, esp.online, esp.connection, esp.vendor], ['ESP-3F2A', true, { type: 'unknown' }, 'Espressif'],
		'in the FDB on a Wi-Fi port but not associated here: connection unknown');

	const old = client(L, OLD);

	eq([old.online, old.blocked, old.connection], [false, true, { type: 'unknown' }], 'stale ARP entry: offline');
	ok(!client(L, '00:00:5E:00:01:01'), 'the WAN gateway is not a client');
	eq(json(FAKE.files['/etc/orbo/clients.json'])[IPAD], { first_seen: 1795350000 }, 'first seen recorded');
	eq(json(FAKE.files['/etc/orbo/clients.json'])[OLD], null, 'offline devices are not recorded');
});

test('list: works with luci-rpc missing (lease file fallback)', () => {
	reset();
	FAKE.deferred['luci-rpc'] = (method, args, cb) => cb(UBUS_STATUS_NOT_FOUND, null);
	FAKE.files['/tmp/dhcp.leases'] = '1795360000 f0:18:98:4c:9e:10 192.168.1.23 Work-MacBook-Pro *\n';

	const L = call('list').data.clients;

	eq(client(L, LAPTOP).lease_expires, 10000);
	eq(client(L, IPAD).connection.type, 'wifi', 'still associated (iwinfo)');
	ok(client(L, IPAD).online);
});

test('get and rename', () => {
	reset();

	eq(call('get', { mac: 'nope' }).data.error.fields, { mac: 'bad-value' });
	eq(call('get', { mac: '02:00:00:00:00:09' }).code, 4);

	const g = call('get', { mac: lc(NAS) });

	eq([g.code, g.data.mac, g.data.sections], [0, NAS, { host: 'cfg01' }]);
	eq(call('get', { mac: OLD }).data.sections, { block: ['cfg_old'] });

	let r = call('rename', { mac: IPAD, name: 'Kids iPad' });

	eq([r.code, r.data.name, r.data.custom_name], [0, 'Kids iPad', 'Kids iPad']);
	eq(client(call('list').data.clients, IPAD).name, 'Kids iPad', 'the list shows it');
	eq(json(FAKE.files['/etc/orbo/clients.json'])[IPAD].name, 'Kids iPad', 'kept in /etc/orbo/clients.json');

	let long = '';

	for (let i = 0; i < 65; i++)
		long += 'a';

	eq(call('rename', { mac: IPAD, name: long }).data.error.fields, { name: 'too-long' });
	eq(call('rename', { mac: IPAD, name: 'a\nb' }).data.error.fields, { name: 'bad-value' });

	r = call('rename', { mac: IPAD, name: '' });
	eq([r.data.name, r.data.custom_name], ['Kids-iPad', null]);

	r = call('rename', { mac: '02:00:00:00:00:09', name: 'Spare laptop' });
	eq([r.code, r.data.name, r.data.online], [0, 'Spare laptop', false], 'a named device stays in the list while offline');
});

/* ── access points (#346) ────────────────────────────────────────────── */

const SAT = 'A0:40:A0:00:10:07';

const BROWSE = {
	'_http._tcp': {
		'orbo-ap': { iface: 'br-lan', host: 'orbo-ap.local', port: 8888, txt: ['path=/', 'app=orbo', 'role=ap'], ipv4: ['192.168.1.2'] },
		'old-orbo': { port: 8888, txt: 'path=/ app=orbo', ipv4: '192.168.1.3' },
		printer: { port: 80, txt: ['app=cups'], ipv4: ['192.168.1.10'] },
	},
	'_https._tcp': { 'orbo-ap': { port: 8889, txt: ['path=/', 'app=orbo', 'role=router'], ipv4: ['192.168.1.2'] } },
	'_ipp._tcp': { x: { txt: ['app=orbo'], ipv4: ['192.168.1.9'] } },
};

test('orbo_hosts: other Orbo devices from umdns browse', () => {
	eq(C.orbo_hosts(BROWSE), { '192.168.1.2': 'ap', '192.168.1.3': '' }, 'app=orbo on _http/_https only; the first role wins');
	eq(C.orbo_hosts({ '_http._tcp': { a: { txt: ['app=orbo', 'role=boss'], ipv4: ['192.168.1.4'] } } }), { '192.168.1.4': '' }, 'unknown role');
	eq(C.orbo_hosts(null), {});
	eq(C.orbo_hosts({ '_http._tcp': 'x' }), {});
});

test('ap_info: Orbo, mesh peer, AP vendor, the user mark', () => {
	const src = (o) => ({ orbo: { '192.168.1.2': 'ap', '192.168.1.3': '' }, mesh_peers: { [SAT]: true }, radios: { 'phy1-mesh0': { mode: 'mesh' } }, meta: {}, ...(o ?? {}) });
	const wired = { type: 'wired', device: 'lan2' };

	eq(C.ap_info({ mac: NAS, ipv4: '192.168.1.2' }, wired, null, src()), { kind: 'orbo', role: 'ap', link: 'wired' });
	eq(C.ap_info({ mac: NAS, ipv4: '192.168.1.3' }, null, null, src()), { kind: 'orbo' }, 'older Orbo: no role');
	eq(C.ap_info({ mac: SAT }, null, null, src()), { kind: 'orbo', role: 'satellite', link: 'mesh' });
	eq(C.ap_info({ mac: NAS, ipv4: '192.168.1.40' }, { type: 'unknown' }, { device: 'phy1-mesh0' }, src(), 'Ubiquiti'),
		{ kind: 'vendor', link: 'mesh' }, 'behind the mesh interface');
	eq(C.ap_info({ mac: NAS }, wired, null, src(), 'TP-Link'), null, 'broad brands are not APs');
	eq(C.ap_info({ mac: NAS }, wired, null, src({ meta: { [NAS]: { ap: true } } }), 'Synology'), { kind: 'user', link: 'wired' });
	eq(C.ap_info({ mac: NAS }, wired, null, src({ meta: { [NAS]: { ap: false } } }), 'Ubiquiti'), null, 'unmarked guess');
	eq(C.ap_info({ mac: NAS, ipv4: '192.168.1.2' }, wired, null, src({ meta: { [NAS]: { ap: false } } })), null, 'even an Orbo');
});

test('list and setAccessPoint: umdns, mesh peers, the user mark', () => {
	reset();
	FAKE.deferred.umdns = (method, args, cb) => cb(0, { '_http._tcp': { nas: { txt: ['app=orbo', 'role=satellite'], ipv4: ['192.168.1.10'] } } });

	let L = call('list').data.clients;

	eq(client(L, NAS).ap, { kind: 'orbo', role: 'satellite', link: 'wired' }, 'the NAS answers as an Orbo satellite');
	eq(client(L, LAPTOP).ap, null);
	ok(!('orbo.mesh.status' in FAKE.log), 'no mesh call off a mesh main router');

	// A mesh main router asks orbo.mesh for its peers.
	reset();
	FAKE.uciconf.orbo = { mesh: { '.type': 'mesh', role: 'main' } };
	FAKE.deferred['orbo.mesh'] = (method, args, cb) => cb(0, { role: 'main', peers: [{ mac: lc(LAPTOP), signal: -60 }] });
	L = call('list').data.clients;
	eq(client(L, LAPTOP).ap, { kind: 'orbo', role: 'satellite', link: 'mesh' }, 'a mesh peer');
	eq(client(L, NAS).ap, null, 'umdns has nothing (default fake)');

	// The user's mark: set, unset (wrong guess), back to automatic.
	reset();
	eq(call('setAccessPoint', { mac: NAS, ap: 'yes' }).data.error.fields, { ap: 'bad-value' });
	eq(call('setAccessPoint', { mac: 'x', ap: true }).data.error.fields, { mac: 'bad-value' });

	let r = call('setAccessPoint', { mac: lc(NAS), ap: true });

	eq([r.code, r.data.ap, r.data.ap_mark], [0, { kind: 'user', link: 'wired' }, true]);
	eq(json(FAKE.files['/etc/orbo/clients.json'])[NAS].ap, true, 'kept in clients.json');
	r = call('setAccessPoint', { mac: NAS, ap: false });
	eq([r.data.ap, r.data.ap_mark], [null, false]);
	r = call('setAccessPoint', { mac: NAS });
	eq([r.data.ap, r.data.ap_mark], [null, null], 'automatic again');
	eq(json(FAKE.files['/etc/orbo/clients.json'])[NAS].ap, null);
});

test('update_meta keeps marked entries', () => {
	const meta = { a: { first_seen: 1 }, b: { first_seen: 2, ap: false }, c: { first_seen: 3 } };

	C.update_meta(meta, [], 10, 1);
	eq(sort(keys(meta)), ['b'], 'unnamed and unmarked ones go first');
});

/* ── changes through orbo.apply ──────────────────────────────────────── */

function delta(config) {
	return FAKE.delta[A]?.[config];
}

test('mutations need a session and a MAC', () => {
	reset();
	eq(call('block', { mac: IPAD }).data.error.fields, { ubus_rpc_session: 'required' });
	eq(call('block', {}, A).data.error.fields, { mac: 'required' });
	eq(length(FAKE.log), 0, 'nothing called');
});

test('setFixedIp: adds an Orbo host section, staged with a label', () => {
	reset();

	const r = call('setFixedIp', { mac: IPAD, ip: '192.168.1.57' }, A);

	eq(r, { code: 0, data: { state: 'staged', changes: 4, checks: [] } });
	eq(delta('dhcp'), [
		['set', 'orbo_3c22fb9011ae', 'host'],
		['set', 'orbo_3c22fb9011ae', 'mac', IPAD],
		['set', 'orbo_3c22fb9011ae', 'ip', '192.168.1.57'],
		['set', 'orbo_3c22fb9011ae', 'name', 'Kids-iPad'],
	]);
	eq(call('get', { mac: IPAD }).data.fixed_ip, null, 'list shows committed config: not applied yet');

	const st = json(FAKE.files['/var/run/orbo/apply.json']);

	eq(st.labels[A]['dhcp.orbo_3c22fb9011ae'], 'Fixed IP 192.168.1.57 for Kids-iPad');
});

test('setFixedIp: validation', () => {
	reset();
	eq(call('setFixedIp', { mac: IPAD, ip: '192.168.1' }, A).data.error.fields, { ip: 'bad-value' });
	eq(call('setFixedIp', { mac: IPAD, ip: '10.0.0.5' }, A).data.error.fields, { ip: 'out-of-range' });
	eq(call('setFixedIp', { mac: IPAD, ip: '192.168.40.50' }, A).data.error.fields, { ip: 'out-of-range' }, 'other network than the device');
	eq(call('setFixedIp', { mac: IPAD, ip: '192.168.1.1' }, A).data.error.fields, { ip: 'not-allowed' });
	eq(call('setFixedIp', { mac: IPAD, ip: '192.168.1.255' }, A).data.error.fields, { ip: 'not-allowed' });
	eq(call('setFixedIp', { mac: IPAD, ip: '192.168.1.10' }, A).data.error.fields, { ip: 'exists' });
	eq(call('setFixedIp', { mac: IPAD, ip: '192.168.1.23' }, A).data.error.fields, { ip: 'in-use' });
	eq(call('setFixedIp', { mac: IPAD, ip: '' }, A).data.error.fields, { ip: 'none' });
	eq(delta('dhcp'), null, 'nothing staged');
});

test('setFixedIp: an existing host is changed, removal keeps foreign sections', () => {
	reset();
	call('setFixedIp', { mac: NAS, ip: '192.168.1.11', label: 'NAS address' }, A);
	eq(delta('dhcp'), [['set', 'cfg01', 'ip', '192.168.1.11']]);
	eq(json(FAKE.files['/var/run/orbo/apply.json']).labels[A]['dhcp.cfg01'], 'NAS address', 'caller label wins');

	reset();
	call('setFixedIp', { mac: NAS, ip: '' }, A);
	eq(delta('dhcp'), [['remove', 'cfg01', 'ip']], 'a LuCI host keeps its name and MAC');

	reset();
	FAKE.uciconf.dhcp.orbo_3c22fb9011ae = { '.type': 'host', mac: IPAD, ip: '192.168.1.57' };
	FAKE.committed.dhcp.orbo_3c22fb9011ae = { ...FAKE.uciconf.dhcp.orbo_3c22fb9011ae };
	call('setFixedIp', { mac: IPAD, ip: '' }, A);
	eq(delta('dhcp'), [['remove', 'orbo_3c22fb9011ae']], "Orbo's own host is deleted");
});

test('block and unblock', () => {
	reset();

	let r = call('block', { mac: IPAD }, A);

	eq(r.data.state, 'staged');
	eq(delta('firewall'), [
		['set', 'orbo_block_3c22fb9011ae', 'rule'],
		['set', 'orbo_block_3c22fb9011ae', 'name', 'Orbo: block Kids-iPad'],
		['set', 'orbo_block_3c22fb9011ae', 'src', '*'],
		['set', 'orbo_block_3c22fb9011ae', 'dest', 'wan'],
		['set', 'orbo_block_3c22fb9011ae', 'src_mac', IPAD],
		['set', 'orbo_block_3c22fb9011ae', 'proto', 'all'],
		['set', 'orbo_block_3c22fb9011ae', 'target', 'REJECT'],
	]);

	reset();
	eq(call('block', { mac: OLD }, A).data.error.fields, { mac: 'exists' });
	eq(call('unblock', { mac: IPAD }, A).data.error.fields, { mac: 'none' });

	call('unblock', { mac: OLD }, A);
	eq(delta('firewall'), [['remove', 'cfg_old']], 'a rule for this device only is deleted');

	reset();
	FAKE.uciconf.firewall.cfg_old.src_mac = [OLD, ESP];
	call('unblock', { mac: OLD }, A);
	eq(delta('firewall'), [['set', 'cfg_old', 'src_mac', [ESP]]], 'a shared rule keeps the other devices');
});

test('setLimits: content-addressed nftables include', () => {
	reset();

	const r = call('setLimits', { mac: IPAD, down: 20000, up: 5000 }, A);
	const path = '/etc/orbo/limits/3c22fb9011ae-c0a80139-20000-5000.nft';

	eq(r.data.state, 'staged');
	eq(delta('firewall'), [
		['set', 'orbo_limit_3c22fb9011ae', 'include'],
		['set', 'orbo_limit_3c22fb9011ae', 'type', 'nftables'],
		['set', 'orbo_limit_3c22fb9011ae', 'position', 'chain-prepend'],
		['set', 'orbo_limit_3c22fb9011ae', 'chain', 'forward'],
		['set', 'orbo_limit_3c22fb9011ae', 'path', path],
		['set', 'orbo_limit_3c22fb9011ae', 'enabled', '1'],
	]);
	eq(FAKE.files[path], join('\n', [
		'# Orbo speed limit for 3C:22:FB:90:11:AE (192.168.1.57), written by orbo.clients setLimits. Do not edit.',
		'ip daddr 192.168.1.57 limit rate over 2500 kbytes/second burst 1250 kbytes drop comment "!orbo: limit 3c22fb9011ae down"',
		'ether saddr 3c:22:fb:90:11:ae limit rate over 625 kbytes/second burst 312 kbytes drop comment "!orbo: limit 3c22fb9011ae up"',
	]) + '\n');
	eq(json(FAKE.files['/var/run/orbo/apply.json']).labels[A]['firewall.orbo_limit_3c22fb9011ae'],
		'Speed limit for Kids-iPad: 20 Mbps down, 5 Mbps up');

	reset();
	call('setLimits', { mac: IPAD, up: 1500 }, A);
	ok(FAKE.files['/etc/orbo/limits/3c22fb9011ae-c0a80139-0-1500.nft'] != null, 'upload only');
	ok(index(FAKE.files['/etc/orbo/limits/3c22fb9011ae-c0a80139-0-1500.nft'], 'ip daddr') < 0);

	reset();
	eq(call('setLimits', { mac: IPAD, down: -1 }, A).data.error.fields, { down: 'out-of-range' });
	eq(call('setLimits', { mac: IPAD, down: 20000000 }, A).data.error.fields, { down: 'out-of-range' });
	eq(call('setLimits', { mac: IPAD }, A).data.error.fields, { mac: 'none' });
	eq(call('setLimits', { mac: '02:00:00:00:00:09', down: 1000 }, A).data.error.fields, { mac: 'no-address' });

	// An existing limit is changed in place; zero for both removes it.
	reset();
	FAKE.uciconf.firewall.orbo_limit_3c22fb9011ae = { '.type': 'include', path: '/etc/orbo/limits/3c22fb9011ae-c0a80139-20000-5000.nft' };
	FAKE.committed.firewall.orbo_limit_3c22fb9011ae = { ...FAKE.uciconf.firewall.orbo_limit_3c22fb9011ae };
	eq(client(call('list').data.clients, IPAD).limits, { down: 20000, up: 5000 });
	call('setLimits', { mac: IPAD, down: 10000, up: 5000 }, A);
	eq(filter(delta('firewall'), (e) => e[2] == 'path'), [['set', 'orbo_limit_3c22fb9011ae', 'path', '/etc/orbo/limits/3c22fb9011ae-c0a80139-10000-5000.nft']]);

	reset();
	FAKE.uciconf.firewall.orbo_limit_3c22fb9011ae = { '.type': 'include', path: '/etc/orbo/limits/3c22fb9011ae-c0a80139-20000-5000.nft' };
	FAKE.committed.firewall.orbo_limit_3c22fb9011ae = { ...FAKE.uciconf.firewall.orbo_limit_3c22fb9011ae };
	call('setLimits', { mac: IPAD, down: 0, up: 0 }, A);
	eq(delta('firewall'), [['remove', 'orbo_limit_3c22fb9011ae']]);
});

test('orbo.apply refusals come back unchanged', () => {
	reset();
	// A change set is waiting for confirmation: orbo.apply refuses to stage more.
	FAKE.files['/var/run/orbo/apply.json'] = sprintf('%J', { state: 'confirming', owner: 'x', started: 1000, timeout: 60, changes: 1, checks: [], labels: {} });

	const r = call('block', { mac: ESP }, A);

	eq([r.code, r.data.error.kind], [9, 'conflict']);
});

test('wake: magic packet to the subnet broadcast', () => {
	reset();

	const r = call('wake', { mac: NAS });

	eq(r.data, { sent: true, mac: NAS, network: 'lan', address: '192.168.1.255', port: 9 });
	eq(length(FAKE.sent), 1);
	eq(FAKE.sent[0].addr, { family: 2, address: '192.168.1.255', port: 9 });
	ok(FAKE.sent[0].broadcast, 'SO_BROADCAST set');

	const p = FAKE.sent[0].data;

	eq(length(p), 102);
	eq(substr(p, 0, 6), chr(255, 255, 255, 255, 255, 255));
	eq(substr(p, 6, 6), chr(0x00, 0x11, 0x32, 0x8e, 0x4f, 0x02));
	eq(substr(p, 96, 6), chr(0x00, 0x11, 0x32, 0x8e, 0x4f, 0x02));

	eq(call('wake', { mac: PHONE }).data.address, '192.168.40.255', 'on the network of the device');
	eq(call('wake', { mac: '02:00:00:00:00:09' }).data.network, 'lan', 'unknown device: the LAN');
});

test('signature: methods and argument types', () => {
	eq(sort(keys(api)), ['block', 'get', 'list', 'rename', 'setAccessPoint', 'setFixedIp', 'setLimits', 'unblock', 'wake']);
	eq(api.setAccessPoint.args, { mac: '', ap: true });
	eq(api.setLimits.args, { mac: '', down: 0, up: 0, label: '' });
});

done();
