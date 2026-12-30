// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Weekly summary (#398): pure logic. When it is due, the small record of the week (outages and new
// devices, which no other part of Orbo keeps for seven days) and the text of the message, in English or
// French. No I/O: /usr/libexec/orbo-weekly gathers and queues, router/lib/orbo/notifyq.uc stores and sends.
// Installed as /usr/share/ucode/orbo/weekly.uc ('orbo.weekly').
//
// The record (notifyq weekly(): RAM, copied to /etc/orbo/notify-weekly.json now and then):
//   { v: 1, since, handled, saved, upto, cur, out, min, new }
//   since    when the record began (summary turned on)        handled  no summary for a time up to this one
//   saved    last copy to flash                               upto     newest connection sample counted
//   cur      { <uplink|net>: { t, good, from } }: last sample, whether it had an answer, outage going on
//   out      [[<uplink|net>, from, to]]: outages of two minutes or more
//   min      { <start of 6 hours>: { <uplink|net>: minutes measured } }
//   new      [{ mac, name?, ts }]: devices never seen before
// `net` is the Internet as a whole: down only while no uplink answers.

'use strict';

import * as P from 'orbo.parental';
import * as N from 'orbo.notify';

const WEEK = 7 * 86400;

/** A summary missed (router off or offline) still goes out within this many seconds; then it is skipped. */
const CATCH_UP = N.WEEKLY_MAX_AGE;

/** The record is brought up to date every hour (the connection samples it reads are kept 24 h). */
const FOLD_EVERY = 3600;
/** Copied to flash once a day, or an hour after the last copy when an outage ended or began. */
const SAVE_EVERY = 86400, SAVE_MIN = 3600;

const NET = 'net';
const BLOCK = 6 * 3600;
/** Shorter outages are not counted: one minute without an answer happens on healthy lines. */
const MIN_OUTAGE = 120;
/** Samples further apart than this do not follow each other (router off, measuring stopped). */
const GAP = 300;
/** An outage survives a gap this long: people restart the router because the Internet is down. */
const RESTART_GAP = 3600;

const MAX_OUT = 300, MAX_NEW = 100;

/** Shown at most. */
const TOP = 5, NEW_SHOWN = 5;
/** Longest device or line name in the message (bytes). */
const MAX_NAME = 40;

/* ── when ─────────────────────────────────────────────────────────────── */

/** Unix time of `min` minutes after local midnight of day number `days`. */
function at(tz, days, min) {
	const l = days * 86400 + min * 60;

	// Twice: the second time with the offset in force at that moment.
	return l - P.gmtoff(tz, l - P.gmtoff(tz, l - tz.std));
}

function day_of(tz, w, now) {
	const l = P.local(tz, now);

	return P.days_from_civil(l.year, l.mon, l.mday) - (l.wday - index(N.DAYS, w.day) + 7) % 7;
}

function minutes(w) {
	return int(substr(w.time, 0, 2)) * 60 + int(substr(w.time, 3, 2));
}

/** The latest chosen time (`w`: { day, time }) that is not after `now`. */
function slot(tz, w, now) {
	const d = day_of(tz, w, now), t = at(tz, d, minutes(w));

	return t <= now ? t : at(tz, d - 7, minutes(w));
}

/** The next chosen time after `now`. */
function next_slot(tz, w, now) {
	const d = day_of(tz, w, now), t = at(tz, d, minutes(w));

	return t > now ? t : at(tz, d + 7, minutes(w));
}

/** The chosen time to send a summary for now, or null (already handled, or too long ago). */
function due(st, tz, w, now) {
	const s = slot(tz, w, now);

	return type(st?.handled) == 'int' && s > st.handled && now - s <= CATCH_UP ? s : null;
}

/* ── the record of the week ───────────────────────────────────────────── */

/** A new record: nothing is due for a time before `now`. */
function fresh(now) {
	return { v: 1, since: now, handled: now, saved: now, upto: 0, cur: {}, out: [], min: {}, new: [] };
}

function check(st) {
	if (type(st) != 'object' || st.v != 1 || type(st.since) != 'int' || type(st.handled) != 'int')
		return null;

	for (let k in ['cur', 'min'])
		if (type(st[k]) != 'object')
			st[k] = {};

	for (let k in ['out', 'new'])
		if (type(st[k]) != 'array')
			st[k] = [];

	st.upto = type(st.upto) == 'int' ? st.upto : 0;
	st.saved = type(st.saved) == 'int' ? st.saved : 0;

	return st;
}

/** true: something answered; false: nothing did, or the line was down; null: not measured. */
function answered(s) {
	if (s.ms != null || (s.loss != null && s.loss < 100))
		return true;

	return s.loss != null || s.state == 'down' ? false : null;
}

function close_outage(st, id, c, to) {
	if (to - c.from >= MIN_OUTAGE)
		push(st.out, [id, c.from, to]);

	delete c.from;
}

/**
 * One minute of `id`. An outage begins only right after a minute with an answer: a line that never
 * answers pings (some providers block them) or a router that is still starting has no outage.
 */
function one(st, id, t, good) {
	const c = st.cur[id] ??= {};
	const gap = c.t == null ? null : t - c.t;

	if (c.from != null && gap > RESTART_GAP)
		close_outage(st, id, c, c.t + 60);

	if (good) {
		if (c.from != null)
			close_outage(st, id, c, gap <= GAP ? t : c.t + 60);
	}
	else if (c.from == null && c.good && gap <= GAP)
		c.from = t;

	if (good || c.from != null) {
		const b = `${t - t % BLOCK}`;

		st.min[b] ??= {};
		st.min[b][id] = (st.min[b][id] ?? 0) + 1;
	}

	c.t = t;
	c.good = good;
}

/**
 * Adds the connection samples newer than the last ones counted (`ring`: orbo.quality, 24 h) and forgets
 * what is older than the week. → true when an outage began or ended.
 */
function fold(st, ring, now) {
	const before = sprintf('%J', [length(st.out), map(keys(st.cur), (k) => st.cur[k].from)]);

	// The clock went back: start again from here.
	if (st.upto > now + 120) {
		st.upto = now;
		st.cur = {};
	}

	const at_ = {};
	let upto = st.upto;

	for (let id, u in ring?.uplinks ?? {})
		for (let s in u?.samples ?? []) {
			if (s.t <= st.upto || s.t > now)
				continue;

			const g = answered(s);

			if (g == null)
				continue;

			at_[`${s.t}`] ??= {};
			at_[`${s.t}`][id] = g;
			upto = max(upto, s.t);
		}

	for (let t in sort(map(keys(at_), (k) => +k), (a, b) => a - b)) {
		let any = false;

		for (let id, g in at_[`${t}`]) {
			one(st, id, t, g);
			any ||= g;
		}

		one(st, NET, t, any);
	}

	st.upto = upto;

	const old = now - WEEK - 86400;

	st.out = slice(filter(st.out, (o) => o[2] > old), -MAX_OUT);
	st.new = slice(filter(st.new, (d) => d.ts > old), -MAX_NEW);

	for (let b in keys(st.min))
		if (+b < old)
			delete st.min[b];

	return sprintf('%J', [length(st.out), map(keys(st.cur), (k) => st.cur[k].from)]) != before;
}

/** Whether the record should be copied to flash now (`changed`: from fold()). */
function save_due(st, changed, now) {
	const age = now - st.saved;

	return age < 0 || age >= SAVE_EVERY || (changed && age >= SAVE_MIN);
}

/** Remembers a device seen for the first time (`p` of N.device_new). */
function note_device(st, p, now) {
	const d = { mac: p.mac, ts: now };

	if (p.name)
		d.name = p.name;

	push(st.new, d);
	st.new = slice(st.new, -MAX_NEW);
}

/** Outages of `id` in [from, now]: { id, n, secs, minutes (measured), longest?: [from, secs], ongoing? }. */
function outages(st, id, from, now) {
	const r = { id, n: 0, secs: 0, minutes: 0 };
	const c = st.cur[id];
	const list = filter(st.out, (o) => o[0] == id && o[2] > from);

	if (c?.from != null && c.t + 60 - c.from >= MIN_OUTAGE && c.t + 60 > from) {
		push(list, [id, c.from, c.t + 60]);
		r.ongoing = now - c.t <= FOLD_EVERY;
	}

	for (let o in list) {
		const a = max(o[1], from), secs = min(o[2], now) - a;

		r.n++;
		r.secs += secs;

		if (!r.longest || secs > r.longest[1])
			r.longest = [a, secs];
	}

	for (let b, m in st.min)
		if (+b + BLOCK > from)
			r.minutes += m[id] ?? 0;

	r.minutes = min(r.minutes, WEEK / 60);

	return r;
}

/** The newest connection sample, a few minutes old at most, found no Internet. */
function down_now(st, now) {
	const c = st.cur[NET];

	return c?.from != null && now - c.t <= GAP;
}

/**
 * The Internet, then each line when at least two were measured for half of the time (dual WAN) and one
 * had an outage of its own. Null when the connection was measured for less than an hour.
 */
function internet(st, from, now) {
	const net = outages(st, NET, from, now);

	if (net.minutes < 60 && !net.n)
		return null;

	const ids = {};

	for (let b, m in st.min)
		for (let id in keys(m))
			if (id != NET)
				ids[id] = true;

	const lines = filter(map(sort(keys(ids)), (id) => outages(st, id, from, now)), (l) => l.minutes * 2 >= net.minutes);

	return { net, lines: length(lines) > 1 ? filter(lines, (l) => l.n) : [] };
}

/* ── the message ──────────────────────────────────────────────────────── */

const TEXT = {
	en: {
		months: ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'],
		period: '{from} to {to}',
		internet: 'Internet',
		none: '{line}: no outage',
		one: '{line}: 1 outage, {total} ({longest})',
		many: '{line}: {n} outages, {total} in total (longest: {longest}, {len})',
		ongoing: 'still down',
		measured: 'Measured for {n} of 7 days.',
		measured_h: 'Measured for {n} h only.',
		new: 'New devices: {n}',
		new_since: 'New devices since {since}: {n}',
		more: '- and {n} more',
		data: 'Data used',
		data_since: 'Data used since {since}',
		top: 'Top devices',
		'update.orbo': 'Update available: Orbo {version}',
		'update.packages': 'Updates available: {count} packages',
		'update.package': 'Update available: 1 package',
		'update.both': 'Updates available: Orbo {version} and {count} more',
		backup: 'Last backup: {date}',
		backup_failed: 'The last backup failed ({date}).',
		backup_good: 'Last good one: {date}.',
		nothing: 'Nothing to report this week.',
		unknown: 'Unknown device ({mac})',
		vendor: '{vendor} device ({mac})',
		units: ['MB', 'GB', 'TB'],
	},
	fr: {
		months: ['janv.', 'févr.', 'mars', 'avr.', 'mai', 'juin', 'juil.', 'août', 'sept.', 'oct.', 'nov.', 'déc.'],
		period: 'Du {from} au {to}',
		internet: 'Internet',
		none: '{line} : aucune coupure',
		one: '{line} : 1 coupure, {total} ({longest})',
		many: '{line} : {n} coupures, {total} au total (la plus longue : {longest}, {len})',
		ongoing: 'toujours en cours',
		measured: 'Mesuré pendant {n} jours sur 7.',
		measured_h: 'Mesuré pendant {n} h seulement.',
		new: 'Nouveaux appareils : {n}',
		new_since: 'Nouveaux appareils depuis le {since} : {n}',
		more: '- et {n} de plus',
		data: 'Données utilisées',
		data_since: 'Données utilisées depuis le {since}',
		top: 'Appareils les plus gourmands',
		'update.orbo': 'Mise à jour disponible : Orbo {version}',
		'update.packages': 'Mises à jour disponibles : {count} paquets',
		'update.package': 'Mise à jour disponible : 1 paquet',
		'update.both': 'Mises à jour disponibles : Orbo {version} et {count} de plus',
		backup: 'Dernière sauvegarde : {date}',
		backup_failed: 'La dernière sauvegarde a échoué ({date}).',
		backup_good: 'Dernière réussie : {date}.',
		nothing: 'Rien à signaler cette semaine.',
		unknown: 'Appareil inconnu ({mac})',
		vendor: 'Appareil {vendor} ({mac})',
		units: ['Mo', 'Go', 'To'],
	},
};

/** A name on one line, at most MAX_NAME bytes. The channels send plain text: markup needs no escaping. */
function clean_name(s) {
	return N.cut(trim(replace(`${s ?? ''}`, /[[:cntrl:]]+/g, ' ')), MAX_NAME);
}

function day(T, tz, ts) {
	const l = P.local(tz, ts);

	return `${l.mday} ${T.months[l.mon - 1]}`;
}

function date_time(T, tz, ts) {
	return `${day(T, tz, ts)} ${N.clock(tz, ts)}`;
}

/** Decimal units, as operators count. */
function volume(T, lang, bytes) {
	const s = bytes >= 999950000000 ? sprintf('%.2f %s', bytes / 1000000000000.0, T.units[2])
		: bytes >= 999500000 ? sprintf('%.1f %s', bytes / 1000000000.0, T.units[1])
		: sprintf('%d %s', max(int(bytes / 1000000.0 + 0.5), 1), T.units[0]);

	return lang == 'fr' ? replace(s, '.', ',') : s;
}

function outage_line(T, lang, tz, name, r) {
	if (!r.n)
		return N.fill(T.none, { line: name });

	const s = N.fill(r.n == 1 ? T.one : T.many, {
		line: name, n: r.n, total: N.duration(lang, r.secs),
		longest: date_time(T, tz, r.longest[0]), len: N.duration(lang, r.longest[1]),
	});

	return r.ongoing ? `${s}, ${T.ongoing}` : s;
}

/**
 * The body of the message. `d`: {
 *   now, from,
 *   internet?: internet(), names: { <uplink>: name },
 *   new?: { since?, list: [names], total },
 *   data?: { since?, lines: [[name, bytes]], top: [[name, bytes]] },
 *   update?: { version?, count? }, backup?: { ts, ok, good? } }
 * A section without data is left out; one that does not cover the week says since when.
 */
function text(d, lang, tz) {
	lang = lang in TEXT ? lang : 'en';
	tz ??= { std: 0 };

	const T = TEXT[lang];
	const parts = [];

	if (d.internet) {
		const lines = [outage_line(T, lang, tz, T.internet, d.internet.net)];
		const m = d.internet.net.minutes;

		for (let l in d.internet.lines)
			push(lines, outage_line(T, lang, tz, clean_name(d.names?.[l.id] ?? l.id), l));

		if (m < WEEK / 60 * 0.9)
			push(lines, m < 1440 ? N.fill(T.measured_h, { n: max(int(m / 60), 1) }) : N.fill(T.measured, { n: min(int(m / 1440.0 + 0.5), 6) }));

		push(parts, lines);
	}

	if (d.new?.total) {
		const names = slice(d.new.list, 0, NEW_SHOWN);
		const lines = [N.fill(d.new.since ? T.new_since : T.new, { n: d.new.total, since: d.new.since ? day(T, tz, d.new.since) : '' })];

		for (let n in names)
			push(lines, `- ${clean_name(n)}`);

		if (d.new.total > length(names))
			push(lines, N.fill(T.more, { n: d.new.total - length(names) }));

		push(parts, lines);
	}

	if (length(d.data?.lines) || length(d.data?.top)) {
		const lines = [d.data.since ? N.fill(T.data_since, { since: date_time(T, tz, d.data.since) }) : T.data];

		for (let l in d.data.lines ?? [])
			push(lines, `- ${clean_name(l[0])}${lang == 'fr' ? ' ' : ''}: ${volume(T, lang, l[1])}`);

		if (length(d.data.top)) {
			push(lines, T.top);

			for (let l in slice(d.data.top, 0, TOP))
				push(lines, `- ${clean_name(l[0])}${lang == 'fr' ? ' ' : ''}: ${volume(T, lang, l[1])}`);
		}

		push(parts, lines);
	}

	const tail = [];

	if (d.update?.version || d.update?.count) {
		const u = d.update;

		push(tail, N.fill(T[u.version ? (u.count ? 'update.both' : 'update.orbo') : (u.count == 1 ? 'update.package' : 'update.packages')], u));
	}

	if (d.backup) {
		if (d.backup.ok)
			push(tail, N.fill(T.backup, { date: date_time(T, tz, d.backup.ts) }));
		else
			push(tail, N.fill(T.backup_failed, { date: date_time(T, tz, d.backup.ts) })
				+ (d.backup.good ? ' ' + N.fill(T.backup_good, { date: date_time(T, tz, d.backup.good) }) : ''));
	}

	if (length(tail))
		push(parts, tail);

	if (!length(parts))
		push(parts, [T.nothing]);

	unshift(parts, [N.fill(T.period, { from: day(T, tz, d.from), to: day(T, tz, d.now) })]);

	return join('\n\n', map(parts, (p) => join('\n', p)));
}

/** What to call a device without a name: its maker or "unknown", with the end of its MAC address. */
function nameless(lang, mac, vendor) {
	const T = TEXT[lang] ?? TEXT.en;

	return N.fill(vendor ? T.vendor : T.unknown, { vendor, mac: `…${substr(mac, -5)}` });
}

export {
	WEEK, CATCH_UP, FOLD_EVERY, TOP,
	slot, next_slot, due, fresh, check, fold, save_due, note_device, outages, down_now, internet,
	clean_name, nameless, text
};
