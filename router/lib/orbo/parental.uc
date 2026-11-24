// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Parental controls (#58): pure logic shared by the rpcd plugin (router/ucode/orbo-parental.uc)
// and the sync script busybox crond and procd run (router/libexec/orbo-parental). No I/O here, so
// router/tests/unit/parental.test.uc drives all of it. Installed as /usr/share/ucode/orbo/parental.uc.
//
// Model (UCI config /etc/config/orbo_parental, see docs/api.md "orbo.parental")
// - `group`: devices by MAC (`list mac`), `enabled`, `paused` + `pause_until` (Unix seconds; absent
//   = until resumed), `filter` (`off` | `adult`: the per-group DNS filtering hook for #56).
// - `schedule`: weekly offline window of one group: `list day` (sun…sat), `start`/`stop` (HH:MM,
//   local time). A window whose stop is not after its start ends the next day (21:00–07:00);
//   start == stop is a whole day.
// - `device`: a single device paused without changing its group (`mac`, `paused`, `pause_until`).
// A MAC is blocked when an enabled group it belongs to is paused or inside a schedule window, or its
// own `device` section is paused. Local time comes from the POSIX TZ string in
// system.@system[0].timezone, parsed here, so a time zone change applies on the next evaluation
// whatever time zone the calling process has.
//
// Exports are listed at the end (`export { … }`): the ucode of OpenWrt 25.12.6 fails to parse
// `export function` declarations.

'use strict';

const TABLE = 'orbo_parental';
const SET = 'blocked';
const STATE_DIR = '/tmp/orbo/parental';
/** The fw4 include (router/nftables.d/ruleset-post/): fw4 loads it on every start and reload, the sync with `nft -f`. */
const NFT_INCLUDE = '/usr/share/nftables.d/ruleset-post/90-orbo-parental.nft';
const NFT_ELEMENTS = `${STATE_DIR}/blocked.nft`;
const SYNC = '/usr/libexec/orbo-parental';
const SYNC_CMD = `${SYNC} sync`;

const DAYS = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
const FILTERS = ['off', 'adult'];
const WEEK = 10080;	// minutes

const MAX_GROUPS = 16;
const MAX_SCHEDULES = 64;
const MAX_MACS = 64;
const MAX_DEVICES = 128;
const MAX_NAME = 64;
/** Longest pause with an end, minutes (one week). */
const MAX_PAUSE = 10080;

const MAC = /^[0-9A-Fa-f]{2}([:-][0-9A-Fa-f]{2}){5}$/;
const ID = /^[a-z0-9_]{1,32}$/;
const HHMM = /^([01][0-9]|2[0-3]):([0-5][0-9])$/;

/* ── values ──────────────────────────────────────────────────────────── */

/** Upper-case, colon-separated MAC, or null. */
function norm_mac(v) {
	if (type(v) != 'string' || !match(trim(v), MAC))
		return null;

	return uc(replace(trim(v), '-', ':'));
}

function list(v) {
	if (v == null)
		return [];

	return type(v) == 'array' ? v : split(v, /\s+/);
}

function num(v) {
	if (v == null || v === '')
		return null;

	const n = +v;

	return type(n) == 'int' && n > 0 ? n : null;
}

/** 'HH:MM' → minutes since midnight, or null. */
function minutes(v) {
	const m = type(v) == 'string' ? match(v, HHMM) : null;

	return m ? int(m[1]) * 60 + int(m[2]) : null;
}

function hhmm(min) {
	return sprintf('%02d:%02d', int(min / 60), min % 60);
}

function is_name(v) {
	return type(v) == 'string' && length(trim(v)) > 0 && length(v) <= MAX_NAME && !match(v, /[[:cntrl:]]/);
}

/** A section name made from a display name: lower case, [a-z0-9_], at most 24 characters. */
function slug(name) {
	let s = lc(type(name) == 'string' ? name : '');

	s = replace(s, /[^a-z0-9]+/g, '_');
	s = replace(s, /^_+|_+$/g, '');

	return substr(s, 0, 24);
}

/** `base` or `base_2`, `base_3`, … whichever is not taken in `raw` (UCI sections by name). */
function unique_id(raw, base) {
	if (!(base in (raw ?? {})))
		return base;

	for (let i = 2; ; i++)
		if (!(`${base}_${i}` in raw))
			return `${base}_${i}`;
}

function device_id(mac) {
	return 'dev_' + lc(replace(mac, ':', ''));
}

/* ── time zones (POSIX TZ strings) ───────────────────────────────────── */

function days_from_civil(y, m, d) {
	y -= m <= 2 ? 1 : 0;

	const era = int((y >= 0 ? y : y - 399) / 400);
	const yoe = y - era * 400;
	const doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1;
	const doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy;

	return era * 146097 + doe - 719468;
}

function civil_from_days(z) {
	z += 719468;

	const era = int((z >= 0 ? z : z - 146096) / 146097);
	const doe = z - era * 146097;
	const yoe = int((doe - int(doe / 1460) + int(doe / 36524) - int(doe / 146096)) / 365);
	const doy = doe - (365 * yoe + int(yoe / 4) - int(yoe / 100));
	const mp = int((5 * doy + 2) / 153);
	const d = doy - int((153 * mp + 2) / 5) + 1;
	const m = mp < 10 ? mp + 3 : mp - 9;

	return [yoe + era * 400 + (m <= 2 ? 1 : 0), m, d];
}

function is_leap(y) {
	return (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;
}

function floor_div(a, b) {
	const q = int(a / b);

	return q * b > a ? q - 1 : q;
}

/** `[+|-]hh[:mm[:ss]]` at s[i] → [seconds, next index], or null. */
function parse_hms(s, i) {
	const m = match(substr(s, i), /^([+-]?)([0-9]{1,3})(:([0-9]{1,2}))?(:([0-9]{1,2}))?/);

	if (!m)
		return null;

	const secs = int(m[2]) * 3600 + int(m[4] ?? 0) * 60 + int(m[6] ?? 0);

	return [m[1] == '-' ? -secs : secs, i + length(m[0])];
}

/** Zone abbreviation at s[i] (`CET` or `<+03>`) → next index, or null. */
function parse_abbr(s, i) {
	if (substr(s, i, 1) == '<') {
		const j = index(substr(s, i), '>');

		return j > 1 ? i + j + 1 : null;
	}

	const m = match(substr(s, i), /^[A-Za-z]{3,}/);

	return m ? i + length(m[0]) : null;
}

/** One transition rule (`Mm.w.d`, `Jn`, `n`, optional `/time`) at s[i] → [rule, next index]. */
function parse_rule(s, i) {
	let m = match(substr(s, i), /^M([0-9]{1,2})\.([1-5])\.([0-6])/), r = null;

	if (m)
		r = { kind: 'M', mon: int(m[1]), week: int(m[2]), wday: int(m[3]) };
	else if ((m = match(substr(s, i), /^J([0-9]{1,3})/)))
		r = { kind: 'J', day: int(m[1]) };
	else if ((m = match(substr(s, i), /^([0-9]{1,3})/)))
		r = { kind: 'n', day: int(m[1]) };

	if (!r || (r.kind == 'M' && (r.mon < 1 || r.mon > 12)))
		return null;

	i += length(m[0]);
	r.time = 7200;

	if (substr(s, i, 1) == '/') {
		const t = parse_hms(s, i + 1);

		if (!t)
			return null;

		r.time = t[0];
		i = t[1];
	}

	return [r, i];
}

/**
 * Parses a POSIX TZ string (`CET-1CEST,M3.5.0,M10.5.0/3`, `<+0330>-3:30`, `UTC0`).
 * → { std: gmtoff, dst?: gmtoff, start?, end? } with gmtoff in seconds east of UTC; UTC when invalid.
 */
function parse_tz(s) {
	const utc = { std: 0 };

	if (type(s) != 'string' || !length(s))
		return utc;

	let i = parse_abbr(s, 0);
	let o = i == null ? null : parse_hms(s, i);

	if (!o)
		return utc;

	const tz = { std: -o[0] };

	i = o[1];

	if (i >= length(s))
		return tz;

	const j = parse_abbr(s, i);

	if (j == null)
		return tz;

	i = j;
	tz.dst = tz.std + 3600;

	if (i < length(s) && substr(s, i, 1) != ',') {
		o = parse_hms(s, i);

		if (!o)
			return { std: tz.std };

		tz.dst = -o[0];
		i = o[1];
	}

	let a = null, b = null;

	if (substr(s, i, 1) == ',') {
		a = parse_rule(s, i + 1);
		b = a && substr(s, a[1], 1) == ',' ? parse_rule(s, a[1] + 1) : null;

		if (!b)
			return { std: tz.std };
	}

	tz.start = a ? a[0] : { kind: 'M', mon: 3, week: 2, wday: 0, time: 7200 };
	tz.end = b ? b[0] : { kind: 'M', mon: 11, week: 1, wday: 0, time: 7200 };

	return tz;
}

/** Local seconds (midnight of the rule's day in year y, plus its time). */
function rule_local(r, y) {
	let day;

	if (r.kind == 'J')
		day = days_from_civil(y, 1, 1) + r.day - 1 + (is_leap(y) && r.day >= 60 ? 1 : 0);
	else if (r.kind == 'n')
		day = days_from_civil(y, 1, 1) + r.day;
	else {
		const first = days_from_civil(y, r.mon, 1);
		const wd1 = (first % 7 + 7 + 4) % 7;
		const mdays = [31, is_leap(y) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][r.mon - 1];
		let d = 1 + (r.wday - wd1 + 7) % 7 + (r.week - 1) * 7;

		while (d > mdays)
			d -= 7;

		day = first + d - 1;
	}

	return day * 86400 + r.time;
}

/** Seconds east of UTC at Unix time t. */
function gmtoff(tz, t) {
	if (tz.dst == null || !tz.start)
		return tz.std;

	const y = civil_from_days(floor_div(t + tz.std, 86400))[0];
	const on = rule_local(tz.start, y) - tz.std;	// given in standard time
	const off = rule_local(tz.end, y) - tz.dst;		// given in daylight time

	if (on < off)
		return t >= on && t < off ? tz.dst : tz.std;

	return t >= off && t < on ? tz.std : tz.dst;
}

/** Local time at t: { year, mon (1–12), mday, wday (0 = Sunday), hour, min, sec, off }. */
function local(tz, t) {
	const off = gmtoff(tz, t), l = t + off;
	const days = floor_div(l, 86400), secs = l - days * 86400;
	const c = civil_from_days(days);

	return {
		year: c[0], mon: c[1], mday: c[2], wday: (days % 7 + 7 + 4) % 7,
		hour: int(secs / 3600), min: int(secs % 3600 / 60), sec: secs % 60, off,
	};
}

/* ── configuration ──────────────────────────────────────────────────── */

/**
 * The parental config from UCI sections (`uci get` values or cursor get_all), validated:
 * { groups: [...], schedules: [...], devices: [...] } in UCI order. Invalid entries are dropped.
 */
function config(raw) {
	const out = { groups: [], schedules: [], devices: [] };
	let secs = [];

	for (let name, s in (type(raw) == 'object' ? raw : {}))
		if (type(s) == 'object')
			push(secs, { ...s, '.name': name });

	secs = sort(secs, (a, b) => (a['.index'] ?? 0) - (b['.index'] ?? 0));

	const ids = {};

	for (let s in secs) {
		if (s['.type'] != 'group' || length(out.groups) >= MAX_GROUPS)
			continue;

		const macs = [];

		for (let m in list(s.mac)) {
			m = norm_mac(m);

			if (m && !(m in macs) && length(macs) < MAX_MACS)
				push(macs, m);
		}

		const g = {
			id: s['.name'],
			name: is_name(s.name) ? s.name : s['.name'],
			enabled: s.enabled != '0',
			macs,
			filter: s.filter in FILTERS ? s.filter : 'off',
			paused: s.paused == '1',
		};
		const until = num(s.pause_until);

		if (g.paused && until)
			g.pause_until = until;

		push(out.groups, g);
		ids[g.id] = g;
	}

	for (let s in secs) {
		if (s['.type'] != 'schedule' || !ids[s.group] || length(out.schedules) >= MAX_SCHEDULES)
			continue;

		const start = minutes(s.start), stop = minutes(s.stop);
		const days = filter(DAYS, (d) => d in list(s.day));

		if (start == null || stop == null || !length(days))
			continue;

		push(out.schedules, {
			id: s['.name'],
			group: s.group,
			name: is_name(s.name) ? s.name : s['.name'],
			enabled: s.enabled != '0',
			days,
			start: hhmm(start),
			stop: hhmm(stop),
		});
	}

	for (let s in secs) {
		if (s['.type'] != 'device' || length(out.devices) >= MAX_DEVICES)
			continue;

		const mac = norm_mac(s.mac);

		if (!mac || filter(out.devices, (d) => d.mac == mac)[0])
			continue;

		const d = { id: s['.name'], mac, paused: s.paused == '1' };
		const until = num(s.pause_until);

		if (is_name(s.name))
			d.name = s.name;

		if (d.paused && until)
			d.pause_until = until;

		push(out.devices, d);
	}

	return out;
}

/* ── schedules ───────────────────────────────────────────────────────── */

/** Offline windows of a schedule as [start, end) minutes of the week (Sunday 00:00 = 0); end may pass WEEK. */
function windows(s) {
	const a = minutes(s.start), b = minutes(s.stop);
	const len = b > a ? b - a : b + 1440 - a;
	const out = [];

	for (let d in s.days)
		push(out, [index(DAYS, d) * 1440 + a, index(DAYS, d) * 1440 + a + len]);

	return out;
}

function inside(w, x) {
	return (x >= w[0] && x < w[1]) || (x + WEEK >= w[0] && x + WEEK < w[1]);
}

/** Minute of the week at local time l. */
function week_minute(l) {
	return l.wday * 1440 + l.hour * 60 + l.min;
}

/**
 * Schedule state of a group at week minute x (its enabled schedules `scheds`):
 * { active: schedule or null, end: minutes from x to the end of the offline period (null: never),
 *   next: minutes from x to the next offline period that starts after the current one ends }.
 */
function schedule_state(scheds, x) {
	const ws = [];

	for (let s in scheds)
		for (let w in windows(s))
			push(ws, { w, s });

	if (!length(ws))
		return { active: null, end: null, next: null };

	let active = null;

	for (let e in ws)
		if (inside(e.w, x)) {
			active = e.s;
			break;
		}

	// End of the offline period: follow overlapping and back-to-back windows.
	let from = 0;

	if (active) {
		let cur = x, moved = true;

		while (moved && cur - x < WEEK) {
			moved = false;

			for (let e in ws) {
				const end = inside(e.w, cur % WEEK) ? (cur % WEEK >= e.w[0] ? e.w[1] - cur % WEEK : e.w[1] - cur % WEEK - WEEK) : 0;

				if (end > 0) {
					cur += end;
					moved = true;
				}
			}
		}

		if (cur - x >= WEEK)
			return { active, end: null, next: null };

		from = cur - x;
	}

	let next = null;

	for (let e in ws) {
		let d = ((e.w[0] - (x + from)) % WEEK + WEEK) % WEEK;

		if (d == 0)
			d = WEEK;

		if (next == null || d < next)
			next = d;
	}

	return { active, end: active ? from : null, next: next == null ? null : from + next };
}

/* ── evaluation ──────────────────────────────────────────────────────── */

function pause_active(o, now) {
	return o.paused && (o.pause_until == null || now < o.pause_until);
}

/**
 * What is enforced at Unix time `now` in time zone `tz` (parse_tz()):
 * { groups: { id: state }, devices: { mac: state }, macs: [blocked MACs, sorted],
 *   blocked: { "g:<id>" | "d:<mac>": { reason, schedule? } } }.
 * A state is { blocked, reason?: "pause" | "schedule", schedule?, until?, next_pause? } with times
 * in Unix seconds (`until` absent while blocked: until resumed).
 */
function evaluate(cfg, now, tz) {
	const l = local(tz, now), x = week_minute(l), base = now - l.sec;
	const at = (m) => m == null ? null : base + m * 60;
	const out = { groups: {}, devices: {}, macs: [], blocked: {} };
	const macs = {};

	for (let g in cfg.groups) {
		const st = { blocked: false };
		const ss = schedule_state(filter(cfg.schedules, (s) => s.group == g.id && s.enabled), x);

		if (g.enabled) {
			if (pause_active(g, now)) {
				st.blocked = true;
				st.reason = 'pause';

				if (g.pause_until)
					st.until = g.pause_until;
			}
			else if (ss.active) {
				st.blocked = true;
				st.reason = 'schedule';
				st.schedule = ss.active.id;

				if (ss.end != null)
					st.until = at(ss.end);
			}

			if (ss.next != null)
				st.next_pause = at(ss.next);
		}

		out.groups[g.id] = st;

		if (st.blocked && length(g.macs)) {
			out.blocked[`g:${g.id}`] = st.schedule ? { reason: st.reason, schedule: st.schedule } : { reason: st.reason };

			for (let m in g.macs)
				macs[m] = true;
		}
	}

	for (let d in cfg.devices) {
		const st = { blocked: pause_active(d, now) };

		if (st.blocked) {
			st.reason = 'pause';

			if (d.pause_until)
				st.until = d.pause_until;

			out.blocked[`d:${d.mac}`] = { reason: 'pause' };
			macs[d.mac] = true;
		}

		out.devices[d.mac] = st;
	}

	out.macs = sort(keys(macs));

	return out;
}

/* ── cron ────────────────────────────────────────────────────────────── */

/**
 * crontab lines that run the sync at every schedule transition (local time, weekly) and when a
 * timed pause ends (that date only). Sorted, no duplicates; [] when nothing is timed.
 */
function cron_lines(cfg, now, tz) {
	const at = {};	// "M H" → { day: true }
	const once = {};
	const on = {};

	for (let g in cfg.groups)
		on[g.id] = g.enabled && length(g.macs) > 0;

	for (let s in cfg.schedules) {
		if (!s.enabled || !on[s.group])
			continue;

		for (let w in windows(s))
			for (let m in [w[0] % WEEK, w[1] % WEEK]) {
				const k = sprintf('%d %d', m % 60, int(m % 1440 / 60));

				at[k] ??= {};
				at[k][int(m / 1440)] = true;
			}
	}

	const timed = [];

	for (let g in cfg.groups)
		if (on[g.id] && g.paused && g.pause_until > now)
			push(timed, g.pause_until);

	for (let d in cfg.devices)
		if (d.paused && d.pause_until > now)
			push(timed, d.pause_until);

	for (let t in timed) {
		// First whole minute at or after the end: cron starts jobs at second 0.
		const l = local(tz, t + (60 - t % 60) % 60);

		once[sprintf('%d %d %d %d *', l.min, l.hour, l.mday, l.mon)] = true;
	}

	const lines = [];

	for (let k, days in at) {
		const d = sort(map(keys(days), (v) => int(v)), (a, b) => a - b);

		push(lines, sprintf('%s * * %s %s', k, length(d) == 7 ? '*' : join(',', d), SYNC_CMD));
	}

	for (let k in once)
		push(lines, `${k} ${SYNC_CMD}`);

	return sort(lines);
}

/** True for a crontab line this module owns. */
function cron_owned(line) {
	return index(line, SYNC) >= 0;
}

/** `text` (a crontab) with Orbo's parental lines replaced by `lines`; everything else kept as is. */
function crontab_merge(text, lines) {
	const keep = [];

	for (let l in split(text ?? '', '\n'))
		if (!cron_owned(l))
			push(keep, l);

	while (length(keep) && keep[-1] == '')
		pop(keep);

	for (let l in lines)
		push(keep, l);

	return length(keep) ? join('\n', keep) + '\n' : '';
}

/* ── nftables ────────────────────────────────────────────────────────── */

/** Contents of NFT_ELEMENTS for the blocked MACs (validated); a comment only when there are none. */
function nft_elements(macs) {
	const ok = [];

	for (let m in macs ?? []) {
		m = norm_mac(m);

		if (m)
			push(ok, lc(m));
	}

	if (!length(ok))
		return '# nothing blocked\n';

	return sprintf('add element inet %s %s { %s }\n', TABLE, SET, join(', ', ok));
}

/* ── events ──────────────────────────────────────────────────────────── */

/**
 * Events for the transitions from `prev` to `cur` (evaluate().blocked maps), for orbo.eventlog:
 * paused, schedule started, resumed. Type `device`, keys events.parental.*.
 */
function transitions(prev, cur, cfg) {
	const out = [];
	const group = {}, sched = {};

	for (let g in cfg.groups)
		group[g.id] = g;

	for (let s in cfg.schedules)
		sched[s.id] = s;

	const subject = (k) => {
		if (substr(k, 0, 2) == 'g:') {
			const g = group[substr(k, 2)];

			return { name: g?.name ?? substr(k, 2), devices: length(g?.macs ?? []) };
		}

		const mac = substr(k, 2);
		const d = filter(cfg.devices, (x) => x.mac == mac)[0];

		return { name: d?.name ?? mac, devices: 1, mac: lc(mac) };
	};

	const ev = (k, sev, key, extra) => {
		const s = subject(k);
		const e = { type: 'device', severity: sev, key, params: { name: s.name, devices: s.devices, ...(extra ?? {}) } };

		if (s.mac)
			e.mac = s.mac;

		push(out, e);
	};

	for (let k, v in cur) {
		const p = prev?.[k];

		if (p && p.reason == v.reason && p.schedule == v.schedule)
			continue;

		if (v.reason == 'schedule')
			ev(k, 'info', 'events.parental.schedule-start', { schedule: sched[v.schedule]?.name ?? v.schedule });
		else
			ev(k, 'info', 'events.parental.paused');
	}

	for (let k in keys(prev ?? {}))
		if (!cur[k])
			ev(k, 'success', 'events.parental.resumed');

	return out;
}

/* ── DNS filtering hook (#56) ────────────────────────────────────────── */

function dns_tag(id) {
	return `orbo_parental_${id}`;
}

/**
 * Per-group DNS filtering, for the DNS/blocklist plugin (#56): one entry per enabled group with
 * filtering on: { group, tag, filter, macs }. `tag` is the dnsmasq tag (`orbo_parental_<group>`)
 * #56 assigns to the group's MACs and maps to its filtering upstream. Nothing here writes dnsmasq.
 */
function dns_hook(cfg) {
	const out = [];

	for (let g in cfg.groups)
		if (g.enabled && g.filter != 'off' && length(g.macs))
			push(out, { group: g.id, tag: dns_tag(g.id), filter: g.filter, macs: [...g.macs] });

	return out;
}

/* ── API: views and validation ───────────────────────────────────────── */

/** The orbo.parental `status` reply (without the runtime fields the plugin adds). */
function status_view(cfg, now, tz) {
	const ev = evaluate(cfg, now, tz);
	const groups = [], devices = [];

	for (let g in cfg.groups)
		push(groups, {
			...g,
			dns_tag: dns_tag(g.id),
			schedules: filter(cfg.schedules, (s) => s.group == g.id),
			state: ev.groups[g.id],
		});

	for (let d in cfg.devices) {
		const v = { ...d, groups: map(filter(cfg.groups, (g) => d.mac in g.macs), (g) => g.id), state: ev.devices[d.mac] };

		delete v.id;
		push(devices, v);
	}

	return { now, groups, devices, blocked: ev.macs, dns: dns_hook(cfg) };
}

function check_id(f, key, id) {
	if (id != null && (type(id) != 'string' || !match(id, ID)))
		f[key] = 'bad-name';
}

/** Validates a setGroup input → null or fields (`group.<field>`). */
function check_group(g) {
	const f = {};

	if (type(g) != 'object')
		return { group: 'required' };

	check_id(f, 'group.id', g.id);

	if (!is_name(g.name))
		f['group.name'] = g.name == null || g.name === '' ? 'required' : 'bad-value';

	if (type(g.macs) != 'array')
		f['group.macs'] = 'required';
	else if (length(g.macs) > MAX_MACS)
		f['group.macs'] = 'too-many';
	else {
		const seen = {};

		for (let i = 0; i < length(g.macs); i++) {
			const m = norm_mac(g.macs[i]);

			if (!m)
				f[`group.macs.${i}`] = 'bad-value';
			else if (seen[m])
				f[`group.macs.${i}`] = 'exists';
			else
				seen[m] = true;
		}
	}

	if (g.filter != null && !(g.filter in FILTERS))
		f['group.filter'] = 'bad-value';

	if (g.enabled != null && type(g.enabled) != 'bool')
		f['group.enabled'] = 'bad-value';

	return length(f) ? f : null;
}

/** Validates a setSchedule input → null or fields (`schedule.<field>`). */
function check_schedule(s) {
	const f = {};

	if (type(s) != 'object')
		return { schedule: 'required' };

	check_id(f, 'schedule.id', s.id);

	if (type(s.group) != 'string' || !length(s.group))
		f['schedule.group'] = 'required';
	else if (!match(s.group, ID))
		f['schedule.group'] = 'bad-name';

	if (!is_name(s.name))
		f['schedule.name'] = s.name == null || s.name === '' ? 'required' : 'bad-value';

	if (type(s.days) != 'array' || !length(s.days))
		f['schedule.days'] = 'required';
	else
		for (let i = 0; i < length(s.days); i++)
			if (!(s.days[i] in DAYS))
				f[`schedule.days.${i}`] = 'bad-value';

	for (let k in ['start', 'stop'])
		if (minutes(s[k]) == null)
			f[`schedule.${k}`] = s[k] == null ? 'required' : 'bad-value';

	if (s.enabled != null && type(s.enabled) != 'bool')
		f['schedule.enabled'] = 'bad-value';

	return length(f) ? f : null;
}

/** Validates a pause/resume target ({ group } or { mac }, `minutes` for pause) → null or fields. */
function check_target(a, pause) {
	const f = {};
	const has_g = type(a.group) == 'string' && length(a.group) > 0, has_m = type(a.mac) == 'string' && length(a.mac) > 0;

	if (has_g == has_m)
		f[has_g ? 'mac' : 'group'] = has_g ? 'bad-value' : 'required';
	else if (has_g && !match(a.group, ID))
		f.group = 'bad-name';
	else if (has_m && !norm_mac(a.mac))
		f.mac = 'bad-value';

	if (pause && a.minutes != null && (type(a.minutes) != 'int' || a.minutes < 0 || a.minutes > MAX_PAUSE))
		f.minutes = 'out-of-range';

	return length(f) ? f : null;
}

/* ── API: staged changes (orbo.apply ops) ────────────────────────────── */

function sec_of(raw, id, t) {
	const s = raw?.[id];

	return type(s) == 'object' && s['.type'] == t ? s : null;
}

/** [ops, label] for setGroup on the session view `raw`, or [null, fields]. */
function group_ops(raw, g) {
	const macs = map(g.macs, norm_mac);
	const vals = { name: trim(g.name), enabled: g.enabled === false ? '0' : '1', filter: g.filter ?? 'off' };
	const ops = [];
	let id = g.id;

	if (id != null) {
		const cur = sec_of(raw, id, 'group');

		if (!cur)
			return [null, { 'group.id': 'not-found' }];

		if (length(macs))
			vals.mac = macs;

		push(ops, { op: 'set', config: TABLE, section: id, values: vals });

		if (!length(macs) && cur.mac != null)
			push(ops, { op: 'delete', config: TABLE, section: id, options: ['mac'] });
	}
	else {
		if (length(filter(values(raw ?? {}), (s) => s?.['.type'] == 'group')) >= MAX_GROUPS)
			return [null, { group: 'too-many' }];

		id = unique_id(raw, slug(g.name) || 'group');

		if (length(macs))
			vals.mac = macs;

		push(ops, { op: 'add', config: TABLE, type: 'group', name: id, values: vals });
	}

	return [ops, `Parental group ${vals.name}`, id];
}

function delete_group_ops(raw, id) {
	if (!sec_of(raw, id, 'group'))
		return [null, { id: 'not-found' }];

	const ops = [];

	for (let n, s in raw)
		if (s?.['.type'] == 'schedule' && s.group == id)
			push(ops, { op: 'delete', config: TABLE, section: n });

	push(ops, { op: 'delete', config: TABLE, section: id });

	return [ops, `Delete parental group ${raw[id].name ?? id}`];
}

function schedule_ops(raw, s) {
	if (!sec_of(raw, s.group, 'group'))
		return [null, { 'schedule.group': 'not-found' }];

	const vals = {
		group: s.group, name: trim(s.name), enabled: s.enabled === false ? '0' : '1',
		day: filter(DAYS, (d) => d in s.days), start: s.start, stop: s.stop,
	};

	if (s.id != null) {
		if (!sec_of(raw, s.id, 'schedule'))
			return [null, { 'schedule.id': 'not-found' }];

		return [[{ op: 'set', config: TABLE, section: s.id, values: vals }], `Schedule ${vals.name}`, s.id];
	}

	if (length(filter(values(raw ?? {}), (x) => x?.['.type'] == 'schedule')) >= MAX_SCHEDULES)
		return [null, { schedule: 'too-many' }];

	const id = unique_id(raw, substr(`${s.group}_${slug(s.name) || 'schedule'}`, 0, 32));

	return [[{ op: 'add', config: TABLE, type: 'schedule', name: id, values: vals }], `Schedule ${vals.name}`, id];
}

function delete_schedule_ops(raw, id) {
	if (!sec_of(raw, id, 'schedule'))
		return [null, { id: 'not-found' }];

	return [[{ op: 'delete', config: TABLE, section: id }], `Delete schedule ${raw[id].name ?? id}`];
}

/** Device section of `mac` in the session view (by option, whatever its name). */
function device_section(raw, mac) {
	for (let n, s in raw ?? {})
		if (s?.['.type'] == 'device' && norm_mac(s.mac) == mac)
			return n;

	return null;
}

/** pause (`pause` true) or resume ops for a { group } or { mac } target; `minutes` > 0 sets an end. */
function pause_ops(raw, a, pause, now) {
	const vals = { paused: pause ? '1' : '0' };
	const timed = pause && type(a.minutes) == 'int' && a.minutes > 0;
	const verb = pause ? 'Pause' : 'Resume';

	if (timed)
		vals.pause_until = `${now + a.minutes * 60}`;

	if (a.group) {
		const g = sec_of(raw, a.group, 'group');

		if (!g)
			return [null, { group: 'not-found' }];

		const ops = [{ op: 'set', config: TABLE, section: a.group, values: vals }];

		if (!timed && g.pause_until != null)
			push(ops, { op: 'delete', config: TABLE, section: a.group, options: ['pause_until'] });

		return [ops, `${verb} ${g.name ?? a.group}`];
	}

	const mac = norm_mac(a.mac);
	const n = device_section(raw, mac);

	if (!pause)
		return [n ? [{ op: 'delete', config: TABLE, section: n }] : [], `${verb} ${mac}`];

	if (n) {
		const ops = [{ op: 'set', config: TABLE, section: n, values: vals }];

		if (!timed && raw[n].pause_until != null)
			push(ops, { op: 'delete', config: TABLE, section: n, options: ['pause_until'] });

		return [ops, `${verb} ${mac}`];
	}

	if (length(filter(values(raw ?? {}), (s) => s?.['.type'] == 'device')) >= MAX_DEVICES)
		return [null, { mac: 'too-many' }];

	return [[{ op: 'add', config: TABLE, type: 'device', name: unique_id(raw, device_id(mac)), values: { mac, ...vals } }], `${verb} ${mac}`];
}

export {
	TABLE, SET, STATE_DIR, NFT_INCLUDE, NFT_ELEMENTS, SYNC, SYNC_CMD, DAYS, FILTERS, WEEK,
	MAX_GROUPS, MAX_SCHEDULES, MAX_MACS, MAX_DEVICES, MAX_PAUSE,
	norm_mac, minutes, slug, unique_id, device_id,
	days_from_civil, civil_from_days, parse_tz, gmtoff, local,
	config, windows, schedule_state, evaluate,
	cron_lines, cron_owned, crontab_merge,
	nft_elements,
	transitions, dns_hook, dns_tag,
	status_view, check_group, check_schedule, check_target,
	group_ops, delete_group_ops, schedule_ops, delete_schedule_ops, pause_ops
};
