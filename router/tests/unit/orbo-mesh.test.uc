// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives the `orbo.mesh` plugin (#250): `status` against fake files and commands, `setHost` and
// `setSatellite` against the fake rpcd with the real orbo.apply plugin behind it.

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';
import * as M from 'orbo.mesh';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_COMMAND: 1, UBUS_STATUS_INVALID_ARGUMENT: 2,
	UBUS_STATUS_METHOD_NOT_FOUND: 3, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_NOT_SUPPORTED: 8,
	UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

global.clock = (monotonic) => [global.FAKE.now, 0];
global.time = () => global.FAKE.wall;

const IW_ATH11K = `Wiphy phy1
	wiphy index: 1
	max # scan SSIDs: 16
	Supported interface modes:
		 * managed
		 * AP
		 * mesh point
	Band 2:
		Capabilities: 0x19ef
	valid interface combinations:
		 * #{ managed } <= 1, #{ AP, mesh point } <= 16,
		   total <= 16, #channels <= 1, STA/AP BI must match
	Supported extended features:
`;

const IW_NOMESH = `Wiphy phy0
	Supported interface modes:
		 * IBSS
		 * managed
		 * AP
		 * AP/VLAN
		 * monitor
	valid interface combinations:
		 * #{ managed } <= 1, #{ AP } <= 4,
		   total <= 5, #channels <= 1
`;

const IW_MESH_ALONE = `Wiphy phy2
	Supported interface modes:
		 * AP
		 * mesh point
	valid interface combinations:
		 * #{ AP } <= 1, #{ mesh point } <= 1,
		   total <= 1, #channels <= 1
`;

/* ── the plugin ──────────────────────────────────────────────────────── */

const dir = sourcepath(0, true) + '/../../ucode/';

const A = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

const WIRELESS = {
	radio0: { '.type': 'wifi-device', band: '2g', path: 'platform/soc/c000000.wifi', channel: '6', htmode: 'HE20' },
	radio1: { '.type': 'wifi-device', band: '5g', path: 'platform/soc/c000000.wifi+1', channel: 'auto', htmode: 'HE80' },
	radio2: { '.type': 'wifi-device', band: '6g', phy: 'phy9' },
	home_2g: { '.type': 'wifi-iface', device: 'radio0', mode: 'ap', network: 'lan', ssid: 'Orbo-Home', encryption: 'sae-mixed', key: 'maple-harbor-7319' },
	home_5g: { '.type': 'wifi-iface', device: 'radio1', mode: 'ap', network: 'lan', ssid: 'Orbo-Home', encryption: 'sae-mixed', key: 'maple-harbor-7319' },
};

const BOARD = {
	model: { id: 'example,dsa5', name: 'Example DSA5' },
	network: { lan: { ports: ['lan1', 'lan2', 'lan3'], protocol: 'static' }, wan: { device: 'wan', protocol: 'dhcp' } },
};

function fake(wpad) {
	const F = make();

	F.files['/lib/apk/db/installed'] = `P:hostapd-common\nV:1\n\nP:${wpad ?? 'wpad-basic-mbedtls'}\nV:2025.08.26-r1\n`;
	F.files['/usr/sbin/hostapd'] = '';
	F.files['/usr/sbin/wpa_supplicant'] = '';
	F.files['/dev/urandom'] = '0123456789abcdef';
	F.files['/etc/board.json'] = sprintf('%J', BOARD);
	F.dirs = {};
	F.listings = { '/sys/devices/platform/soc/c000000.wifi/ieee80211': ['phy0', 'phy1'] };
	F.committed = {
		network: {
			loopback: { '.type': 'interface', device: 'lo', proto: 'static' },
			brlan: { '.type': 'device', name: 'br-lan', type: 'bridge', ports: ['lan1', 'lan2', 'lan3'] },
			lan: { '.type': 'interface', device: 'br-lan', proto: 'static', ipaddr: '192.168.8.1/24' },
			wan: { '.type': 'interface', device: 'wan', proto: 'dhcp' },
		},
		dhcp: { lan: { '.type': 'dhcp', interface: 'lan', dhcpv4: 'server', dhcpv6: 'server', ra: 'server' } },
		firewall: { cfg01: { '.type': 'defaults' } },
		wireless: json(sprintf('%J', WIRELESS)),
		orbo: { main: { '.type': 'orbo' } },
		system: { cfg01: { '.type': 'system', hostname: 'Orbo-Attic' } },
	};
	F.uciconf = {
		wireless: json(sprintf('%J', WIRELESS)),
		uhttpd: { orbo: { '.type': 'uhttpd', listen_http: ['0.0.0.0:8888'], listen_https: ['0.0.0.0:8889'] } },
	};
	F.popen = (cmd) => {
		const mesh = index(wpad ?? '', 'mesh') >= 0;

		if (cmd == '/usr/sbin/hostapd -v11r >/dev/null 2>&1')
			return { out: '', rc: 0 };

		if (cmd == '/usr/sbin/wpa_supplicant -vmesh >/dev/null 2>&1')
			return { out: '', rc: mesh ? 0 : 1 };

		if (cmd == 'iw phy phy0 info 2>/dev/null')
			return { out: IW_NOMESH, rc: 0 };

		if (cmd == 'iw phy phy1 info 2>/dev/null')
			return { out: IW_ATH11K, rc: 0 };

		return { out: '', rc: 1 };
	};

	global.FAKE = F;
	return F;
}

fake();

const apply = loadfile(dir + 'orbo-apply.uc')()['orbo.apply'];
const api = loadfile(dir + 'orbo-mesh.uc')()['orbo.mesh'];

function reset(wpad) {
	fake(wpad);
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

const call = (method, args, sid) => invoke(api, method, args, sid).data;
const diff = () => invoke(apply, 'diff', {}, A).data.changes;

test('signatures', () => {
	eq(api.setHost.args, { enabled: false, radio: '', side: false });
	eq(api.setSatellite.args, { enabled: false, code: '', backhaul: '' });
});

test('status: the stock wpad and the radios', () => {
	reset();

	const s = call('status');

	eq(s.wpad, { ft: true, rrm: true, wnm: false, mesh: false, package: 'wpad-basic-mbedtls', variant: 'basic' });
	eq(s.package, 'wpad-mesh-mbedtls');
	eq(s.role, 'off');
	eq(s.radios, [
		{ radio: 'radio0', band: '2g', mesh: false, mesh_ap: false },
		{ radio: 'radio1', band: '5g', mesh: true, mesh_ap: true },
		{ radio: 'radio2', band: '6g' },
	]);
});

test('status: wpad-mesh installed, iw failing', () => {
	reset('wpad-mesh-mbedtls');
	global.FAKE.popen = (cmd) => ({ out: '', rc: index(cmd, ' -v') > 0 ? 0 : 1 });

	const s = call('status');

	eq(s.wpad, { ft: true, rrm: true, wnm: true, mesh: true, package: 'wpad-mesh-mbedtls', variant: 'mesh' });
	ok(length(filter(s.radios, (r) => r.mesh != null)) == 0, 'iw failed: nothing said about mesh');
});

test('status: no wpad at all', () => {
	reset();
	global.FAKE.files = {};
	global.FAKE.uciconf = {};

	eq(call('status'), { wpad: { ft: false, rrm: false, wnm: false, mesh: false }, radios: [], package: 'wpad-mesh-mbedtls', role: 'off' });
});

test('setHost: needs a session, the mesh wpad and a radio that can mesh', () => {
	reset();
	eq(call('setHost', { enabled: true, radio: 'radio1' }).error.fields, { ubus_rpc_session: 'required' });
	eq(call('setHost', { enabled: true, radio: 'radio1' }, A).error.fields, { package: 'not-found' });

	reset('wpad-mesh-mbedtls');
	eq(call('setHost', { enabled: true, radio: 'radio0' }, A).error.fields, { radio: 'not-supported' }, 'iw: no mesh point');
	ok(!('orbo.apply.stage' in global.FAKE.log), 'nothing staged');
});

test('setHost on: staged with its label; status then gives the pairing code', () => {
	reset('wpad-mesh-mbedtls');

	const r = call('setHost', { enabled: true, radio: 'radio1' }, A);

	eq(r.status.state, 'staged');

	const d = diff();

	eq(uniq(map(d, (c) => c.label)), ['Mesh for satellites']);
	ok(length(filter(d, (c) => c.config == 'wireless' && c.section == 'orbo_mesh')) > 0, 'backhaul');
	ok(length(filter(d, (c) => c.section == 'radio1' && c.option == 'channel' && c.value == '36')) == 1, 'fixed channel');
	ok(length(filter(d, (c) => c.section == 'orbo_mesh' && c.option == 'mesh_id' && c.value == 'orbo-30313233')) == 1, 'mesh id from urandom');

	// As if applied: the committed config has it.
	const F = global.FAKE;

	F.committed.wireless.orbo_mesh = { '.type': 'wifi-iface', device: 'radio1', mode: 'mesh', mesh_id: 'orbo-30313233', encryption: 'sae', key: 'k3y-0123456789abcdef', network: 'lan' };
	F.committed.wireless.radio1.channel = '36';
	F.committed.orbo.mesh = { '.type': 'mesh', role: 'main', radio: 'radio1', channel: 'auto', htmode: 'HE80' };

	for (let n in ['network', 'wireless', 'orbo', 'system'])
		F.uciconf[n] = json(sprintf('%J', F.committed[n]));

	const s = call('status');

	eq(s.role, 'main');
	eq([s.host.radio, s.host.band, s.host.channel, s.host.width, s.host.mesh_id], ['radio1', '5g', 36, 80, 'orbo-30313233']);
	eq(s.peers, [], 'the backhaul is not up (netifd has no interface for it)');

	// Up, with one satellite.
	F.wireless = { radio1: { up: true, interfaces: [{ section: 'orbo_mesh', ifname: 'phy1-mesh0', config: { mode: 'mesh' } }] } };

	const popen0 = F.popen;

	F.popen = (cmd) => cmd == 'iw dev phy1-mesh0 station dump 2>/dev/null'
		? { out: 'Station 94:83:c4:12:34:56 (on phy1-mesh0)\n\tsignal:  \t-58 dBm\n\ttx bitrate:\t866.7 MBit/s\n\tmesh plink:\tESTAB\n', rc: 0 }
		: cmd == 'iw dev phy1-mesh0 mpath dump 2>/dev/null' ? { out: '', rc: 0 } : popen0(cmd);
	eq(call('status').peers, [{ mac: '94:83:C4:12:34:56', signal: -58, tx_rate: 866.7, plink: 'ESTAB', hops: 1 }]);
	F.popen = popen0;
	F.wireless = null;

	const p = M.decode_code(s.host.code);

	eq([p.id, p.k, p.b, p.c, p.w, p.s, p.p, p.l, p.h], ['orbo-30313233', 'k3y-0123456789abcdef', '5g', 36, 80, 'Orbo-Home', 'maple-harbor-7319', '192.168.8.1/24', 'Orbo-Attic']);
});

function main_code() {
	return M.encode_code({ v: 1, id: 'orbo-1a2b3c4d', k: 'secret-mesh-key-0123', b: '5g', c: 44, w: 80, s: 'Main-Home', e: 'sae-mixed', p: 'main-password-1', l: '192.168.1.1/24', h: 'Orbo-Main' });
}

test('setSatellite: checks', () => {
	reset();
	eq(call('setSatellite', { enabled: true, code: main_code(), backhaul: 'wireless' }, A).error.fields, { package: 'not-found' });
	eq(call('setSatellite', { enabled: true, code: 'x', backhaul: 'wired' }, A).error.fields, { code: 'bad-value' });
	ok(!('orbo.apply.stage' in global.FAKE.log), 'nothing staged');
});

test('setSatellite on (wired): every port LAN, DHCP from the main router; the reply says where Orbo will be', () => {
	reset();

	const r = call('setSatellite', { enabled: true, code: main_code(), backhaul: 'wired' }, A);

	eq(r.status.state, 'staged');
	eq([r.hostname, r.port, r.fallback, r.main], ['Orbo-Attic', 8888, '192.168.254.1', 'Orbo-Main']);

	const d = diff();

	eq(uniq(map(d, (c) => c.label)), ['Satellite mode']);
	ok(length(filter(d, (c) => c.config == 'network' && c.section == 'satellite' && c.option == null)) == 1, 'DHCP client interface');
	ok(length(filter(d, (c) => c.config == 'network' && c.section == 'wan' && c.option == 'disabled' && c.value == '1')) == 1, 'the WAN port joins the LAN');
	ok(length(filter(d, (c) => c.config == 'wireless' && c.section == 'orbo_mesh')) == 0, 'no wireless backhaul');
	ok(length(filter(d, (c) => c.config == 'wireless' && c.section == 'home_5g' && c.option == 'ssid' && c.value == 'Main-Home')) == 1, 'the main router Wi-Fi');
});

test('setSatellite on: the TV box port (#425) goes with the uplink', () => {
	reset();

	const c = global.FAKE.committed;

	c.orbo.provider_wan = { '.type': 'provider', provider: 'orange' };
	c.orbo.tv = { '.type': 'tv', provider: 'orange' };
	c.network.orbo_tv_br = { '.type': 'device', name: 'br-orbo-tv', type: 'bridge', ports: ['lan1'] };
	c.network.orbo_tv = { '.type': 'interface', device: 'br-orbo-tv', proto: 'static', ipaddr: '192.168.50.1/24' };
	c.network.orbo_tv_up = { '.type': 'interface', device: 'wan.840', proto: 'static' };

	eq(call('setSatellite', { enabled: true, code: main_code(), backhaul: 'wired' }, A).status.state, 'staged');
	eq(sort(map(filter(diff(), (x) => match(x.section, /^(orbo_)?tv/) && x.op == 'remove' && x.option == null), (x) => x.section)), ['orbo_tv', 'orbo_tv_br', 'orbo_tv_up', 'tv']);
});

test('setSatellite on (wireless) with the mesh wpad, then off', () => {
	reset('wpad-mesh-mbedtls');

	let r = call('setSatellite', { enabled: true, code: main_code(), backhaul: 'wireless' }, A);

	eq(r.status.state, 'staged');
	ok(length(filter(diff(), (c) => c.section == 'orbo_mesh' && c.option == 'mesh_id' && c.value == 'orbo-1a2b3c4d')) == 1, 'backhaul');

	reset();

	const F = global.FAKE;

	F.committed.network.lan.ipaddr = '192.168.254.1/24';
	F.committed.network.satellite = { '.type': 'interface', device: 'br-lan', proto: 'dhcp' };
	F.committed.orbo.mesh = { '.type': 'mesh', role: 'satellite', backhaul: 'wired', lan_ipaddr: '192.168.8.1/24', code: main_code() };
	F.uciconf.orbo = json(sprintf('%J', F.committed.orbo));

	eq(call('status').satellite, { backhaul: 'wired', main: 'Orbo-Main', ssid: 'Main-Home' });

	r = call('setSatellite', { enabled: false }, A);

	eq(r.status.state, 'staged');
	eq(r.fallback, '192.168.8.1');
	eq(uniq(map(diff(), (c) => c.label)), ['Router mode']);

	reset();
	eq(call('setSatellite', { enabled: false }, A).status.state, 'idle', 'not a satellite: nothing to stage');
});

test('setHost with side networks (#367): needs the vxlan package; status says what the link carries', () => {
	reset('wpad-mesh-mbedtls');

	const F = global.FAKE, args = { enabled: true, radio: 'radio1', side: true };

	eq(call('setHost', args, A).error.fields, { vxlan: 'not-found', side: 'not-found' });

	F.files['/lib/netifd/proto/vxlan.sh'] = '';
	F.committed.network.guest = { '.type': 'interface', device: 'br-guest', proto: 'static', ipaddr: '192.168.40.1/24' };
	eq(call('setHost', args, A).status.state, 'staged');
	ok(length(filter(diff(), (c) => c.section == 'orbo_vx_guest' && c.option == 'proto' && c.value == 'vxlan6')) == 1, 'the VXLAN');

	F.uciconf.orbo = { mesh: { '.type': 'mesh', role: 'main', radio: 'radio1' } };
	F.uciconf.network = { ...F.committed.network, orbo_vx_guest: { '.type': 'interface', proto: 'vxlan6' } };
	F.uciconf.wireless.orbo_mesh = { '.type': 'wifi-iface', device: 'radio1', mode: 'mesh', mesh_id: 'orbo-1' };

	let s = call('status');

	eq([s.vxlan, s.side_nets, s.side], [true, ['guest'], [{ network: 'guest', up: false }]]);
	F.objects['network.interface.orbo_vx_guest.status'] = () => ({ up: true });
	eq(call('status').side, [{ network: 'guest', up: true }]);
});

test('access point (#345): status gives the role and the upstream lease; setSatellite off ends it', () => {
	reset();

	const F = global.FAKE;

	F.committed.network.lan.ipaddr = '192.168.254.1/24';
	F.committed.network.satellite = { '.type': 'interface', device: 'br-lan', proto: 'dhcp' };
	F.committed.orbo.mesh = { '.type': 'mesh', role: 'ap', backhaul: 'wired', lan_ipaddr: '192.168.8.1/24' };
	F.uciconf.orbo = json(sprintf('%J', F.committed.orbo));
	F.uciconf.network = json(sprintf('%J', F.committed.network));

	let s = call('status');

	eq([s.role, s.satellite, s.upstream], ['ap', null, {}], 'no lease yet');

	F.objects['network.interface.satellite.status'] = () => ({
		up: true,
		'ipv4-address': [{ address: '192.168.1.57', mask: 24 }],
		route: [{ target: '0.0.0.0', mask: 0, nexthop: '192.168.1.1' }],
	});
	eq(call('status').upstream, { address: '192.168.1.57', gateway: '192.168.1.1' });

	eq(call('setHost', { enabled: true, radio: 'radio1' }, A).error.fields.role, 'not-allowed');

	const r = call('setSatellite', { enabled: false }, A);

	eq([r.status.state, r.fallback], ['staged', '192.168.8.1']);
	eq(uniq(map(diff(), (c) => c.label)), ['Router mode']);
	ok(length(filter(diff(), (c) => c.config == 'network' && c.section == 'satellite')) == 1, 'the DHCP client goes');
});

done();
