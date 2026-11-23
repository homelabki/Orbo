// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of orbo.mesh (#30, router/lib/orbo/mesh.uc): codes, expiry, lockout, backhaul config,
// what the main router hands over, the node's join input and the scan filter.

'use strict';

import { test, eq, ok, done } from 't';
import * as M from 'orbo.mesh';

const MESH = { mesh_id: 'orbo-orbo-home-3fa2', key: 'k3ykeykeykeykeykeykeykeykeykeyke' };

function bytes(list_) {
	return join('', map(list_, (b) => chr(b)));
}

test('codes: 6 digits from 3 bytes, biased values rejected', () => {
	eq(M.code_from(bytes([0, 0, 0])), '000000');
	eq(M.code_from(bytes([0x01, 0x02, 0x03])), '066051');
	eq(M.code_from(bytes([0xf4, 0x23, 0xff])), '999999', '15999999 is the last accepted value');
	eq(M.code_from(bytes([0xf4, 0x24, 0x00])), null, '16000000 is rejected');
	eq(M.code_from(bytes([0xff, 0xff, 0xff, 0x00, 0x30, 0x39])), '012345', 'next 3 bytes after a rejection');
	eq(M.code_from(bytes([1, 2])), null, 'not enough bytes');
	eq(M.code_from(null), null);
});

test('codes: uniform over many random-looking inputs', () => {
	let seen = 0, x = 12345;
	const digits = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0];

	for (let i = 0; i < 300; i++) {
		const b = [];

		for (let j = 0; j < 6; j++) {
			x = (x * 1103515245 + 12345) % 2147483648;
			push(b, (x >> 16) & 255);
		}

		const c = M.code_from(bytes(b));

		if (c == null)
			continue;

		seen++;
		ok(match(c, /^[0-9]{6}$/), `six digits: ${c}`);
		digits[+substr(c, 0, 1)]++;
	}

	ok(seen > 280);
	ok(length(filter(digits, (n) => n == 0)) == 0, 'every leading digit occurs');
});

test('keys and tickets', () => {
	const seed = [];

	for (let i = 0; i < 64; i++)
		push(seed, i * 7 % 256);

	const k = M.token_from(bytes(seed), 32);

	eq(length(k), 32);
	ok(match(k, /^[a-z2-9]{32}$/));
	eq(M.token_from(bytes([1, 2, 3]), 32), null);
	eq(M.token_from(bytes([255, 0]), 2), '9a', 'all bytes usable with 32 symbols');
	eq(M.hex_of(bytes([0, 15, 255])), '000fff');
});

test('normalize_code and constant-time compare', () => {
	eq(M.normalize_code('482 913'), '482913');
	eq(M.normalize_code(' 482-913 '), '482913');
	eq(M.normalize_code('48291'), null);
	eq(M.normalize_code('4829134'), null);
	eq(M.normalize_code('48291a'), null);
	eq(M.normalize_code(482913), null);
	ok(M.code_equal('482913', '482913'));
	ok(!M.code_equal('482913', '482914'));
	ok(!M.code_equal('482913', '082913'));
	ok(!M.code_equal('482913', '48291'));
	ok(!M.code_equal('482913', '4829130'));
	ok(!M.code_equal('482913', null));
});

test('pairing lifecycle: waiting, expired at 600 s', () => {
	const p = M.new_pairing('482913', 1795350000, 100, MESH);

	eq(M.view(p, 100), { code: '482913', expires: 1795350600, seconds_left: 600, state: 'waiting' });
	eq(M.view(p, 699), { code: '482913', expires: 1795350600, seconds_left: 1, state: 'waiting' });
	eq(M.view(p, 700).state, 'expired');
	eq(M.view(p, 900).seconds_left, 0);
	eq(p.mesh_id, MESH.mesh_id);
	eq(p.mesh_key, MESH.key);
});

test('attempt: the right code pairs once', () => {
	const p = M.new_pairing('482913', 1795350000, 100, MESH);
	const node = { hostname: 'Upstairs', model: 'Orbo Demo AX3000', mac: 'AA:BB:CC:00:11:22' };
	const r = M.attempt(p, { mesh_id: MESH.mesh_id, code: '482 913', node }, 200);

	eq(r.result, 'ok');
	eq(r.pairing.node, { hostname: 'Upstairs', mac: 'aa:bb:cc:00:11:22', model: 'Orbo Demo AX3000' });
	eq(M.view(r.pairing, 210).state, 'paired');
	eq(M.view(r.pairing, 900).state, 'paired', 'paired stays paired');

	const again = M.attempt(r.pairing, { mesh_id: MESH.mesh_id, code: '482913' }, 220);

	eq(again.result, 'rejected', 'single use');
	eq(again.pairing, r.pairing);
});

test('attempt: expiry, mesh id, malformed codes', () => {
	const p = M.new_pairing('482913', 1795350000, 100, MESH);

	eq(M.attempt(p, { mesh_id: MESH.mesh_id, code: '482913' }, 700).result, 'expired');
	eq(M.attempt(p, { mesh_id: MESH.mesh_id, code: '000000' }, 700).result, 'expired', 'expired whatever the code: no oracle');
	eq(M.attempt(p, { mesh_id: 'orbo-other-0000', code: '482913' }, 200), { result: 'not-found', pairing: p });
	eq(M.attempt(p, { mesh_id: MESH.mesh_id, code: 'abc' }, 200), { result: 'bad-value', pairing: p });
	eq(M.attempt(null, { mesh_id: MESH.mesh_id, code: '482913' }, 200), { result: 'rejected', pairing: null });
	eq(M.attempt_fields('expired'), { code: 'expired' });
	eq(M.attempt_fields('not-found'), { mesh_id: 'not-found' });
	eq(M.attempt_fields('rejected'), { code: 'rejected' });
});

test('attempt: lockout after 5 wrong codes, one try per 2 s', () => {
	let p = M.new_pairing('482913', 1795350000, 100, MESH), t = 100;

	for (let i = 1; i <= 4; i++) {
		t += 2;

		const r = M.attempt(p, { mesh_id: MESH.mesh_id, code: '111111' }, t);

		eq(r.result, 'rejected');
		eq(r.pairing.failures, i);
		p = r.pairing;
	}

	// Within 2 s of a wrong code even the right one is refused, and it does not count.
	const fast = M.attempt(p, { mesh_id: MESH.mesh_id, code: '482913' }, t + 1);

	eq(fast.result, 'rejected');
	eq(fast.pairing.failures, 4);

	const fifth = M.attempt(p, { mesh_id: MESH.mesh_id, code: '111111' }, t + 2);

	eq(fifth, { result: 'rejected', pairing: null }, 'the 5th wrong code cancels the pairing');
	eq(M.attempt(fifth.pairing, { mesh_id: MESH.mesh_id, code: '482913' }, t + 10).result, 'rejected', 'and the right code no longer works');

	// The right code after 4 failures still works.
	eq(M.attempt(p, { mesh_id: MESH.mesh_id, code: '482913' }, t + 2).result, 'ok');
});

test('sanitize_node keeps safe values only', () => {
	eq(M.sanitize_node(null), { hostname: 'node', mac: '00:00:00:00:00:00' });
	eq(M.sanitize_node({ hostname: 'bad host; rm', model: 'x\ny', mac: 'nope' }), { hostname: 'node', mac: '00:00:00:00:00:00' });
	eq(M.sanitize_node({ hostname: 'upstairs', model: 'GL.iNet MT6000', mac: '02:00:00:00:00:01' }),
		{ hostname: 'upstairs', mac: '02:00:00:00:00:01', model: 'GL.iNet MT6000' });
});

test('mesh ids carry the main router hostname', () => {
	eq(M.mesh_id_for('Orbo-Home', '3fa2'), 'orbo-orbo-home-3fa2');
	eq(M.mesh_id_for('My Router!', 'beef'), 'orbo-my-router-beef');
	eq(M.mesh_id_for('', 'beef'), 'orbo-beef');
	ok(length(M.mesh_id_for('a-very-long-hostname-that-goes-on-and-on', 'beef')) <= 32);
	eq(M.hostname_of('orbo-orbo-home-3fa2'), 'orbo-home');
	eq(M.hostname_of('orbo-beef'), null);
	eq(M.hostname_of('freifunk'), null);
	ok(M.is_orbo_mesh('orbo-x'));
	ok(!M.is_orbo_mesh('orbo-'));
	ok(!M.is_orbo_mesh('mesh'));
});

const WIRELESS = {
	radio0: { '.type': 'wifi-device', '.name': 'radio0', '.index': 0, band: '2g', channel: '1', country: 'FR' },
	radio1: { '.type': 'wifi-device', '.name': 'radio1', '.index': 1, band: '5g', channel: '36', htmode: 'HE80', disabled: '1' },
	home_2g: { '.type': 'wifi-iface', '.name': 'home_2g', '.index': 2, device: 'radio0', mode: 'ap', network: 'lan', ssid: 'Orbo-Home', encryption: 'sae-mixed', key: 'maple-harbor-7319', ieee80211r: '1', mobility_domain: '4f57', ft_over_ds: '0' },
	home_5g: { '.type': 'wifi-iface', '.name': 'home_5g', '.index': 3, device: 'radio1', mode: 'ap', network: ['lan'], ssid: 'Orbo-Home', encryption: 'sae-mixed', key: 'maple-harbor-7319' },
	guest_2g: { '.type': 'wifi-iface', '.name': 'guest_2g', '.index': 4, device: 'radio0', network: 'guest', ssid: 'Orbo-Guest', encryption: 'psk2', key: 'sunny-guest-2026', isolate: '1' },
	iot_2g: { '.type': 'wifi-iface', '.name': 'iot_2g', '.index': 5, device: 'radio0', network: 'iot', ssid: 'Orbo-IoT', encryption: 'none', hidden: '1', disabled: '1' },
	wwan: { '.type': 'wifi-iface', '.name': 'wwan', '.index': 6, device: 'radio0', mode: 'sta', network: 'wwan', ssid: 'Upstream' },
};

test('backhaul ops: 802.11s with SAE on the 5 GHz radio, radio turned on', () => {
	eq(M.find_mesh(WIRELESS), null);
	eq(M.backhaul_radio(WIRELESS).name, 'radio1');
	eq(M.mesh_ops(WIRELESS, MESH), [
		{ op: 'add', config: 'wireless', type: 'wifi-iface', name: 'mesh0', values: {
			device: 'radio1', mode: 'mesh', mesh_id: MESH.mesh_id, encryption: 'sae', key: MESH.key, network: 'lan', mesh_fwding: '1',
		} },
		{ op: 'set', config: 'wireless', section: 'radio1', values: { disabled: '0' } },
	]);
	eq(M.mesh_ops({}, MESH), [], 'no radio: nothing to stage');
	eq(M.mesh_ops({ radio0: WIRELESS.radio0 }, MESH)[0].values.device, 'radio0', 'falls back to the only radio');
	eq(length(M.mesh_ops({ radio0: WIRELESS.radio0 }, MESH)), 1, 'an enabled radio is left alone');
	eq(M.mesh_ops({ ...WIRELESS, mesh0: { '.type': 'wifi-iface', mode: 'ap' } }, MESH)[0].name, 'orbo_mesh0', 'a section called mesh0 that is not a mesh');

	const w = { ...WIRELESS, mesh0: { '.type': 'wifi-iface', '.name': 'mesh0', '.index': 9, device: 'radio1', mode: 'mesh', mesh_id: 'orbo-x-0001', encryption: 'sae', key: 'abc' } };

	eq(M.find_mesh(w), { section: 'mesh0', mesh_id: 'orbo-x-0001', key: 'abc', device: 'radio1' });
});

test('wifi_export: networks, roaming, backhaul channel', () => {
	const usteer = { cfg1: { '.type': 'usteer', '.name': 'cfg1', '.index': 0, network: 'lan', syslog: '1', min_snr: '20', roam_scan_snr: '-65' } };
	const w = M.wifi_export({ wireless: WIRELESS, usteer });

	eq(w.country, 'FR');
	eq(w.networks, [
		{ network: 'lan', enabled: true, ssid: 'Orbo-Home', encryption: 'sae-mixed', bands: ['2g', '5g'], key: 'maple-harbor-7319' },
		{ network: 'guest', enabled: true, ssid: 'Orbo-Guest', encryption: 'psk2', bands: ['2g'], key: 'sunny-guest-2026' },
		{ network: 'iot', enabled: false, ssid: 'Orbo-IoT', encryption: 'none', bands: ['2g'], hidden: true },
	]);
	eq(w.roaming, {
		ap: { ieee80211r: '1', mobility_domain: '4f57', ft_over_ds: '0' },
		usteer: { network: 'lan', syslog: '1', min_snr: '20', roam_scan_snr: '-65' },
	});
	eq(w.mesh, { band: '5g', channel: '36', htmode: 'HE80' });
	eq(M.wifi_export({}), { country: 'US', networks: [], roaming: { ap: {} } });

	const p = M.new_pairing('482913', 1795350000, 100, MESH);
	const out = M.pair_payload(p, { wireless: WIRELESS, usteer }, 'orbo-home');

	eq(out.mesh_id, MESH.mesh_id);
	eq(out.mesh_key, MESH.key);
	eq(out.main, { hostname: 'orbo-home' });
	eq(length(out.wifi.networks), 3);
});

test('join_args', () => {
	eq(M.join_args({ mesh_id: 'orbo-mesh', code: '482 913', backhaul: 'wireless', address: '' }),
		[{ mesh_id: 'orbo-mesh', code: '482913', backhaul: 'wireless' }, null]);
	eq(M.join_args({ mesh_id: 'orbo-mesh', code: '482913', backhaul: 'wired', address: '192.168.1.1' })[0].address, '192.168.1.1');
	eq(M.join_args({ mesh_id: '', code: '', backhaul: '' }), [null, { mesh_id: 'required', code: 'required', backhaul: 'required' }]);
	eq(M.join_args({ mesh_id: 'orbo mesh', code: '12345', backhaul: 'cable', address: '1.2.3.4; reboot' }),
		[null, { mesh_id: 'bad-value', code: 'bad-value', backhaul: 'bad-value', address: 'bad-value' }]);
	eq(M.join_args({ mesh_id: 'orbo-mesh', code: '482913', backhaul: 'wired', address: '300.1.1.1' })[1], { address: 'bad-value' });
});

test('candidates: hint, gateways, never our own address', () => {
	const dump = { interface: [
		{ interface: 'lan', up: true, 'ipv4-address': [{ address: '192.168.1.1', mask: 24 }], route: [] },
		{ interface: 'wan', up: true, 'ipv4-address': [{ address: '192.168.1.163', mask: 24 }],
			route: [{ target: '0.0.0.0', mask: 0, nexthop: '192.168.1.1' }] },
		{ interface: 'wan2', up: true, 'ipv4-address': [{ address: '10.0.0.5', mask: 24 }],
			route: [{ target: '0.0.0.0', mask: 0, nexthop: '10.0.0.1' }, { target: '10.9.0.0', mask: 16, nexthop: '10.0.0.9' }] },
		{ interface: 'wwan', up: false, route: [{ target: '0.0.0.0', mask: 0, nexthop: '172.16.0.1' }] },
	] };

	eq(M.candidates(dump), ['10.0.0.1'], 'the gateway equal to our own LAN address is skipped');
	eq(M.candidates(dump, '192.168.50.1'), ['192.168.50.1', '10.0.0.1']);
	eq(M.candidates(dump, '10.0.0.1'), ['10.0.0.1'], 'no duplicates');
	eq(M.candidates(null), []);
});

test('pair_request and parse_pair_reply', () => {
	const body = json(M.pair_request('orbo-mesh', '482913', { hostname: 'upstairs', mac: '02:00:00:00:00:01' }));

	eq(body.method, 'call');
	eq(body.params, ['00000000000000000000000000000000', 'orbo.mesh', 'pair', { mesh_id: 'orbo-mesh', code: '482913', node: { hostname: 'upstairs', mac: '02:00:00:00:00:01' } }]);

	const payload = { mesh_id: 'orbo-mesh', mesh_key: 'k', main: { hostname: 'orbo-home' }, wifi: { country: 'FR', networks: [] } };

	eq(M.parse_pair_reply(sprintf('%J', { jsonrpc: '2.0', id: 1, result: [0, payload] })), { ok: payload });
	eq(M.parse_pair_reply('{"jsonrpc":"2.0","id":1,"result":[2,{"error":{"kind":"invalid","message":"pairing refused","fields":{"code":"rejected"}}}]}'), { fields: { code: 'rejected' } });
	eq(M.parse_pair_reply('{"jsonrpc":"2.0","id":1,"result":[2,{"error":{"kind":"invalid","fields":{"code":"expired"}}}]}'), { fields: { code: 'expired' } });
	eq(M.parse_pair_reply('{"jsonrpc":"2.0","id":1,"result":[2,{"error":{"kind":"invalid","fields":{"mesh_id":"not-found"}}}]}'), { fields: { mesh_id: 'not-found' } });
	eq(M.parse_pair_reply('{"jsonrpc":"2.0","id":1,"result":[9,{"error":{"kind":"unknown","message":"x"}}]}'), { fields: { code: 'rejected' } });
	eq(M.parse_pair_reply('{"jsonrpc":"2.0","id":1,"error":{"code":-32002,"message":"Access denied"}}'), null, 'not an Orbo main router');
	eq(M.parse_pair_reply('{"jsonrpc":"2.0","id":1,"result":[0,{"mesh_id":"x"}]}'), null, 'incomplete payload');
	eq(M.parse_pair_reply('<html>'), null);
	eq(M.parse_pair_reply(null), null);
});

test('join_record is the wizard ticket; join_view has no secrets', () => {
	const payload = M.pair_payload(M.new_pairing('482913', 0, 0, MESH), { wireless: WIRELESS }, 'orbo-home');
	const rec = M.join_record(payload, '192.168.1.1', 'ab12', 1795350000);

	eq(sort(keys(rec)), ['expires', 'main', 'mesh_id', 'mesh_key', 'ticket', 'wifi']);
	eq(rec.expires, 1795350600);
	eq(rec.main, { hostname: 'orbo-home', address: '192.168.1.1' });
	eq(rec.mesh_key, MESH.key);
	eq(M.join_view(rec), {
		mesh_id: MESH.mesh_id,
		main: { hostname: 'orbo-home', address: '192.168.1.1' },
		networks: ['Orbo-Home', 'Orbo-Guest', 'Orbo-IoT'],
		ticket: 'ab12',
		expires: 1795350600,
	});
	ok(index(sprintf('%J', M.join_view(rec)), 'maple') < 0, 'no Wi-Fi password in the view');
	ok(index(sprintf('%J', M.join_view(rec)), MESH.key) < 0, 'no mesh key in the view');
});

test('scan_results: Orbo mesh points only, merged, strongest first', () => {
	const r0 = [
		{ ssid: 'orbo-orbo-home-3fa2', bssid: '02:00:00:00:00:01', mode: 'Mesh Point', channel: 36, mhz: 5180, signal: -71, quality: 39, quality_max: 70 },
		{ ssid: 'Orbo-Home', bssid: '02:00:00:00:00:02', mode: 'Master', channel: 36, signal: -50, quality: 60, quality_max: 70 },
		{ ssid: 'freifunk', mode: 'Mesh Point', channel: 1, signal: -40, quality: 70, quality_max: 70 },
	];
	const r1 = [
		{ ssid: 'orbo-orbo-home-3fa2', bssid: '02:00:00:00:00:03', mode: 'Mesh Point', channel: 44, signal: -58, quality: 52, quality_max: 70 },
		{ ssid: 'orbo-neighbour-0001', mode: 'Mesh Point', channel: 6, band: 2, signal: -80, quality: 30, quality_max: 70 },
	];

	eq(M.scan_results([r0, r1]), [
		{ mesh_id: 'orbo-orbo-home-3fa2', name: 'orbo-home mesh', main: { hostname: 'orbo-home' }, band: '5g', signal: -58, quality: 74 },
		{ mesh_id: 'orbo-neighbour-0001', name: 'neighbour mesh', main: { hostname: 'neighbour' }, band: '2g', signal: -80, quality: 43 },
	]);
	eq(M.scan_results([]), []);
	eq(M.scan_results(null), []);
});

test('has_mesh_support reads the apk database', () => {
	ok(M.has_mesh_support('C:Q1abc\nP:wpad-mesh-mbedtls\nV:2025\n'));
	ok(M.has_mesh_support('P:wpad-openssl\n'));
	ok(M.has_mesh_support('P:wpa-supplicant-mesh-wolfssl\n'));
	ok(!M.has_mesh_support('P:wpad-basic-mbedtls\n'));
	ok(!M.has_mesh_support('P:wpad-mesh-mbedtls-dev\n'));
	ok(!M.has_mesh_support(null));
});

done();
