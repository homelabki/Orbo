// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Drives router/ucode/orbo-wan.uc against the fake rpcd: wwanScan defers `iwinfo scan` (rpcd's own
// object) radio by radio and merges the results; detect refuses bad device names before touching
// anything. status and the probes need the router (router/tests/wan.uc in QEMU).

'use strict';

import { test, eq, ok, done } from 't';
import { make } from 'fakerpcd';

for (let k, v in {
	UBUS_STATUS_OK: 0, UBUS_STATUS_INVALID_ARGUMENT: 2, UBUS_STATUS_NOT_FOUND: 4, UBUS_STATUS_NO_DATA: 5,
	UBUS_STATUS_PERMISSION_DENIED: 6, UBUS_STATUS_TIMEOUT: 7, UBUS_STATUS_UNKNOWN_ERROR: 9, UBUS_STATUS_CONNECTION_FAILED: 10,
})
	global[k] = v;

const SCANS = {
	radio0: [{ ssid: 'Cafe', bssid: '02:aa:00:00:00:01', channel: 6, mhz: 2437, signal: -60, quality: 50, quality_max: 70, encryption: { enabled: true, wpa: [2], authentication: ['psk'] } }],
	radio1: [{ ssid: 'Cafe', bssid: '02:aa:00:00:00:02', channel: 36, mhz: 5180, signal: -55, quality: 55, quality_max: 70, encryption: { enabled: true, wpa: [2], authentication: ['psk'] } }],
};

function router() {
	const F = make();

	F.call = (object, method, args) => {
		push(F.log, `${object}.${method}`);

		if (object == 'network.wireless' && method == 'status')
			return { radio0: { up: true, config: { band: '2g' } }, radio1: { up: true, config: { band: '5g' }, interfaces: F.sta ? [{ section: 'wwan', ifname: 'phy1-sta0' }] : [] } };

		die(`fake ubus: synchronous call to ${object}.${method}`);
	};

	F.defer = (object, method, args, cb) => {
		push(F.log, `${object}.${method}:${args.device}`);

		// wwan band (#286): `iwinfo info` of the station.
		if (object == 'iwinfo' && method == 'info') {
			push(F.queue, () => cb(UBUS_STATUS_OK, { ssid: 'Livebox-26E0', bssid: 'a4:3e:51:00:26:e1', channel: 44, signal: -58, quality: 52, quality_max: 70 }));
			return 'deferred';
		}

		if (object != 'iwinfo' || method != 'scan')
			die(`fake ubus: unexpected defer ${object}.${method}`);

		push(F.queue, () => {
			if (F.inject.scan == args.device)
				return cb(UBUS_STATUS_NOT_FOUND, null);

			cb(UBUS_STATUS_OK, { results: SCANS[args.device] ?? [] });
		});

		return 'deferred';
	};

	return F;
}

global.FAKE = router();

const api = loadfile(sourcepath(0, true) + '/../../ucode/orbo-wan.uc')()['orbo.wan'];

/** Calls a method like rpcd: returns [status, body] once the deferred calls have run. */
function call(method, args) {
	let out = null;
	const req = {
		args: args ?? {},
		reply: (data, code) => { out = [code ?? 0, data]; },
		defer: () => 'deferred',
	};

	const r = api[method].call(req);

	if (r == null && out == null)
		die('no reply and no defer');

	global.FAKE.flush();
	return out;
}

test('wwanScan scans every radio through deferred iwinfo calls and merges by SSID', () => {
	global.FAKE = router();

	const r = call('wwanScan', {});

	eq(r[0], 0);
	eq(r[1], { results: [{ ssid: 'Cafe', bssid: '02:AA:00:00:00:02', bands: ['2g', '5g'], channel: 36, signal: -55, quality: 79, encryption: 'psk2', radio: 'radio1', seen: [
		{ band: '2g', radio: 'radio0', bssid: '02:AA:00:00:00:01', channel: 6, signal: -60, quality: 71 },
		{ band: '5g', radio: 'radio1', bssid: '02:AA:00:00:00:02', channel: 36, signal: -55, quality: 79 },
	] }] });
	eq(filter(global.FAKE.log, (l) => match(l, /^iwinfo/)), ['iwinfo.scan:radio0', 'iwinfo.scan:radio1']);
});

test('wwanScan on one radio; unknown radio; a radio that fails to scan', () => {
	global.FAKE = router();
	eq(call('wwanScan', { radio: 'radio0' })[1].results[0].bands, ['2g']);

	eq(call('wwanScan', { radio: 'radio9' }), [4, { error: { kind: 'not-found', message: 'radio "radio9" not found', fields: { radio: 'not-found' } } }]);

	global.FAKE = router();
	global.FAKE.inject.scan = 'radio1';
	eq(call('wwanScan', {})[1].results[0].radio, 'radio0', 'radio1 skipped');
});

test('wwan band (#286): wwanInfo reads the station through a deferred iwinfo info', () => {
	const wireless = {
		radio0: { '.type': 'wifi-device', '.name': 'radio0', '.index': 0, band: '2g' },
		radio1: { '.type': 'wifi-device', '.name': 'radio1', '.index': 1, band: '5g' },
		default_radio1: { '.type': 'wifi-iface', '.name': 'default_radio1', '.index': 2, device: 'radio1', mode: 'ap', ssid: 'Orbo' },
		wwan: { '.type': 'wifi-iface', '.name': 'wwan', '.index': 3, device: 'radio1', mode: 'sta', ssid: 'Livebox-26E0' },
	};
	const radios = [{ radio: 'radio0', band: '2g', ap: [] }, { radio: 'radio1', band: '5g', ap: ['Orbo'] }];

	global.FAKE = router();
	global.FAKE.sta = true;
	global.FAKE.uciconf = { wireless };
	global.FAKE.files['/sys/class/net/phy1-sta0/address'] = 'aa:bb:cc:dd:ee:01\n';
	eq(call('wwanInfo', {}), [0, {
		connected: true, radios, radio: 'radio1', band: '5g', bssid: 'A4:3E:51:00:26:E1', ssid: 'Livebox-26E0',
		channel: 44, signal: -58, quality: 74, macaddr: 'AA:BB:CC:DD:EE:01',
	}]);
	ok('iwinfo.info:phy1-sta0' in global.FAKE.log, 'asked iwinfo about the station');

	// The station is not up: no iwinfo call.
	global.FAKE = router();
	global.FAKE.uciconf = { wireless };
	eq(call('wwanInfo', {}), [0, { connected: false, radios, radio: 'radio1', band: '5g' }]);
	ok(!length(filter(global.FAKE.log, (l) => match(l, /^iwinfo/))), 'no iwinfo call');
});

test('detect validates the device name first', () => {
	global.FAKE = router();
	eq(call('detect', {}), [2, { error: { kind: 'invalid', message: 'device required', fields: { device: 'required' } } }]);
	eq(call('detect', { device: 'eth1;reboot' }), [2, { error: { kind: 'invalid', message: 'bad device name', fields: { device: 'bad-value' } } }]);
	eq(call('detect', { device: '../../etc' })[1].error.fields, { device: 'bad-value' });
	ok(!length(global.FAKE.log), 'nothing called');
});

/* ── captive portal (#185) ───────────────────────────────────────────── */

const WWAN = {
	interface: [
		{ interface: 'lan', up: true, 'ipv4-address': [{ address: '192.168.1.1', mask: 24 }] },
		{ interface: 'wwan', up: true, l3_device: 'phy0-sta0', 'dns-server': ['10.1.0.1'], route: [{ target: '0.0.0.0', mask: 0, nexthop: '10.1.0.1' }] },
	],
};

function hotspot(dump) {
	const F = router(), base = F.call;

	F.call = (object, method, args) => object == 'network.interface' ? dump : base(object, method, args);
	F.popen = () => ({ out: '', rc: 0 });
	F.uciconf = { orbo: {}, uhttpd: {}, mwan3: {} };
	// DNS: the query with the response bit, one answer (a pointer to the name), A 10.1.0.1.
	F.peer = (address, port, data) => port == 53
		? substr(data, 0, 2) + chr(0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 0) + substr(data, 12) + chr(0xc0, 12, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 10, 1, 0, 1)
		: 'HTTP/1.1 302 Found\r\nLocation: http://login.hotel.example/?id=1\r\n\r\n';
	return F;
}

test('portalCheck asks the hotspot DNS, then the check server, over the Wi-Fi uplink only', () => {
	global.FAKE = hotspot(WWAN);

	eq(call('portalCheck', {}), [0, { state: 'portal', url: 'http://login.hotel.example/?id=1' }]);
	eq(global.FAKE.connects, [
		{ address: '10.1.0.1', port: 53, device: 'phy0-sta0', mark: 0x3f00 },
		{ address: '10.1.0.1', port: 80, device: 'phy0-sta0', mark: 0x3f00 },
	]);
});

test('portalCheck: not connected sends nothing; no DNS answer; no HTTP answer', () => {
	global.FAKE = hotspot({ interface: [{ interface: 'wwan', up: false }] });
	eq(call('portalCheck', {}), [0, { state: 'not-connected' }]);
	eq(global.FAKE.connects, null);

	global.FAKE = hotspot(WWAN);
	global.FAKE.peer = () => null;
	eq(call('portalCheck', {}), [0, { state: 'offline', reason: 'dns' }]);

	const dns = hotspot(WWAN).peer;

	global.FAKE = hotspot(WWAN);
	global.FAKE.peer = (a, port, data) => port == 53 ? dns(a, port, data) : null;
	eq(call('portalCheck', {}), [0, { state: 'offline', reason: 'no-answer' }]);
});

test('portalOpen lets only the calling device through; portalClose removes everything', () => {
	global.FAKE = hotspot(WWAN);
	eq(call('portalOpen', {})[1].error.fields, { client: 'not-found' }, 'no connection to Orbo');
	ok(!length(filter(global.FAKE.cmds, (c) => index(c, 'nft') >= 0)), 'nothing changed');

	global.FAKE.files['/proc/net/arp'] = 'IP address HW type Flags HW address Mask Device\n192.168.1.50 0x1 0x2 aa:bb:cc:00:00:01 * br-lan\n';
	global.FAKE.files['/proc/net/tcp'] = '   0: 0101A8C0:22B8 3201A8C0:D431 01 00000000:00000000 00:00000000 00000000     0        0 4242 1\n';
	eq(call('portalOpen', {}), [0, { client: '192.168.1.50', seconds: 600, router: '192.168.1.1' }]);
	ok(length(filter(global.FAKE.cmds, (c) => index(c, 'aa:bb:cc:00:00:01 timeout 600s') >= 0)) == 1, 'in the set');

	eq(call('portalClose', {}), [0, { closed: true }]);
	ok(index(global.FAKE.cmds[-1], 'nft delete table inet orbo_portal') >= 0);
});

test('portalOpen: uplink down → conflict; a failing command is undone', () => {
	global.FAKE = hotspot({ interface: [] });
	eq(call('portalOpen', {})[1].error.kind, 'conflict');

	global.FAKE = hotspot(WWAN);
	global.FAKE.files['/proc/net/arp'] = 'IP address HW type Flags HW address Mask Device\n192.168.1.50 0x1 0x2 aa:bb:cc:00:00:01 * br-lan\n';
	global.FAKE.files['/proc/net/tcp'] = '   0: 0101A8C0:22B8 3201A8C0:D431 01 00000000:00000000 00:00000000 00000000     0        0 4242 1\n';
	global.FAKE.popen = (cmd) => index(cmd, 'nft -f') >= 0 ? { out: 'syntax error\n', rc: 1 } : { out: '', rc: 0 };
	eq(call('portalOpen', {})[1].error.message, 'syntax error');
	ok(index(global.FAKE.cmds[-1], 'nft delete table inet orbo_portal') >= 0, 'undone');
});

/* ── status: the Wi-Fi uplink's link rate (#292) ─────────────────────── */

// rpcd-mod-iwinfo on the station of a Wi-Fi uplink to a Livebox (5 GHz, VHT80).
const ASSOC = { results: [{ mac: 'E4:5D:51:12:34:56', signal: -58, noise: -92, inactive: 10, connected_time: 3612,
	rx: { ht: false, vht: true, he: false, mhz: 80, rate: 866700, mcs: 9, '40mhz': false, short_gi: true, nss: 2 },
	tx: { ht: false, vht: true, he: false, mhz: 80, rate: 780000, mcs: 8, '40mhz': false, short_gi: true, nss: 2 } }] };
const INFO = { phy: 'phy1', ssid: 'Livebox-1234', bssid: 'E4:5D:51:12:34:56', mode: 'Client', channel: 36, frequency: 5180, signal: -58, noise: -92, bitrate: 780000 };

function sta(dump) {
	const F = router(), base = F.call, base_defer = F.defer;

	F.call = (object, method, args) => object == 'network.interface' && method == 'dump' ? dump : base(object, method, args);
	F.uciconf = { network: { wwan: { '.type': 'interface', proto: 'dhcp' } }, orbo: {}, mwan3: {} };
	F.defer = (object, method, args, cb) => {
		if (object != 'iwinfo' || !(method in ['assoclist', 'info']))
			return base_defer(object, method, args, cb);

		push(F.log, `${object}.${method}:${args.device}`);
		push(F.queue, () => F.inject[method] ? cb(UBUS_STATUS_NOT_FOUND, null) : cb(UBUS_STATUS_OK, method == 'info' ? INFO : ASSOC));
		return 'deferred';
	};
	return F;
}

const STA_DUMP = { interface: [{ interface: 'wwan', up: true, uptime: 60, device: 'phy1-sta0', 'ipv4-address': [{ address: '192.168.1.24', mask: 24 }] }] };

test('status: the Wi-Fi uplink gets its link rate from iwinfo on its station', () => {
	global.FAKE = sta(STA_DUMP);

	const r = call('status', {});

	eq(r[0], 0);
	eq(r[1].uplinks[0].link, { down: 866700000, up: 780000000, signal: -58, band: '5g' });
	eq(filter(global.FAKE.log, (l) => match(l, /^iwinfo/)), ['iwinfo.assoclist:phy1-sta0', 'iwinfo.info:phy1-sta0']);
});

test('status: no assoclist falls back to the info bit rate; both failing or down leaves no link', () => {
	global.FAKE = sta(STA_DUMP);
	global.FAKE.inject.assoclist = true;
	eq(call('status', {})[1].uplinks[0].link, { up: 780000000, signal: -58, band: '5g' });

	global.FAKE = sta(STA_DUMP);
	global.FAKE.inject.assoclist = true;
	global.FAKE.inject.info = true;
	eq(call('status', {})[1].uplinks[0].link, null);

	global.FAKE = sta({ interface: [{ interface: 'wwan', up: false }] });
	eq(call('status', {})[1].uplinks[0].link, null);
	ok(!length(filter(global.FAKE.log, (l) => match(l, /^iwinfo/))), 'no iwinfo call while down');
});

/* ── live view (#308) ────────────────────────────────────────────────── */

const LIVE_DIR = '/tmp/orbo/quality';

function live_router() {
	const F = router();
	const call0 = F.call;

	F.call = (object, method, args) => {
		if (object == 'network.interface' && method == 'dump')
			return { interface: [{ interface: 'wan', up: true, l3_device: 'wan', proto: 'dhcp', 'ipv4-address': [{ address: '84.12.53.201', mask: 24 }], route: [{ target: '0.0.0.0', mask: 0, nexthop: '84.12.53.1' }] }] };

		return call0(object, method, args);
	};
	F.dirs = {};
	F.wall = time(); // the lock's mtime (fake mkdir)
	F.uciconf = { network: { wan: { '.type': 'interface', '.name': 'wan', '.index': 0, proto: 'dhcp', device: 'wan' } } };

	return F;
}

test('qualityLive: nothing pinged while connection quality is off', () => {
	global.FAKE = live_router();
	global.FAKE.uciconf.orbo = { quality: { '.type': 'quality', '.name': 'quality', '.index': 0, enabled: '0' } };
	eq(call('qualityLive', {}), [0, { enabled: false, interval: 2, uplinks: [] }]);
	ok(!length(global.FAKE.cmds ?? []), 'no command');
});

test('qualityLive: returns the last round and starts the next one in the background', () => {
	global.FAKE = live_router();
	global.FAKE.files[`${LIVE_DIR}/live`] = `t ${time()}\nwan up 1.1.1.1 start\nwan up 1.1.1.1 64 bytes from 1.1.1.1: seq=0 ttl=57 time=9.000 ms\nwan up 1.1.1.1 1 packets transmitted, 1 packets received, 0% packet loss\n`;

	const r = call('qualityLive', {});

	eq(r[1].uplinks, [{ interface: 'wan', state: 'up', targets: ['1.1.1.1'], loss: 0, ms: 9 }]);
	eq(length(global.FAKE.cmds), 1);
	ok(match(global.FAKE.cmds[0], /ping -c 1 -W 1 -w 2 -I wan 1\.1\.1\.1 .*rmdir \/tmp\/orbo\/quality\/live\.lock \) <\/dev\/null >\/dev\/null 2>&1 &$/), global.FAKE.cmds[0]);
	ok(global.FAKE.dirs[`${LIVE_DIR}/live.lock`], 'locked while the round runs');

	// A round running: no second one.
	call('qualityLive', {});
	eq(length(global.FAKE.cmds), 1);

	// A lock left by a round that died is ignored.
	global.FAKE.dirs[`${LIVE_DIR}/live.lock`] = time() - 60;
	call('qualityLive', {});
	eq(length(global.FAKE.cmds), 2);
});

done();
