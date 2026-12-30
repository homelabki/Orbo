// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Scheduled speed tests (#397): pure logic shared by the cron script (router/libexec/orbo-speedsched) and
// the rpcd plugin (router/ucode/orbo-speedtest.uc). No I/O here, so router/tests/unit can drive it.
//
// - /etc/config/orbo: `config speedtest_schedule 'speedtest_schedule'` (enabled, frequency, day, time) and
//   one `config speedtest_line 'speedtest_<iface>'` per line (iface, enabled, down_kbit, up_kbit: what the
//   provider promises, allow_metered).
// - judge() compares one result with the promise. "Low" is said only when nothing known on the router
//   explains it: a doubt gives "unsure", which neither counts nor clears anything.
// - record() counts low results in a row; the alert comes once, until the line is well again.
//
// Exports are listed at the end (`export { … }`): the ucode of OpenWrt 25.12.6 fails to parse
// `export function` declarations.

'use strict';

const SECTION = 'speedtest_schedule';
const LINE = 'speedtest_line';
const SCRIPT = '/usr/libexec/orbo-speedsched';
/** What came out of the last runs (RAM, in orbo.speedtest's directory), and the counts kept on flash. */
const STATE = 'sched.json';
const DB = '/etc/orbo/speedsched.json';

const DAYS = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
const FREQUENCIES = ['daily', 'weekly'];
const DEFAULTS = { frequency: 'daily', day: 'sun', time: '04:00' };

/** Clearly below: under this percentage of the promise. Well again: from GOOD_PCT. */
const LOW_PCT = 70, GOOD_PCT = 80;
/** Low results in a row before the alert, good ones in a row that end the episode. */
const ALERT_AFTER = 3, CLEAR_AFTER = 2;
/** Busiest core during a transfer, in percent: from here the router may be what is slow. */
const CPU_PCT = 85;
/** Other traffic during a transfer, in percent of the promise: from here the result says nothing. */
const OTHER_PCT = 10;
/** A line in use before the test: over this percentage of the promise, and never under USE_MIN bit/s. */
const USE_PCT = 5, USE_MIN = 1000000;
/** What an Ethernet link can carry of its nominal speed, in percent. */
const LINK_PCT = 94;

const KBIT_MIN = 100, KBIT_MAX = 100000000;

const IFACE = /^[A-Za-z0-9_]{1,32}$/;
const HHMM = /^([01][0-9]|2[0-3]):[0-5][0-9]$/;

function kbit(v) {
	const n = type(v) == 'int' ? v : (type(v) == 'string' && match(v, /^[0-9]{1,9}$/) ? +v : 0);

	return n >= KBIT_MIN && n <= KBIT_MAX ? n : 0;
}

/** The sections of /etc/config/orbo → { enabled, frequency, day, time, lines: { <iface>: { enabled, down_kbit, up_kbit, allow_metered } } }. */
function config(raw) {
	const s = raw?.[SECTION] ?? {};
	const out = {
		enabled: s.enabled == '1',
		frequency: s.frequency in FREQUENCIES ? s.frequency : DEFAULTS.frequency,
		day: s.day in DAYS ? s.day : DEFAULTS.day,
		time: match(s.time ?? '', HHMM) ? s.time : DEFAULTS.time,
		lines: {},
	};

	for (let name, l in raw ?? {})
		if (type(l) == 'object' && l['.type'] == LINE && match(l.iface ?? '', IFACE))
			out.lines[l.iface] = {
				enabled: l.enabled == '1',
				down_kbit: kbit(l.down_kbit),
				up_kbit: kbit(l.up_kbit),
				allow_metered: l.allow_metered == '1',
			};

	return out;
}

/** The lines to test, in the order of the configuration. */
function wanted(cfg) {
	return cfg.enabled ? filter(keys(cfg.lines), (i) => cfg.lines[i].enabled) : [];
}

/* ── crontab ─────────────────────────────────────────────────────────── */

function cron_line(cfg) {
	if (!length(wanted(cfg)))
		return null;

	const hm = split(cfg.time, ':');

	return `${+hm[1]} ${+hm[0]} * * ${cfg.frequency == 'daily' ? '*' : index(DAYS, cfg.day)} ${SCRIPT} run`;
}

/** `text` (a crontab) with Orbo's line replaced by `line` (or removed when null). */
function crontab_merge(text, line) {
	const keep = filter(split(text ?? '', '\n'), (l) => index(l, SCRIPT) < 0);

	while (length(keep) && keep[-1] == '')
		pop(keep);

	if (line != null)
		push(keep, line);

	return length(keep) ? join('\n', keep) + '\n' : '';
}

/* ── settings ────────────────────────────────────────────────────────── */

/** `setSchedule` arguments → [{ <section>: { '.type', … } }, null] or [null, fields]. `cfg`: what is saved now. */
function check_set(a, cfg) {
	const f = {}, out = {};

	if (type(a.enabled) != 'bool')
		f.enabled = 'required';

	if (!(a.frequency in FREQUENCIES))
		f.frequency = 'bad-value';

	if (!(a.day in DAYS))
		f.day = 'bad-value';

	if (type(a.time) != 'string' || !match(a.time, HHMM))
		f.time = 'bad-value';

	if (type(a.lines) != 'array' || length(a.lines) > 16)
		f.lines = 'bad-value';

	const on = {};

	for (let i, l in cfg.lines)
		on[i] = l.enabled;

	for (let l in (f.lines ? [] : a.lines)) {
		if (type(l) != 'object' || type(l.iface) != 'string' || !match(l.iface, IFACE)) {
			f.lines = 'bad-value';
			continue;
		}

		for (let k in ['down_kbit', 'up_kbit'])
			if (l[k] != null && l[k] !== 0 && (type(l[k]) != 'int' || !kbit(l[k])))
				f[`lines.${l.iface}.${k}`] = 'out-of-range';

		on[l.iface] = l.enabled === true;
		out[`speedtest_${l.iface}`] = {
			'.type': LINE, iface: l.iface, enabled: l.enabled === true ? '1' : '0',
			down_kbit: `${l.down_kbit ?? 0}`, up_kbit: `${l.up_kbit ?? 0}`,
			allow_metered: l.allow_metered === true ? '1' : '0',
		};
	}

	if (a.enabled === true && !f.lines && !length(filter(keys(on), (i) => on[i])))
		f.lines = 'required';

	if (length(f))
		return [null, f];

	out[SECTION] = { '.type': SECTION, enabled: a.enabled ? '1' : '0', frequency: a.frequency, day: a.day, time: a.time };

	return [out, null];
}

/* ── before a test ───────────────────────────────────────────────────── */

/** The promise of a line in bit/s, 0 = not given. */
function plan(l) {
	return { down: (l?.down_kbit ?? 0) * 1000, up: (l?.up_kbit ?? 0) * 1000 };
}

/** Bytes a test of this line should take: like the last one, else at the promised speed, else the limit. */
function estimate(S, scfg, l, last) {
	const p = plan(l);

	return S.estimate(scfg, last ?? (p.down && p.up ? { down_bps: p.down, up_bps: p.up } : null)).bytes;
}

/**
 * Why the data allowance (#363) of a line forbids the test, or null. `limit`: its allowance in bytes
 * (null without one), `used`: so far.
 */
function metered(l, limit, used, bytes) {
	if (limit == null)
		return null;

	if (!l.allow_metered)
		return 'allowance';

	return used + bytes > limit ? 'allowance-left' : null;
}

/** Whether the line is in use: `rate` { down, up } in bit/s. */
function in_use(l, rate) {
	const p = plan(l);

	return rate.down > max(USE_MIN, p.down * USE_PCT / 100) || rate.up > max(USE_MIN, p.up * USE_PCT / 100);
}

/** Limits in bit/s sqm-scripts puts on the line: { down, up }, 0 = none. `names`: its interface and devices. */
function sqm_limits(queues, names) {
	const out = { down: 0, up: 0 };

	for (let q in queues ?? [])
		if (q?.enabled == '1' && q.interface in names)
			for (let k in [['down', 'download'], ['up', 'upload']]) {
				const n = match(`${q[k[1]] ?? ''}`, /^[0-9]{1,9}$/) ? +q[k[1]] * 1000 : 0;

				if (n && (!out[k[0]] || n < out[k[0]]))
					out[k[0]] = n;
			}

	return out;
}

/* ── after a test ────────────────────────────────────────────────────── */

/** One direction → { v: 'none' | 'good' | 'fair' | 'low' | 'unsure', reason? }. */
function judge_dir(got, want, probe, sqm, env) {
	if (!want)
		return { v: 'none' };

	if (got * 100 >= want * GOOD_PCT)
		return { v: 'good' };

	if (got * 100 >= want * LOW_PCT)
		return { v: 'fair' };

	const unsure = (reason) => ({ v: 'unsure', reason });

	if ((probe?.other_bps ?? 0) * 100 > want * OTHER_PCT)
		return unsure('in-use');

	// A limit under the promise explains the result when the test came near that limit.
	if (sqm && sqm < want && got * 100 >= sqm * LOW_PCT)
		return unsure('sqm');

	const link = (env.link_bps ?? 0) * LINK_PCT / 100;

	if (link && link < want && got * 100 >= link * LOW_PCT)
		return unsure('link');

	if ((probe?.cpu ?? 0) >= CPU_PCT)
		return unsure('cpu');

	if (probe?.capped)
		return unsure('test-limit');

	if (env.wifi)
		return unsure('wifi');

	return { v: 'low' };
}

/**
 * A result against the promise. `probe`: { down, up } (orbo.speedtest probe()), `env`: { sqm: { down, up },
 * link_bps, wifi }. → { verdict: 'ok' | 'low' | 'unsure' | 'unrated', good, reason?, low: ['down', 'up'] }.
 */
function judge(l, r, probe, env) {
	const p = plan(l);
	const d = {
		down: judge_dir(r.down_bps, p.down, probe?.down, env.sqm?.down, env),
		up: judge_dir(r.up_bps, p.up, probe?.up, env.sqm?.up, env),
	};
	const which = (v) => filter(['down', 'up'], (k) => d[k].v == v);
	const low = which('low'), unsure = which('unsure');

	if (length(low))
		return { verdict: 'low', good: false, low };

	if (length(unsure))
		return { verdict: 'unsure', good: false, reason: d[unsure[0]].reason, low: unsure };

	if (length(which('none')) == 2)
		return { verdict: 'unrated', good: false, low: [] };

	return { verdict: 'ok', good: !length(which('fair')), low: [] };
}

/** State file → { v: 1, lines: { <iface>: { plan, low, good, alerted?, last? } } }. */
function check_state(st) {
	if (type(st) != 'object' || st.v != 1 || type(st.lines) != 'object')
		return { v: 1, lines: {} };

	for (let i, l in st.lines)
		if (type(l) != 'object' || type(l.low) != 'int' || type(l.good) != 'int')
			delete st.lines[i];

	return st;
}

/** Counts belong to a promise: another speed typed in starts again. */
function entry(st, iface, l) {
	const key = `${l.down_kbit}/${l.up_kbit}`;

	if (st.lines[iface]?.plan != key)
		st.lines[iface] = { plan: key, low: 0, good: 0, last: st.lines[iface]?.last };

	return st.lines[iface];
}

/** Notes a verdict. → 'alert' (once per episode), 'recovered' (it is over) or null. */
function record(st, iface, l, j, now) {
	const e = entry(st, iface, l);

	switch (j.verdict) {
	case 'low':
		e.good = 0;
		e.low = min(e.low + 1, ALERT_AFTER);

		if (e.low < ALERT_AFTER || e.alerted)
			return null;

		e.alerted = now;
		return 'alert';

	case 'ok':
		if (!e.alerted) {
			e.low = 0;
			return null;
		}

		e.good = j.good ? e.good + 1 : 0;

		if (e.good < CLEAR_AFTER)
			return null;

		e.low = e.good = 0;
		delete e.alerted;
		return 'recovered';
	}

	return null;
}

/** What goes to flash: only the counts that are not zero, so a healthy line never writes. */
function snapshot(st) {
	const out = { v: 1, lines: {} };

	for (let i in sort(keys(st.lines))) {
		const e = st.lines[i];

		if (e.low || e.alerted)
			out.lines[i] = { plan: e.plan, low: e.low, good: e.good, ...(e.alerted ? { alerted: e.alerted } : {}) };
	}

	return out;
}

/* ── the plugin's side ───────────────────────────────────────────────── */

/**
 * The `schedule` reply. `up`: wan_lines(), `mwan3`: installed, `limits`: { <iface>: allowance in bytes },
 * `bytes(iface, line)`: estimate.
 */
function view(cfg, st, up, mwan3, limits, server, bytes) {
	const lines = [], seen = {};

	const add = (iface, u) => {
		const l = cfg.lines[iface] ?? { enabled: false, down_kbit: 0, up_kbit: 0, allow_metered: false };
		const e = st.lines[iface];
		const out = {
			iface, up: !!u, testable: !u || u.primary || !!mwan3, ...l,
			metered: limits[iface] != null, estimate: bytes(iface, l), low: 0,
		};

		if (l.enabled && e?.last)
			out.last = e.last;

		if (l.enabled && e?.plan == `${l.down_kbit}/${l.up_kbit}`) {
			out.low = e.low;

			if (e.alerted)
				out.alerted = e.alerted;
		}

		seen[iface] = true;
		push(lines, out);
	};

	for (let u in up)
		add(u.iface, u);

	for (let i in keys(cfg.lines))
		if (!seen[i])
			add(i, null);

	return {
		enabled: cfg.enabled, frequency: cfg.frequency, day: cfg.day, time: cfg.time,
		server, low_pct: LOW_PCT, alert_after: ALERT_AFTER, lines,
	};
}

export {
	SECTION, LINE, SCRIPT, STATE, DB, DEFAULTS, LOW_PCT, GOOD_PCT, ALERT_AFTER, CLEAR_AFTER, CPU_PCT,
	config, wanted, cron_line, crontab_merge, check_set, plan, estimate, metered, in_use, sqm_limits,
	judge, check_state, record, snapshot, view
};
