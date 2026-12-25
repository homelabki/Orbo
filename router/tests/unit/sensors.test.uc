// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Temperature sensors (#365): router/lib/orbo/sensors.uc against a fake sysfs.

'use strict';

import { test, eq, ok, done } from 't';
import * as fs from 'fs';
import * as SE from 'orbo.sensors';

const TZ = '/sys/class/thermal', HW = '/sys/class/hwmon';

function sysfs() {
	global.FAKE = {
		listings: {
			[TZ]: ['cooling_device0', 'thermal_zone0', 'thermal_zone1', 'thermal_zone2'],
			[HW]: ['hwmon0', 'hwmon1'],
			[`${HW}/hwmon0`]: ['name', 'temp1_input'],
			[`${HW}/hwmon1`]: ['name', 'temp1_input', 'temp2_input', 'temp2_label', 'temp2_crit'],
		},
		links: { [`${HW}/hwmon0`]: '/sys/devices/virtual/thermal/thermal_zone0/hwmon0' },
		files: {
			[`${TZ}/thermal_zone0/type`]: 'cpu-thermal\n',
			[`${TZ}/thermal_zone0/temp`]: '51234\n',
			[`${TZ}/thermal_zone0/trip_point_0_type`]: 'passive\n',
			[`${TZ}/thermal_zone0/trip_point_0_temp`]: '95000\n',
			[`${TZ}/thermal_zone0/trip_point_1_type`]: 'critical\n',
			[`${TZ}/thermal_zone0/trip_point_1_temp`]: '110000\n',
			[`${TZ}/thermal_zone1/type`]: 'nss-top\n',
			[`${TZ}/thermal_zone1/temp`]: '0\n',
			[`${TZ}/thermal_zone2/type`]: 'broken\n',
			[`${TZ}/thermal_zone2/temp`]: '-274000\n',
			[`${HW}/hwmon0/name`]: 'cpu_thermal\n',
			[`${HW}/hwmon0/temp1_input`]: '51234\n',
			[`${HW}/hwmon1/name`]: 'ath11k_hwmon\n',
			[`${HW}/hwmon1/temp1_input`]: '60000\n',
			[`${HW}/hwmon1/temp2_input`]: '62000\n',
			[`${HW}/hwmon1/temp2_label`]: 'radio\n',
			[`${HW}/hwmon1/temp2_crit`]: '999000\n',
		},
	};
}

test('zones and hwmon chips, without twins, absurd readings or placeholder limits', () => {
	sysfs();
	eq(SE.read(fs), [
		{ id: 'thermal_zone0', name: 'cpu-thermal', kind: 'cpu', c: 51.2, level: 'ok', crit: 110.0 },
		{ id: 'hwmon1.temp1', name: 'ath11k_hwmon', kind: 'wifi', c: 60.0, level: 'ok' },
		{ id: 'hwmon1.temp2', name: 'ath11k_hwmon radio', kind: 'wifi', c: 62.0, level: 'ok' },
	]);
});

test('no sysfs entry: an empty list', () => {
	global.FAKE = { files: {} };
	eq(SE.read(fs), []);
});

test('level: only against the sensor\'s own threshold', () => {
	eq(SE.level(120, null), 'ok');
	eq(SE.level(99, 110), 'ok');
	eq(SE.level(100, 110), 'warm');
	eq(SE.level(110, 110), 'critical');
});

test('degrees: text that is not a number, or out of range', () => {
	eq(SE.degrees('', -30, 130), null);
	eq(SE.degrees(null, -30, 130), null);
	eq(SE.degrees('N/A', -30, 130), null);
	eq(SE.degrees('131000', -30, 130), null);
	eq(SE.degrees('-5000', -30, 130), -5.0);
});

test('notice: once at the threshold, again only after cooling 5 degrees under it', () => {
	const s = {}, at = (c) => [{ name: 'cpu', c, crit: 100 }, { name: 'wifi', c: 120 }];

	eq(SE.hot_item(s, at(99), 1), null);
	eq(SE.hot_item(s, at(101), 2), { event: 'temperature', kind: 'high', ts: 2, p: { sensor: 'cpu', c: 101, crit: 100 } });
	eq(SE.hot_item(s, at(102), 3), null);
	eq(SE.hot_item(s, at(96), 4), null);
	eq(SE.hot_item(s, at(101), 5), null, 'still close');
	SE.hot_item(s, at(90), 6);
	ok(SE.hot_item(s, at(100), 7));
});

done();
