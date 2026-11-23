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
			return { radio0: { up: true, config: { band: '2g' } }, radio1: { up: true, config: { band: '5g' } } };

		die(`fake ubus: synchronous call to ${object}.${method}`);
	};

	F.defer = (object, method, args, cb) => {
		push(F.log, `${object}.${method}:${args.device}`);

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
	eq(r[1], { results: [{ ssid: 'Cafe', bssid: '02:AA:00:00:00:02', bands: ['2g', '5g'], channel: 36, signal: -55, quality: 79, encryption: 'psk2', radio: 'radio1' }] });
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

test('detect validates the device name first', () => {
	global.FAKE = router();
	eq(call('detect', {}), [2, { error: { kind: 'invalid', message: 'device required', fields: { device: 'required' } } }]);
	eq(call('detect', { device: 'eth1;reboot' }), [2, { error: { kind: 'invalid', message: 'bad device name', fields: { device: 'bad-value' } } }]);
	eq(call('detect', { device: '../../etc' })[1].error.fields, { device: 'bad-value' });
	ok(!length(global.FAKE.log), 'nothing called');
});

done();
