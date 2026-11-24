// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Parental controls (#58), pure logic (router/lib/orbo/parental.uc): POSIX time zones (checked
// against tzdata around every 2026 transition), UCI parsing, schedule windows across midnight and
// the week end, pause expiry, cron lines, crontab merging, the nftables elements,
// events and the staged ops behind setGroup / setSchedule / pause / resume.

'use strict';

import { test, eq, ok, done } from 't';
import * as P from 'orbo.parental';
import { ZONES } from 'orbo.zoneinfo';

const TZ = {};

for (let z in ZONES)
	TZ[z[0]] = z[1];

// [unix time, year, month, day, weekday, hour, minute] from tzdata (Python zoneinfo): every 2026
// transition and the second before it, plus a few ordinary times.
const CASES = {
	'Europe/Paris': [
		[1757200000, 2025, 9, 7, 0, 1, 6],
		[1762000000, 2025, 11, 1, 6, 13, 26],
		[1772953199, 2026, 3, 8, 0, 7, 59],
		[1772953200, 2026, 3, 8, 0, 8, 0],
		[1774745999, 2026, 3, 29, 0, 1, 59],
		[1774746000, 2026, 3, 29, 0, 3, 0],
		[1775311199, 2026, 4, 4, 6, 15, 59],
		[1775311200, 2026, 4, 4, 6, 16, 0],
		[1775318399, 2026, 4, 4, 6, 17, 59],
		[1775318400, 2026, 4, 4, 6, 18, 0],
		[1775357999, 2026, 4, 5, 0, 4, 59],
		[1775358000, 2026, 4, 5, 0, 5, 0],
		[1778000000, 2026, 5, 5, 2, 18, 53],
		[1788000000, 2026, 8, 29, 6, 12, 40],
		[1788667199, 2026, 9, 6, 0, 5, 59],
		[1788667200, 2026, 9, 6, 0, 6, 0],
		[1790431199, 2026, 9, 26, 6, 15, 59],
		[1790431200, 2026, 9, 26, 6, 16, 0],
		[1791043199, 2026, 10, 3, 6, 17, 59],
		[1791043200, 2026, 10, 3, 6, 18, 0],
		[1792889999, 2026, 10, 25, 0, 2, 59],
		[1792890000, 2026, 10, 25, 0, 2, 0],
		[1793512799, 2026, 11, 1, 0, 6, 59],
		[1793512800, 2026, 11, 1, 0, 7, 0],
		[1795350000, 2026, 11, 22, 0, 13, 20],
		[1798000000, 2026, 12, 23, 3, 5, 26],
	],
	'America/New_York': [
		[1757200000, 2025, 9, 6, 6, 19, 6],
		[1762000000, 2025, 11, 1, 6, 8, 26],
		[1772953199, 2026, 3, 8, 0, 1, 59],
		[1772953200, 2026, 3, 8, 0, 3, 0],
		[1774745999, 2026, 3, 28, 6, 20, 59],
		[1774746000, 2026, 3, 28, 6, 21, 0],
		[1775311199, 2026, 4, 4, 6, 9, 59],
		[1775311200, 2026, 4, 4, 6, 10, 0],
		[1775318399, 2026, 4, 4, 6, 11, 59],
		[1775318400, 2026, 4, 4, 6, 12, 0],
		[1775357999, 2026, 4, 4, 6, 22, 59],
		[1775358000, 2026, 4, 4, 6, 23, 0],
		[1778000000, 2026, 5, 5, 2, 12, 53],
		[1788000000, 2026, 8, 29, 6, 6, 40],
		[1788667199, 2026, 9, 5, 6, 23, 59],
		[1788667200, 2026, 9, 6, 0, 0, 0],
		[1790431199, 2026, 9, 26, 6, 9, 59],
		[1790431200, 2026, 9, 26, 6, 10, 0],
		[1791043199, 2026, 10, 3, 6, 11, 59],
		[1791043200, 2026, 10, 3, 6, 12, 0],
		[1792889999, 2026, 10, 24, 6, 20, 59],
		[1792890000, 2026, 10, 24, 6, 21, 0],
		[1793512799, 2026, 11, 1, 0, 1, 59],
		[1793512800, 2026, 11, 1, 0, 1, 0],
		[1795350000, 2026, 11, 22, 0, 7, 20],
		[1798000000, 2026, 12, 22, 2, 23, 26],
	],
	'Australia/Sydney': [
		[1757200000, 2025, 9, 7, 0, 9, 6],
		[1762000000, 2025, 11, 1, 6, 23, 26],
		[1772953199, 2026, 3, 8, 0, 17, 59],
		[1772953200, 2026, 3, 8, 0, 18, 0],
		[1774745999, 2026, 3, 29, 0, 11, 59],
		[1774746000, 2026, 3, 29, 0, 12, 0],
		[1775311199, 2026, 4, 5, 0, 0, 59],
		[1775311200, 2026, 4, 5, 0, 1, 0],
		[1775318399, 2026, 4, 5, 0, 2, 59],
		[1775318400, 2026, 4, 5, 0, 2, 0],
		[1775357999, 2026, 4, 5, 0, 12, 59],
		[1775358000, 2026, 4, 5, 0, 13, 0],
		[1778000000, 2026, 5, 6, 3, 2, 53],
		[1788000000, 2026, 8, 29, 6, 20, 40],
		[1788667199, 2026, 9, 6, 0, 13, 59],
		[1788667200, 2026, 9, 6, 0, 14, 0],
		[1790431199, 2026, 9, 26, 6, 23, 59],
		[1790431200, 2026, 9, 27, 0, 0, 0],
		[1791043199, 2026, 10, 4, 0, 1, 59],
		[1791043200, 2026, 10, 4, 0, 3, 0],
		[1792889999, 2026, 10, 25, 0, 11, 59],
		[1792890000, 2026, 10, 25, 0, 12, 0],
		[1793512799, 2026, 11, 1, 0, 16, 59],
		[1793512800, 2026, 11, 1, 0, 17, 0],
		[1795350000, 2026, 11, 22, 0, 23, 20],
		[1798000000, 2026, 12, 23, 3, 15, 26],
	],
	'America/Santiago': [
		[1757200000, 2025, 9, 6, 6, 19, 6],
		[1762000000, 2025, 11, 1, 6, 9, 26],
		[1772953199, 2026, 3, 8, 0, 3, 59],
		[1772953200, 2026, 3, 8, 0, 4, 0],
		[1774745999, 2026, 3, 28, 6, 21, 59],
		[1774746000, 2026, 3, 28, 6, 22, 0],
		[1775311199, 2026, 4, 4, 6, 10, 59],
		[1775311200, 2026, 4, 4, 6, 11, 0],
		[1775318399, 2026, 4, 4, 6, 12, 59],
		[1775318400, 2026, 4, 4, 6, 13, 0],
		[1775357999, 2026, 4, 4, 6, 23, 59],
		[1775358000, 2026, 4, 4, 6, 23, 0],
		[1778000000, 2026, 5, 5, 2, 12, 53],
		[1788000000, 2026, 8, 29, 6, 6, 40],
		[1788667199, 2026, 9, 5, 6, 23, 59],
		[1788667200, 2026, 9, 6, 0, 1, 0],
		[1790431199, 2026, 9, 26, 6, 10, 59],
		[1790431200, 2026, 9, 26, 6, 11, 0],
		[1791043199, 2026, 10, 3, 6, 12, 59],
		[1791043200, 2026, 10, 3, 6, 13, 0],
		[1792889999, 2026, 10, 24, 6, 21, 59],
		[1792890000, 2026, 10, 24, 6, 22, 0],
		[1793512799, 2026, 11, 1, 0, 2, 59],
		[1793512800, 2026, 11, 1, 0, 3, 0],
		[1795350000, 2026, 11, 22, 0, 9, 20],
		[1798000000, 2026, 12, 23, 3, 1, 26],
	],
	'Asia/Kolkata': [
		[1757200000, 2025, 9, 7, 0, 4, 36],
		[1762000000, 2025, 11, 1, 6, 17, 56],
		[1772953199, 2026, 3, 8, 0, 12, 29],
		[1772953200, 2026, 3, 8, 0, 12, 30],
		[1774745999, 2026, 3, 29, 0, 6, 29],
		[1774746000, 2026, 3, 29, 0, 6, 30],
		[1775311199, 2026, 4, 4, 6, 19, 29],
		[1775311200, 2026, 4, 4, 6, 19, 30],
		[1775318399, 2026, 4, 4, 6, 21, 29],
		[1775318400, 2026, 4, 4, 6, 21, 30],
		[1775357999, 2026, 4, 5, 0, 8, 29],
		[1775358000, 2026, 4, 5, 0, 8, 30],
		[1778000000, 2026, 5, 5, 2, 22, 23],
		[1788000000, 2026, 8, 29, 6, 16, 10],
		[1788667199, 2026, 9, 6, 0, 9, 29],
		[1788667200, 2026, 9, 6, 0, 9, 30],
		[1790431199, 2026, 9, 26, 6, 19, 29],
		[1790431200, 2026, 9, 26, 6, 19, 30],
		[1791043199, 2026, 10, 3, 6, 21, 29],
		[1791043200, 2026, 10, 3, 6, 21, 30],
		[1792889999, 2026, 10, 25, 0, 6, 29],
		[1792890000, 2026, 10, 25, 0, 6, 30],
		[1793512799, 2026, 11, 1, 0, 11, 29],
		[1793512800, 2026, 11, 1, 0, 11, 30],
		[1795350000, 2026, 11, 22, 0, 17, 50],
		[1798000000, 2026, 12, 23, 3, 9, 56],
	],
	'America/Nuuk': [
		[1757200000, 2025, 9, 6, 6, 22, 6],
		[1762000000, 2025, 11, 1, 6, 10, 26],
		[1772953199, 2026, 3, 8, 0, 4, 59],
		[1772953200, 2026, 3, 8, 0, 5, 0],
		[1774745999, 2026, 3, 28, 6, 22, 59],
		[1774746000, 2026, 3, 29, 0, 0, 0],
		[1775311199, 2026, 4, 4, 6, 12, 59],
		[1775311200, 2026, 4, 4, 6, 13, 0],
		[1775318399, 2026, 4, 4, 6, 14, 59],
		[1775318400, 2026, 4, 4, 6, 15, 0],
		[1775357999, 2026, 4, 5, 0, 1, 59],
		[1775358000, 2026, 4, 5, 0, 2, 0],
		[1778000000, 2026, 5, 5, 2, 15, 53],
		[1788000000, 2026, 8, 29, 6, 9, 40],
		[1788667199, 2026, 9, 6, 0, 2, 59],
		[1788667200, 2026, 9, 6, 0, 3, 0],
		[1790431199, 2026, 9, 26, 6, 12, 59],
		[1790431200, 2026, 9, 26, 6, 13, 0],
		[1791043199, 2026, 10, 3, 6, 14, 59],
		[1791043200, 2026, 10, 3, 6, 15, 0],
		[1792889999, 2026, 10, 24, 6, 23, 59],
		[1792890000, 2026, 10, 24, 6, 23, 0],
		[1793512799, 2026, 11, 1, 0, 3, 59],
		[1793512800, 2026, 11, 1, 0, 4, 0],
		[1795350000, 2026, 11, 22, 0, 10, 20],
		[1798000000, 2026, 12, 23, 3, 2, 26],
	],
	'Pacific/Chatham': [
		[1757200000, 2025, 9, 7, 0, 11, 51],
		[1762000000, 2025, 11, 2, 0, 2, 11],
		[1772953199, 2026, 3, 8, 0, 20, 44],
		[1772953200, 2026, 3, 8, 0, 20, 45],
		[1774745999, 2026, 3, 29, 0, 14, 44],
		[1774746000, 2026, 3, 29, 0, 14, 45],
		[1775311199, 2026, 4, 5, 0, 3, 44],
		[1775311200, 2026, 4, 5, 0, 2, 45],
		[1775318399, 2026, 4, 5, 0, 4, 44],
		[1775318400, 2026, 4, 5, 0, 4, 45],
		[1775357999, 2026, 4, 5, 0, 15, 44],
		[1775358000, 2026, 4, 5, 0, 15, 45],
		[1778000000, 2026, 5, 6, 3, 5, 38],
		[1788000000, 2026, 8, 29, 6, 23, 25],
		[1788667199, 2026, 9, 6, 0, 16, 44],
		[1788667200, 2026, 9, 6, 0, 16, 45],
		[1790431199, 2026, 9, 27, 0, 2, 44],
		[1790431200, 2026, 9, 27, 0, 3, 45],
		[1791043199, 2026, 10, 4, 0, 5, 44],
		[1791043200, 2026, 10, 4, 0, 5, 45],
		[1792889999, 2026, 10, 25, 0, 14, 44],
		[1792890000, 2026, 10, 25, 0, 14, 45],
		[1793512799, 2026, 11, 1, 0, 19, 44],
		[1793512800, 2026, 11, 1, 0, 19, 45],
		[1795350000, 2026, 11, 23, 1, 2, 5],
		[1798000000, 2026, 12, 23, 3, 18, 11],
	],
};

test('local time from POSIX TZ strings matches tzdata', () => {
	for (let zone, rows in CASES) {
		const tz = P.parse_tz(TZ[zone]);

		for (let r in rows) {
			const l = P.local(tz, r[0]);

			eq([l.year, l.mon, l.mday, l.wday, l.hour, l.min], slice(r, 1), `${zone} at ${r[0]}`);
		}
	}
});

test('time zone strings: offsets, quoted names, fallbacks', () => {
	eq(P.parse_tz('UTC0'), { std: 0 });
	eq(P.parse_tz('IST-5:30'), { std: 19800 });
	eq(P.parse_tz('<-03>3'), { std: -10800 });
	eq(P.parse_tz(''), { std: 0 });
	eq(P.parse_tz(null), { std: 0 });
	eq(P.parse_tz('garbage'), { std: 0 });
	eq(P.parse_tz('CET-1CEST,M3.5.0').dst, null, 'half a rule: standard time only');
	eq(P.parse_tz('EST5EDT').start, { kind: 'M', mon: 3, week: 2, wday: 0, time: 7200 }, 'US rules by default');
	eq(P.parse_tz('XXX3YYY,J60/2,300').end, { kind: 'n', day: 300, time: 7200 });
	eq(P.local(P.parse_tz('UTC0'), 0), { year: 1970, mon: 1, mday: 1, wday: 4, hour: 0, min: 0, sec: 0, off: 0 });
	eq(P.civil_from_days(P.days_from_civil(2028, 2, 29)), [2028, 2, 29]);
});

/* ── config ─────────────────────────────────────────────────────────── */

const RAW = {
	kids: { '.type': 'group', '.index': 0, name: 'Kids', mac: ['3c:22:fb:90:11:ae', '54-E1-AD-6F-03-77', 'nope', '3C:22:FB:90:11:AE'], filter: 'adult' },
	kids_school: { '.type': 'schedule', '.index': 1, group: 'kids', name: 'School nights', day: ['sun', 'mon', 'tue', 'wed', 'thu'], start: '21:00', stop: '07:00' },
	kids_weekend: { '.type': 'schedule', '.index': 2, group: 'kids', name: 'Weekends', day: 'fri sat', start: '23:00', stop: '08:00' },
	broken: { '.type': 'schedule', '.index': 3, group: 'kids', day: ['mon'], start: '25:00', stop: '07:00' },
	orphan: { '.type': 'schedule', '.index': 4, group: 'nobody', day: ['mon'], start: '01:00', stop: '02:00' },
	dev_60d2627a13c4: { '.type': 'device', '.index': 5, mac: '60:D2:62:7A:13:C4', paused: '1', name: 'Old tablet' },
	teens: { '.type': 'group', '.index': 6, name: 'Teens', enabled: '0', mac: '11:22:33:44:55:66', paused: '1', pause_until: '123' },
};

const UTC = P.parse_tz('UTC0');
// Sunday 22 Nov 2026 13:02 UTC (14:02 in Paris).
const SUN = 1795350000 + 42 * 60;

test('config: groups, schedules and devices, invalid entries dropped', () => {
	const c = P.config(RAW);

	eq(map(c.groups, (g) => g.id), ['kids', 'teens']);
	eq(c.groups[0], { id: 'kids', name: 'Kids', enabled: true, macs: ['3C:22:FB:90:11:AE', '54:E1:AD:6F:03:77'], filter: 'adult', paused: false });
	eq(c.groups[1].enabled, false);
	eq(c.groups[1].pause_until, 123);
	eq(map(c.schedules, (s) => s.id), ['kids_school', 'kids_weekend']);
	eq(c.schedules[1].days, ['fri', 'sat']);
	eq(c.devices, [{ id: 'dev_60d2627a13c4', mac: '60:D2:62:7A:13:C4', paused: true, name: 'Old tablet' }]);
	eq(P.config(null), { groups: [], schedules: [], devices: [] });
});

/* ── schedules ──────────────────────────────────────────────────────── */

function at(day, hh, mm) {
	// day 0 = Sunday 22 Nov 2026 (UTC)
	return 1795305600 + day * 86400 + hh * 3600 + mm * 60;
}

test('schedule windows across midnight and the end of the week', () => {
	const c = P.config(RAW);
	const kids = (t) => P.evaluate(c, t, UTC).groups.kids;

	eq(kids(at(0, 14, 2)), { blocked: false, next_pause: at(0, 21, 0) }, 'Sunday afternoon: online, next pause 21:00');
	eq(kids(at(0, 21, 0)), { blocked: true, reason: 'schedule', schedule: 'kids_school', until: at(1, 7, 0), next_pause: at(1, 21, 0) });
	eq(kids(at(1, 6, 59)).until, at(1, 7, 0), 'Monday 06:59 still offline');
	eq(kids(at(1, 7, 0)).blocked, false, 'Monday 07:00 back online');
	eq(kids(at(4, 23, 30)).schedule, 'kids_school', 'Thursday night');
	eq(kids(at(5, 7, 0)), { blocked: false, next_pause: at(5, 23, 0) }, 'Friday morning: next pause is the weekend one');
	eq(kids(at(6, 23, 30)).until, at(7, 8, 0), 'Saturday night until Sunday 08:00');
	eq(kids(at(7, 7, 59)).schedule, 'kids_weekend', 'Sunday 07:59 (wraps over the week end)');
	eq(kids(at(7, 8, 0)).blocked, false);
});

test('overlapping and back-to-back windows merge; always-on schedule never ends', () => {
	const c = P.config({
		g: { '.type': 'group', mac: '00:00:00:00:00:01' },
		a: { '.type': 'schedule', group: 'g', day: ['mon'], start: '20:00', stop: '22:00' },
		b: { '.type': 'schedule', group: 'g', day: ['mon'], start: '22:00', stop: '23:00' },
		c: { '.type': 'schedule', group: 'g', day: ['mon'], start: '21:00', stop: '22:30' },
	});
	const st = P.evaluate(c, at(1, 20, 30), UTC).groups.g;

	eq(st.until, at(1, 23, 0));
	eq(st.next_pause, at(8, 20, 0), 'next week');

	const all = P.config({
		g: { '.type': 'group', mac: '00:00:00:00:00:01' },
		a: { '.type': 'schedule', group: 'g', day: P.DAYS, start: '00:00', stop: '00:00' },
	});

	eq(P.evaluate(all, at(3, 12, 0), UTC).groups.g, { blocked: true, reason: 'schedule', schedule: 'a' });
});

test('pause: indefinite, timed, expired; disabled groups block nothing', () => {
	const raw = { ...RAW, kids: { ...RAW.kids, paused: '1', pause_until: `${SUN + 3600}` } };
	let e = P.evaluate(P.config(raw), SUN, UTC);

	eq(e.groups.kids, { blocked: true, reason: 'pause', until: SUN + 3600, next_pause: at(0, 21, 0) });
	eq(e.macs, ['3C:22:FB:90:11:AE', '54:E1:AD:6F:03:77', '60:D2:62:7A:13:C4']);
	eq(e.blocked, { 'g:kids': { reason: 'pause' }, 'd:60:D2:62:7A:13:C4': { reason: 'pause' } });
	eq(e.groups.teens, { blocked: false }, 'disabled group');

	e = P.evaluate(P.config(raw), SUN + 3600, UTC);
	eq(e.groups.kids.blocked, false, 'expired at pause_until');
	eq(e.macs, ['60:D2:62:7A:13:C4']);

	raw.kids.paused = '0';
	eq(P.config(raw).groups[0].pause_until, null, 'pause_until ignored when not paused');
});

test('evaluation uses the configured zone, not UTC', () => {
	const paris = P.parse_tz('CET-1CEST,M3.5.0,M10.5.0/3');
	const c = P.config(RAW);

	// 20:30 UTC on Sunday is 21:30 in Paris (winter).
	eq(P.evaluate(c, at(0, 20, 30), paris).groups.kids.reason, 'schedule');
	eq(P.evaluate(c, at(0, 20, 30), UTC).groups.kids.blocked, false);
	eq(P.evaluate(c, at(0, 13, 2), paris).groups.kids.next_pause, at(0, 20, 0), '21:00 Paris is 20:00 UTC');
});

/* ── cron ───────────────────────────────────────────────────────────── */

test('cron lines: one per transition time, days merged, timed pauses once', () => {
	const c = P.config(RAW);

	eq(P.cron_lines(c, SUN, UTC), [
		'0 21 * * 0,1,2,3,4 /usr/libexec/orbo-parental sync',
		'0 23 * * 5,6 /usr/libexec/orbo-parental sync',
		'0 7 * * 1,2,3,4,5 /usr/libexec/orbo-parental sync',
		'0 8 * * 0,6 /usr/libexec/orbo-parental sync',
	]);

	const raw = { ...RAW, kids: { ...RAW.kids, paused: '1', pause_until: `${SUN + 3600 + 30}` } };

	ok('3 14 22 11 * /usr/libexec/orbo-parental sync' in P.cron_lines(P.config(raw), SUN, UTC), 'pause end, rounded up to the minute');
	eq(length(P.cron_lines(P.config(raw), SUN + 7200, UTC)), 4, 'no line for an expired pause');

	const off = { ...RAW, kids: { ...RAW.kids, enabled: '0' } };

	eq(P.cron_lines(P.config(off), SUN, UTC), [], 'disabled group: nothing timed');
	eq(P.cron_lines(P.config({}), SUN, UTC), []);

	const every = P.config({
		g: { '.type': 'group', mac: '00:00:00:00:00:01' },
		a: { '.type': 'schedule', group: 'g', day: P.DAYS, start: '22:15', stop: '06:45' },
	});

	eq(P.cron_lines(every, SUN, UTC), [
		'15 22 * * * /usr/libexec/orbo-parental sync',
		'45 6 * * * /usr/libexec/orbo-parental sync',
	]);
});

test('crontab merge keeps other lines and is idempotent', () => {
	const lines = ['0 21 * * 0 /usr/libexec/orbo-parental sync'];
	const base = '* * * * * /usr/libexec/orbo-traffic sample\n0 3 * * * /bin/backup';
	const once = P.crontab_merge(base, lines);

	eq(once, '* * * * * /usr/libexec/orbo-traffic sample\n0 3 * * * /bin/backup\n0 21 * * 0 /usr/libexec/orbo-parental sync\n');
	eq(P.crontab_merge(once, lines), once);
	eq(P.crontab_merge(once, []), '* * * * * /usr/libexec/orbo-traffic sample\n0 3 * * * /bin/backup\n');
	eq(P.crontab_merge(null, []), '');
	eq(P.crontab_merge('', lines), '0 21 * * 0 /usr/libexec/orbo-parental sync\n');
});

/* ── nftables ───────────────────────────────────────────────────────── */

test('nft elements', () => {
	eq(P.nft_elements(['3C:22:FB:90:11:AE', 'bad;flush ruleset', '54:e1:ad:6f:03:77']),
		'add element inet orbo_parental blocked { 3c:22:fb:90:11:ae, 54:e1:ad:6f:03:77 }\n');
	eq(P.nft_elements([]), '# nothing blocked\n');
});

/* ── events ─────────────────────────────────────────────────────────── */

test('events on pause, schedule start and resume', () => {
	const c = P.config(RAW);

	eq(P.transitions({}, { 'g:kids': { reason: 'pause' } }, c), [
		{ type: 'device', severity: 'info', key: 'events.parental.paused', params: { name: 'Kids', devices: 2 } },
	]);
	eq(P.transitions({}, { 'g:kids': { reason: 'schedule', schedule: 'kids_school' } }, c), [
		{ type: 'device', severity: 'info', key: 'events.parental.schedule-start', params: { name: 'Kids', devices: 2, schedule: 'School nights' } },
	]);
	eq(P.transitions({ 'd:60:D2:62:7A:13:C4': { reason: 'pause' } }, {}, c), [
		{ type: 'device', severity: 'success', key: 'events.parental.resumed', params: { name: 'Old tablet', devices: 1 }, mac: '60:d2:62:7a:13:c4' },
	]);
	eq(P.transitions({ 'g:kids': { reason: 'pause' } }, { 'g:kids': { reason: 'pause' } }, c), [], 'no change, no event');
});

test('DNS hook: filtered groups with their dnsmasq tag', () => {
	eq(P.dns_hook(P.config(RAW)), [
		{ group: 'kids', tag: 'orbo_parental_kids', filter: 'adult', macs: ['3C:22:FB:90:11:AE', '54:E1:AD:6F:03:77'] },
	]);
});

test('status view', () => {
	const v = P.status_view(P.config(RAW), SUN, UTC);

	eq(v.now, SUN);
	eq(v.groups[0].dns_tag, 'orbo_parental_kids');
	eq(map(v.groups[0].schedules, (s) => s.name), ['School nights', 'Weekends']);
	eq(v.groups[0].state, { blocked: false, next_pause: at(0, 21, 0) });
	eq(v.devices, [{ mac: '60:D2:62:7A:13:C4', paused: true, name: 'Old tablet', groups: [], state: { blocked: true, reason: 'pause' } }]);
	eq(v.blocked, ['60:D2:62:7A:13:C4']);
});

/* ── validation and staged ops ──────────────────────────────────────── */

test('input validation', () => {
	eq(P.check_group({ name: 'Kids', macs: ['3c:22:fb:90:11:ae'] }), null);
	eq(P.check_group({ id: 'Bad-Id', name: '', macs: ['x', '00:00:00:00:00:01', '00-00-00-00-00-01'], filter: 'all' }), {
		'group.id': 'bad-name', 'group.name': 'required', 'group.macs.0': 'bad-value', 'group.macs.2': 'exists', 'group.filter': 'bad-value',
	});
	eq(P.check_group(null), { group: 'required' });
	eq(P.check_schedule({ group: 'kids', name: 'Nights', days: ['mon'], start: '21:00', stop: '07:00' }), null);
	eq(P.check_schedule({ group: 'kids', name: 'x', days: ['monday'], start: '24:00' }), {
		'schedule.days.0': 'bad-value', 'schedule.start': 'bad-value', 'schedule.stop': 'required',
	});
	eq(P.check_target({ group: 'kids', minutes: 60 }, true), null);
	eq(P.check_target({}, true), { group: 'required' });
	eq(P.check_target({ group: 'kids', mac: '00:00:00:00:00:01' }, false), { mac: 'bad-value' });
	eq(P.check_target({ mac: 'zz' }, true), { mac: 'bad-value' });
	eq(P.check_target({ group: 'kids', minutes: 99999 }, true), { minutes: 'out-of-range' });
});

test('group ops: add with a unique id, set, delete with its schedules', () => {
	let r = P.group_ops(RAW, { name: 'Kids', macs: ['aa:bb:cc:dd:ee:ff'] });

	eq(r[0], [{ op: 'add', config: 'orbo_parental', type: 'group', name: 'kids_2', values: { name: 'Kids', enabled: '1', filter: 'off', mac: ['AA:BB:CC:DD:EE:FF'] } }]);
	eq(r[1], 'Parental group Kids');
	eq(r[2], 'kids_2');

	r = P.group_ops(RAW, { id: 'kids', name: 'Kids', macs: [], filter: 'adult', enabled: false });
	eq(r[0], [
		{ op: 'set', config: 'orbo_parental', section: 'kids', values: { name: 'Kids', enabled: '0', filter: 'adult' } },
		{ op: 'delete', config: 'orbo_parental', section: 'kids', options: ['mac'] },
	]);
	eq(P.group_ops(RAW, { id: 'none', name: 'X', macs: [] }), [null, { 'group.id': 'not-found' }]);
	eq(P.group_ops({}, { name: '!!!', macs: [] })[2], 'group');

	r = P.delete_group_ops(RAW, 'kids');
	eq(map(r[0], (o) => o.section), ['kids_school', 'kids_weekend', 'broken', 'kids']);
	eq(P.delete_group_ops(RAW, 'kids_school'), [null, { id: 'not-found' }]);
});

test('schedule ops', () => {
	let r = P.schedule_ops(RAW, { group: 'kids', name: 'Homework', days: ['wed', 'mon'], start: '16:00', stop: '18:00' });

	eq(r[0], [{ op: 'add', config: 'orbo_parental', type: 'schedule', name: 'kids_homework', values: {
		group: 'kids', name: 'Homework', enabled: '1', day: ['mon', 'wed'], start: '16:00', stop: '18:00' } }]);

	r = P.schedule_ops(RAW, { id: 'kids_school', group: 'kids', name: 'School nights', days: ['sun'], start: '20:30', stop: '07:00', enabled: false });
	eq(r[0][0].op, 'set');
	eq(r[0][0].values.enabled, '0');
	eq(P.schedule_ops(RAW, { group: 'nope', name: 'x', days: ['mon'], start: '01:00', stop: '02:00' }), [null, { 'schedule.group': 'not-found' }]);
	eq(P.delete_schedule_ops(RAW, 'kids_weekend')[0], [{ op: 'delete', config: 'orbo_parental', section: 'kids_weekend' }]);
});

test('pause and resume ops', () => {
	let r = P.pause_ops(RAW, { group: 'kids', minutes: 60 }, true, SUN);

	eq(r, [[{ op: 'set', config: 'orbo_parental', section: 'kids', values: { paused: '1', pause_until: `${SUN + 3600}` } }], 'Pause Kids']);

	r = P.pause_ops(RAW, { group: 'teens' }, true, SUN);
	eq(r[0], [
		{ op: 'set', config: 'orbo_parental', section: 'teens', values: { paused: '1' } },
		{ op: 'delete', config: 'orbo_parental', section: 'teens', options: ['pause_until'] },
	], 'indefinite pause drops an old end');

	r = P.pause_ops(RAW, { group: 'kids' }, false, SUN);
	eq(r, [[{ op: 'set', config: 'orbo_parental', section: 'kids', values: { paused: '0' } }], 'Resume Kids']);

	r = P.pause_ops(RAW, { mac: '3c:22:fb:90:11:ae', minutes: 0 }, true, SUN);
	eq(r[0], [{ op: 'add', config: 'orbo_parental', type: 'device', name: 'dev_3c22fb9011ae', values: { mac: '3C:22:FB:90:11:AE', paused: '1' } }]);

	r = P.pause_ops(RAW, { mac: '60-d2-62-7a-13-c4' }, false, SUN);
	eq(r, [[{ op: 'delete', config: 'orbo_parental', section: 'dev_60d2627a13c4' }], 'Resume 60:D2:62:7A:13:C4']);
	eq(P.pause_ops(RAW, { mac: '00:00:00:00:00:09' }, false, SUN)[0], [], 'resuming a device that is not paused stages nothing');
	eq(P.pause_ops(RAW, { group: 'nope' }, true, SUN), [null, { group: 'not-found' }]);
});

done();
