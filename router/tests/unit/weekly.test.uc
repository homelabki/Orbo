// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Weekly summary (#398): when it is due, the record of outages, and the text (router/lib/orbo/weekly.uc).

'use strict';

import { test, eq, ok, done } from 't';
import * as N from 'orbo.notify';
import * as P from 'orbo.parental';
import * as W from 'orbo.weekly';

// 2026-11-20 12:00:00 UTC, a Friday.
const NOW = 1795176000;
const CET = P.parse_tz('CET-1CEST,M3.5.0,M10.5.0/3');
const UTC = P.parse_tz('UTC0');

/** `pattern`: one character a minute, `.` answered, `x` no answer, ` ` no sample. */
function series(start, pattern) {
	const out = [];

	for (let i = 0; i < length(pattern); i++) {
		const c = substr(pattern, i, 1);

		if (c != ' ')
			push(out, c == '.' ? { t: start + i * 60, state: 'up', ms: 12, loss: 0 } : { t: start + i * 60, state: 'up', loss: 100 });
	}

	return out;
}

const ring = (o) => {
	const out = { v: 1, uplinks: {} };

	for (let id, s in o)
		out.uplinks[id] = { targets: [], samples: s };

	return out;
};

function times(c, n) {
	let s = '';

	for (let i = 0; i < n; i++)
		s += c;

	return s;
}

const T0 = NOW - 6 * 3600;

test('slot: latest and next chosen time, local, across a clock change', () => {
	const w = { day: 'fri', time: '13:00' };

	eq(W.slot(CET, w, NOW), NOW, '13:00 in Paris is 12:00 UTC');
	eq(W.slot(CET, w, NOW - 1), NOW - W.WEEK);
	eq(W.next_slot(CET, w, NOW), NOW + W.WEEK);
	eq(W.next_slot(CET, { day: 'sat', time: '00:00' }, NOW), NOW + 11 * 3600);

	// Sunday 2026-10-25, 03:00 CEST becomes 02:00 CET: 09:00 is 08:00 UTC that day, 07:00 a week before.
	const sun = 1792915200;

	eq(W.slot(CET, { day: 'sun', time: '09:00' }, sun + 3600), sun);
	eq(W.slot(CET, { day: 'sun', time: '09:00' }, sun - 60), sun - W.WEEK - 3600);
});

test('due: once per chosen time, caught up within three days, never for a time before it was turned on', () => {
	const w = { day: 'fri', time: '12:00' };
	const st = W.fresh(NOW - 86400);

	eq(W.due(st, UTC, w, NOW - 60), null);
	eq(W.due(st, UTC, w, NOW), NOW);
	eq(W.due(st, UTC, w, NOW + 2 * 86400), NOW, 'router off meanwhile');
	eq(W.due(st, UTC, w, NOW + 3 * 86400 + 60), null, 'too late');
	st.handled = NOW;
	eq(W.due(st, UTC, w, NOW + 60), null, 'sent');
	eq(W.due(W.fresh(NOW + 5), UTC, w, NOW + 10), null, 'turned on just after');
	eq(W.due(null, UTC, w, NOW), null);
});

test('fold: outages of two minutes or more, counted once', () => {
	const st = W.fresh(T0);
	const r = ring({ wan: series(T0, `${times('.', 60)}x${times('.', 9)}${times('x', 10)}${times('.', 40)}`) });

	eq(W.fold(st, r, T0 + 7200), true);
	eq(st.out, [['wan', T0 + 4200, T0 + 4800], ['net', T0 + 4200, T0 + 4800]]);
	eq(W.fold(st, r, T0 + 7200), false, 'same samples again');
	eq(length(st.out), 2);

	const o = W.outages(st, 'net', NOW - W.WEEK, NOW);

	eq([o.n, o.secs, o.longest, o.minutes], [1, 600, [T0 + 4200, 600], 120]);
});

test('fold: a line that never answers pings has no outage and is not measured', () => {
	const st = W.fresh(T0);

	W.fold(st, ring({ wan: series(T0, times('x', 200)) }), NOW);
	eq([st.out, W.internet(st, NOW - W.WEEK, NOW)], [[], null]);
});

test('fold: restarting the router during an outage does not split it; a power cut is no outage', () => {
	const st = W.fresh(T0);

	W.fold(st, ring({ wan: series(T0, `${times('.', 5)}xxxxx          xxx..`) }), NOW);
	eq(st.out[1], ['net', T0 + 300, T0 + 1380]);

	const p = W.fresh(T0);

	W.fold(p, ring({ wan: series(T0, `${times('.', 5)}${times(' ', 30)}xxx${times('.', 5)}`) }), NOW);
	eq(p.out, []);
});

test('fold: an outage across two runs, and one still going on', () => {
	const st = W.fresh(T0);

	W.fold(st, ring({ wan: series(T0, '...xxx') }), T0 + 360);
	eq([st.out, W.down_now(st, T0 + 360)], [[], true]);
	eq(W.outages(st, 'net', NOW - W.WEEK, T0 + 360).ongoing, true);
	W.fold(st, ring({ wan: series(T0, '...xxxxx..') }), T0 + 600);
	eq([st.out[0], W.down_now(st, T0 + 600)], [['wan', T0 + 180, T0 + 480], false]);
});

test('fold: dual WAN, the Internet is down only while no line answers', () => {
	const st = W.fresh(T0);

	W.fold(st, ring({
		wan: series(T0, `${times('.', 60)}${times('x', 30)}${times('.', 30)}`),
		wan2: series(T0, times('.', 120)),
	}), NOW);

	const i = W.internet(st, NOW - W.WEEK, NOW);

	eq([i.net.n, map(i.lines, (l) => [l.id, l.n, l.secs])], [0, [['wan', 1, 1800]]]);
});

test('fold: old entries go, a clock set back does not stop it', () => {
	const st = W.fresh(NOW);

	st.out = [['net', NOW - 9 * 86400, NOW - 9 * 86400 + 600]];
	st.new = [{ mac: 'aa:bb:cc:00:00:01', ts: NOW - 9 * 86400 }];
	st.min = { [`${NOW - 9 * 86400}`]: { net: 5 } };
	st.upto = NOW + 864000;
	W.fold(st, null, NOW);
	eq([st.out, st.new, st.min, st.upto], [[], [], {}, NOW]);
});

test('save_due: once a day, an hour apart after an outage', () => {
	const st = W.fresh(NOW);

	eq([W.save_due(st, false, NOW + 3600), W.save_due(st, true, NOW + 60), W.save_due(st, true, NOW + 3600), W.save_due(st, false, NOW + 86400)],
		[false, false, true, true]);
});

test('check: a damaged record is refused', () => {
	eq([W.check(null), W.check({}), W.check({ v: 1, since: 'x', handled: 1 })], [null, null, null]);
	eq(W.check({ v: 1, since: 1, handled: 2 }).new, []);
});

const FULL = {
	now: NOW, from: NOW - W.WEEK,
	names: { wan: 'Fiber', wan2: '4G' },
	internet: {
		net: { id: 'net', n: 2, secs: 840, minutes: 10080, longest: [NOW - 2 * 86400, 720] },
		lines: [{ id: 'wan', n: 1, secs: 7200, minutes: 10080, longest: [NOW - 86400, 7200] }],
	},
	new: { total: 7, list: ['Pixel_9*', '<b>TV</b>', 'a', 'b', 'c', 'd', 'e'] },
	data: { lines: [['Fiber', 312400000000], ['4G', 45600000]], top: [['Laptop', 120000000000]] },
	update: { version: '1.9.0', count: 3 },
	backup: { ts: NOW - 3 * 86400, ok: true },
};

test('text: every section, English; markup characters stay as they are', () => {
	eq(W.text(FULL, 'en', CET), join('\n', [
		'13 Nov to 20 Nov', '',
		'Internet: 2 outages, 14 min in total (longest: 18 Nov 13:00, 12 min)',
		'Fiber: 1 outage, 2 h 0 min (19 Nov 13:00)', '',
		'New devices: 7', '- Pixel_9*', '- <b>TV</b>', '- a', '- b', '- c', '- and 2 more', '',
		'Data used', '- Fiber: 312.4 GB', '- 4G: 46 MB', 'Top devices', '- Laptop: 120.0 GB', '',
		'Updates available: Orbo 1.9.0 and 3 more', 'Last backup: 17 Nov 13:00',
	]));
});

test('text: French', () => {
	const t = W.text(FULL, 'fr', CET);

	for (let s in ['Du 13 nov. au 20 nov.', 'Internet : 2 coupures, 14 min au total', '- Fiber : 312,4 Go', 'Nouveaux appareils : 7', 'Dernière sauvegarde : 17 nov. 13:00'])
		ok(index(t, s) >= 0, `${s}\n${t}`);
});

test('text: sections that do not cover the week say so', () => {
	const t = W.text({
		now: NOW, from: NOW - W.WEEK,
		internet: { net: { n: 0, secs: 0, minutes: 4320 }, lines: [] },
		new: { since: NOW - 2 * 86400, total: 1, list: ['TV'] },
		data: { since: NOW - 86400, lines: [['WAN', 5000000]], top: [] },
		backup: { ts: NOW - 3600, ok: false, good: NOW - 8 * 86400 },
	}, 'en', UTC);

	eq(t, join('\n', [
		'13 Nov to 20 Nov', '', 'Internet: no outage', 'Measured for 3 of 7 days.', '',
		'New devices since 18 Nov: 1', '- TV', '', 'Data used since 19 Nov 12:00', '- WAN: 5 MB', '',
		'The last backup failed (20 Nov 11:00). Last good one: 12 Nov 12:00.',
	]));
});

test('text: a switch or an access point with nothing to report', () => {
	eq(W.text({ now: NOW, from: NOW - W.WEEK, internet: null, data: { lines: [], top: [] } }, 'en', UTC), '13 Nov to 20 Nov\n\nNothing to report this week.');
});

test('text: short enough for ntfy and Telegram with the longest names', () => {
	const long = times('é', 200), names = map([1, 2, 3, 4, 5, 6, 7, 8, 9], () => long);
	const t = W.text({ ...FULL, names: { wan: long }, new: { total: 99, list: names }, data: { lines: map([1, 2, 3], () => [long, 1e12]), top: map(names, (n) => [n, 1e12]) } }, 'fr', CET);

	ok(length(t) < 2000 && length(t) < N.MAX_BODY, `${length(t)}`);
	eq(W.clean_name(' a\nb\tc '), 'a b c');
});

done();
