// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Temperature sensors (#365): the kernel's thermal zones and hwmon chips, read from sysfs. Nothing is
// guessed: a router without sensors has an empty list, a reading that makes no sense is left out,
// and a sensor is only "hot" against the critical threshold it gives itself. No daemon, no history.
// Installed as /usr/share/ucode/orbo/sensors.uc ('orbo.sensors').
//
// The fs module is passed in (`read(fs)`) so the host unit tests can use an in-memory one.

'use strict';

const THERMAL = '/sys/class/thermal';
const HWMON = '/sys/class/hwmon';

/** Readings outside this range (degrees Celsius), or exactly 0, are a sensor that is off or broken. */
const MIN_C = -30, MAX_C = 130;
/** A critical threshold outside this range is a driver's placeholder. */
const CRIT_MIN = 50, CRIT_MAX = 150;
/** Within this many degrees of the critical threshold: "warm". */
const WARM = 10;
/** The notification is allowed again once this many degrees under the threshold. */
const HYSTERESIS = 5;
const MAX_SENSORS = 32;

/** Millidegrees (sysfs text) → degrees with one decimal, or null. */
function degrees(text, lo, hi) {
	const s = trim(text ?? '');

	if (!match(s, /^-?[0-9]{1,7}$/))
		return null;

	const m = +s;

	if (m == 0 || m < lo * 1000 || m > hi * 1000)
		return null;

	return int((m + (m < 0 ? -50 : 50)) / 100) / 10.0;
}

/** What a sensor measures, from its driver or zone name. */
function kind(name) {
	name = lc(name ?? '');

	if (match(name, /(ath1[0-9]k|mt7[0-9]|mt76|iwlwifi|wifi|wlan|wcss|phy[0-9])/))
		return 'wifi';

	if (match(name, /sfp/))
		return 'sfp';

	if (match(name, /(nvme|drivetemp)/))
		return 'disk';

	if (match(name, /(cpu|core|soc|package|cluster|k10temp|x86_pkg)/))
		return 'cpu';

	return 'other';
}

/** `critical` when at its own threshold, `warm` just under it, else `ok` (also without a threshold). */
function level(c, crit) {
	return crit == null ? 'ok' : (c >= crit ? 'critical' : (c >= crit - WARM ? 'warm' : 'ok'));
}

function sensor(id, name, k, c, crit) {
	const s = { id, name: substr(name, 0, 40), kind: k, c, level: level(c, crit) };

	if (crit != null)
		s.crit = crit;

	return s;
}

function names(fs, dir, re) {
	return sort(filter(fs.lsdir(dir) ?? [], (n) => match(n, re)));
}

function zone_crit(fs, dir) {
	for (let i = 0; i < 12; i++) {
		const t = fs.readfile(`${dir}/trip_point_${i}_type`);

		if (t == null)
			break;

		if (trim(t) == 'critical')
			return degrees(fs.readfile(`${dir}/trip_point_${i}_temp`), CRIT_MIN, CRIT_MAX);
	}

	return null;
}

/** Every sensor with a sensible reading: [{ id, name, kind, c, crit?, level }]. */
function read(fs) {
	const out = [];

	for (let z in names(fs, THERMAL, /^thermal_zone[0-9]+$/)) {
		const dir = `${THERMAL}/${z}`;
		const c = degrees(fs.readfile(`${dir}/temp`), MIN_C, MAX_C);

		if (c == null)
			continue;

		const name = trim(fs.readfile(`${dir}/type`) ?? '') || z;

		push(out, sensor(z, name, kind(name), c, zone_crit(fs, dir)));
	}

	for (let h in names(fs, HWMON, /^hwmon[0-9]+$/)) {
		const dir = `${HWMON}/${h}`;

		// The thermal core shows each zone as a hwmon chip too: already listed above.
		if (index(fs.realpath(dir) ?? '', '/thermal_zone') >= 0)
			continue;

		const chip = trim(fs.readfile(`${dir}/name`) ?? '') || h;

		for (let f in names(fs, dir, /^temp[0-9]+_input$/)) {
			const base = substr(f, 0, length(f) - 6);
			const c = degrees(fs.readfile(`${dir}/${f}`), MIN_C, MAX_C);

			if (c == null)
				continue;

			const label = trim(fs.readfile(`${dir}/${base}_label`) ?? '');
			const name = label ? `${chip} ${label}` : chip;

			push(out, sensor(`${h}.${base}`, name, kind(name), c,
				degrees(fs.readfile(`${dir}/${base}_crit`), CRIT_MIN, CRIT_MAX)));
		}
	}

	return slice(out, 0, MAX_SENSORS);
}

/**
 * The notice for a sensor that reached its own critical threshold, once until every sensor is
 * HYSTERESIS degrees under its own (`state.hot`). → notification item or null.
 */
function hot_item(state, sensors, now) {
	let worst = null, near = false;

	for (let s in sensors ?? []) {
		if (s.crit == null)
			continue;

		if (s.c >= s.crit && (worst == null || s.c - s.crit > worst.c - worst.crit))
			worst = s;

		if (s.c > s.crit - HYSTERESIS)
			near = true;
	}

	if (worst && !state.hot) {
		state.hot = true;
		return { event: 'temperature', kind: 'high', ts: now, p: { sensor: worst.name, c: int(worst.c), crit: int(worst.crit) } };
	}

	if (!near)
		delete state.hot;

	return null;
}

export { read, hot_item, kind, degrees, level };
