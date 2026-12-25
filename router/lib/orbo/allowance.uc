// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Data allowance per uplink (#363): pure logic shared by the cron script (router/libexec/orbo-allowance)
// and the rpcd plugin (router/ucode/orbo-allowance.uc). No I/O here, so router/tests/unit can drive it.
//
// Model
// - /etc/config/orbo_allowance holds what the user chose per uplink (wan, wan2, wwan): monthly limit,
//   reset day, cut-off. It is a config of its own so that writing it never mixes with a change set that
//   is staged or waiting for Keep.
// - The state counts bytes per uplink since the period began: { v, boot, mono, names, uplinks: { <id>:
//   { day, limit, key, used, unsure, a80, a100, lifted, cut, cut_at, prev, c: { dev, idx, rx, tx } } } }.
//   It lives in RAM; a copy goes to flash rarely (save_due).
// - `key` numbers a period by the month it starts in (year * 12 + month - 1), so a time zone change or
//   another reset day never looks like a new month.
// - Device counters start at zero at boot and when a device is created: that, and the copy of the last
//   counters, is how nothing is counted twice or lost across restarts, reconnections and renames.

'use strict';

import * as P from 'orbo.parental';

const UPLINKS = ['wan', 'wan2', 'wwan'];

const CONFIG = 'orbo_allowance';
const DIR = '/tmp/orbo/allowance';
const DB = '/etc/orbo/allowance.json';
/** Made by the ntp hotplug hook (90-orbo-clock) once a time server set the clock since boot. */
const CLOCK = '/var/run/orbo/clock';
const SCRIPT = '/usr/libexec/orbo-allowance';
const TABLE = 'orbo_allowance';

/** Operators sell decimal gigabytes: 1 MB = 1 000 000 bytes. */
const MB = 1000000;
/** Largest limit or usage, in MB (1 PB: fits a 32-bit ubus integer). */
const MAX_MB = 1000000000;

const WARN_PCT = 80;

/** Fastest a counter may grow, bytes/s (10 Gbit/s each way): more is a driver glitch, not traffic. */
const MAX_RATE = 2500000000;

/** Flash writes: at most one an hour, or one per 1 % of the limit but never within 10 minutes. */
const SAVE_EVERY = 3600, SAVE_MIN = 600;

/** Without any time server, the clock is taken as it is after this uptime (seconds). */
const CLOCK_GIVE_UP = 3600;
/** A clock before 2025 was never set. */
const CLOCK_FLOOR = 1735689600;

/** Seconds left to send the "100 %" notification before the uplink is cut. */
const CUT_DELAY = 45;

function int_opt(v) {
	return type(v) == 'int' ? v : (type(v) == 'string' && match(v, /^[0-9]{1,10}$/) ? +v : null);
}

function in_range(v, lo, hi) {
	return type(v) == 'int' && v >= lo && v <= hi;
}

/** { <uplink>: { limit (bytes), day, cutoff } } for the uplinks with an allowance turned on. */
function config(raw) {
	const out = {};

	for (let id in UPLINKS) {
		const s = raw?.[id];
		const mb = int_opt(s?.limit_mb);

		if (type(s) != 'object' || s.enabled != '1' || !in_range(mb, 1, MAX_MB))
			continue;

		const day = int_opt(s.reset_day);

		out[id] = { limit: mb * MB, day: in_range(day, 1, 31) ? day : 1, cutoff: s.cutoff == '1' };
	}

	return out;
}

/* ── periods ─────────────────────────────────────────────────────────── */

/** Day number (since 1970) on which period `key` starts: the reset day, or the month's last day. */
function first_day(key, day) {
	const y = int(key / 12), m = key % 12 + 1;
	const first = P.days_from_civil(y, m, 1);
	const next = m == 12 ? P.days_from_civil(y + 1, 1, 1) : P.days_from_civil(y, m + 1, 1);

	return first + min(day, next - first) - 1;
}

/** Unix time of local midnight at the start of day number `days`. */
function midnight(tz, days) {
	const t = days * 86400 - P.gmtoff(tz, days * 86400 - tz.std);

	// Once more with the offset in force at that moment (a zone that changes its clocks at midnight).
	return days * 86400 - P.gmtoff(tz, t);
}

function bounds(key, day, tz) {
	return { key, start: midnight(tz, first_day(key, day)), end: midnight(tz, first_day(key + 1, day)) };
}

/** The period holding `now`: { key, start, end } (local midnights; `end` is the next reset). */
function period(day, tz, now) {
	const l = P.local(tz, now);
	const key = l.year * 12 + l.mon - 1;
	const today = P.days_from_civil(l.year, l.mon, l.mday);

	return bounds(today < first_day(key, day) ? key - 1 : key, day, tz);
}

/** Whether `now` can end a period: a time server answered since boot, or none did for an hour. */
function clock_ok(synced, mono, now) {
	return now >= CLOCK_FLOOR && (!!synced || mono >= CLOCK_GIVE_UP);
}

/* ── counting ────────────────────────────────────────────────────────── */

/** /proc/net/dev → { <device>: { rx, tx } } (bytes). */
function parse_net_dev(text) {
	const out = {};

	for (let line in split(text ?? '', '\n')) {
		const m = match(line, /^[ \t]*([^ \t]+):[ \t]*(.*)$/);

		if (!m)
			continue;

		const f = split(trim(m[2]), /[ \t]+/);

		if (length(f) >= 16)
			out[m[1]] = { rx: +f[0], tx: +f[8] };
	}

	return out;
}

/**
 * Bytes since the last sample `p` ({ dev, idx, rx, tx }) from the sample `c` of the same uplink.
 * `boot`: the router restarted in between. `names`: the devices that existed at the last sample.
 * - after a restart, or for a device created since, everything on its counter is new;
 * - the same device (same ifindex, whatever its name is now): the difference, or the counter itself
 *   when it went back to zero;
 * - an uplink moved to a device that already existed: its counter is about something else, start there.
 */
function delta(p, c, boot, names, elapsed) {
	if (!p || !c)
		return 0;

	let d = 0;

	if (boot)
		d = c.rx + c.tx;
	else if (p.idx == c.idx)
		d = (c.rx >= p.rx ? c.rx - p.rx : c.rx) + (c.tx >= p.tx ? c.tx - p.tx : c.tx);
	else if (c.dev == p.dev || (names && !(c.dev in names)))
		d = c.rx + c.tx;

	return d > MAX_RATE * max(elapsed, 60) ? 0 : d;
}

function check_state(st) {
	if (type(st) != 'object' || st.v != 1 || type(st.uplinks) != 'object')
		return { v: 1, uplinks: {} };

	for (let id, u in st.uplinks)
		if (!(id in UPLINKS) || type(u) != 'object' || type(u.used) != 'int')
			delete st.uplinks[id];

	return st;
}

/** Alerts already given for a level the usage is now under may be given again, and the cut-off too. */
function rearm(u, limit) {
	u.limit = limit;

	if (u.used * 100 < limit * WARN_PCT)
		delete u.a80;

	if (u.used < limit) {
		delete u.a100;
		delete u.lifted;
	}
}

/**
 * One run. `obs`: { now, mono (uptime), boot (boot id), synced (a time server answered), tz, hold (do
 * not cut now: a change waits for Keep), count_only (no alert and no cut decision), devs: { <id>: { dev, idx, rx, tx, lan } } (uplinks that are
 * up), names (every network device) }. Changes `st`; returns { alerts: [{ id, kind: 'warn'|'full' }],
 * events: [{ id, kind: 'reset'|'cut'|'lifted' }], urgent (save to flash now) }.
 */
function step(st, cfg, obs) {
	const out = { alerts: [], events: [], urgent: false };
	const boot = st.boot != null && st.boot != obs.boot;
	const elapsed = boot ? obs.mono : obs.mono - (st.mono ?? obs.mono);
	const sure = clock_ok(obs.synced, obs.mono, obs.now);

	for (let id in keys(st.uplinks))
		if (!cfg[id]) {
			delete st.uplinks[id];
			out.urgent = true;
		}

	for (let id, c in cfg) {
		const now = period(c.day, obs.tz, obs.now);
		let u = st.uplinks[id];

		if (!u) {
			u = st.uplinks[id] = { day: c.day, limit: c.limit, key: now.key, used: 0 };
			out.urgent = true;

			if (!sure)
				u.guess = true;
		}

		// Counting.
		const dev = obs.devs?.[id];
		const n = delta(u.c, dev, boot || !!u.c?.old, st.names, elapsed);

		if (dev) {
			u.c = { dev: dev.dev, idx: dev.idx, rx: dev.rx, tx: dev.tx };
			u.lan = !!dev.lan;
		}
		else if (boot && u.c)
			u.c.old = true;	// not up yet: its counter will start at zero when it is

		u.used += n;

		if (boot)
			delete u.cut_at;

		// Settings changed: another reset day moves the dates, never the count.
		if (u.day != c.day) {
			u.day = c.day;
			u.key = now.key;
			delete u.prev;
			out.urgent = true;
		}

		if (u.limit != c.limit) {
			rearm(u, c.limit);
			out.urgent = true;
		}

		// The period, only on a clock that can be trusted.
		if (!sure)
			u.unsure = (u.unsure ?? 0) + n;
		else {
			if (u.guess)
				u.key = now.key;
			else if (now.key > u.key) {
				u.prev = { key: u.key, used: u.used - n - (u.unsure ?? 0), a80: !!u.a80, a100: !!u.a100, lifted: !!u.lifted };
				u.key = now.key;
				u.used = n + (u.unsure ?? 0);
				delete u.a80;
				delete u.a100;
				delete u.lifted;
				out.urgent = true;
				push(out.events, { id, kind: 'reset' });
			}
			else if (now.key < u.key) {
				// The clock was ahead and ended a period too early: take that period up again.
				if (u.prev?.key == now.key) {
					u.used += u.prev.used;

					for (let k in ['a80', 'a100', 'lifted'])
						if (u.prev[k])
							u[k] = true;
				}

				u.key = now.key;
				delete u.prev;
				out.urgent = true;
			}

			delete u.guess;
			delete u.unsure;
		}

		if (obs.count_only)
			continue;

		// Alerts, once per period each.
		let told = false;

		if (sure && u.used >= c.limit && !u.a100) {
			u.a80 = u.a100 = told = true;
			push(out.alerts, { id, kind: 'full' });
		}
		else if (sure && u.used * 100 >= c.limit * WARN_PCT && !u.a80) {
			u.a80 = told = true;
			push(out.alerts, { id, kind: 'warn' });
		}

		if (told)
			out.urgent = true;

		// Cut-off. Never on a device the LAN uses too.
		const want = c.cutoff && u.used >= c.limit && !u.lifted && !u.lan;

		if (!want) {
			if (u.cut) {
				out.urgent = true;
				push(out.events, { id, kind: 'lifted' });
			}

			delete u.cut;
			delete u.cut_at;
		}
		else if (!u.cut) {
			u.cut_at ??= obs.mono + (told ? CUT_DELAY : 0);

			if (sure && !obs.hold && obs.mono >= u.cut_at) {
				u.cut = true;
				delete u.cut_at;
				out.urgent = true;
				push(out.events, { id, kind: 'cut' });
			}
		}
	}

	st.boot = obs.boot;
	st.mono = obs.mono;
	st.names = obs.names;

	return out;
}

/** Sets the usage so far (the operator's figure). */
function correct(st, cfg, id, used) {
	const u = st.uplinks[id];

	if (!u || !cfg[id])
		return false;

	u.used = used;
	delete u.unsure;
	delete u.prev;
	rearm(u, cfg[id].limit);

	return true;
}

/** Lets the uplink through until the reset (`on`), or cuts it again. */
function lift(st, id, on) {
	const u = st.uplinks[id];

	if (!u)
		return false;

	if (on)
		u.lifted = true;
	else
		delete u.lifted;

	return true;
}

/* ── flash ───────────────────────────────────────────────────────────── */

/** What goes to flash (the device names are only useful in RAM). */
function snapshot(st) {
	return { v: 1, boot: st.boot, mono: st.mono, uplinks: st.uplinks };
}

/** `st.saved`: { mono, used: { <id>: bytes } } of the last copy on flash since boot. */
function save_due(st, urgent) {
	if (urgent)
		return true;

	const age = st.mono - (st.saved?.mono ?? 0);
	let changed = false, big = false;

	for (let id, u in st.uplinks) {
		const d = u.used - (st.saved?.used?.[id] ?? 0);

		changed ||= d != 0;
		big ||= d * 100 >= u.limit;
	}

	return changed && (age >= SAVE_EVERY || (big && age >= SAVE_MIN));
}

function saved(st) {
	const used = {};

	for (let id, u in st.uplinks)
		used[id] = u.used;

	st.saved = { mono: st.mono, used };
}

/* ── cut-off (nftables) ──────────────────────────────────────────────── */

/** Devices to cut now. */
function cut_devices(st) {
	const out = [];

	for (let id, u in st.uplinks)
		if (u.cut && match(u.c?.dev ?? '', /^[A-Za-z0-9_.@-]{1,15}$/) && !(u.c.dev in out))
			push(out, u.c.dev);

	return sort(out);
}

/**
 * The table that cuts `devs` (RAM only, nothing in UCI). No input hook: Orbo and SSH answer as before,
 * from the LAN and from outside.
 * - forward: nothing goes out or comes in, except to the private network right behind the uplink (a
 *   modem's own page, the devices of the network joined in bridge mode); refused at once, so devices
 *   try again and mwan3's other uplink takes them;
 * - output: the router's own requests are dropped, its answers are not. Pings are dropped even to
 *   private addresses: that is how mwan3track sees the uplink offline and moves the traffic to the
 *   other one. DHCP and NTP pass (the lease, and the clock that ends the period); DNS only until the
 *   clock is set (`need_clock`).
 */
function ruleset(devs, need_clock) {
	const dns = 'oifname @cut meta l4proto { tcp, udp } th dport 53';

	return `table inet ${TABLE}
delete table inet ${TABLE}
table inet ${TABLE} {
	set cut {
		type ifname
		elements = { ${join(', ', map(devs, (d) => `"${d}"`))} }
	}
	set near4 {
		type ipv4_addr
		flags interval
		elements = { 10.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/4, 255.255.255.255 }
	}
	set near6 {
		type ipv6_addr
		flags interval
		elements = { fc00::/7, fe80::/10, ff00::/8 }
	}
	chain forward {
		type filter hook forward priority filter - 5; policy accept;
		oifname @cut ip daddr @near4 accept
		oifname @cut ip6 daddr @near6 accept
		oifname @cut meta l4proto tcp reject with tcp reset
		oifname @cut reject with icmpx type admin-prohibited
		iifname @cut ip saddr != @near4 drop
		iifname @cut ip6 saddr != @near6 drop
	}
	chain output {
		type filter hook output priority filter - 5; policy accept;
		oifname @cut icmp type echo-request drop
		oifname @cut icmpv6 type echo-request drop
		oifname @cut ct direction reply accept
		${dns} ${need_clock ? 'accept' : 'drop'}
		oifname @cut ip daddr @near4 accept
		oifname @cut ip6 daddr @near6 accept
		oifname @cut udp dport { 67, 123, 547 } accept
		oifname @cut icmpv6 type { nd-neighbor-solicit, nd-neighbor-advert, nd-router-solicit } accept
		oifname @cut drop
	}
}
`;
}

/* ── the plugin's side ───────────────────────────────────────────────── */

/** `set` arguments → [values for the UCI section, usage in bytes or null], or [null, fields]. */
function check_set(a) {
	const f = {};

	if (!(a.uplink in UPLINKS))
		f.uplink = a.uplink == null || a.uplink == '' ? 'required' : 'bad-value';

	if (type(a.enabled) != 'bool')
		f.enabled = 'required';

	if (length(f) || !a.enabled)
		return length(f) ? [null, f] : [{ enabled: '0' }, null];

	if (!in_range(a.limit_mb, 1, MAX_MB))
		f.limit_mb = 'out-of-range';

	if (!in_range(a.reset_day, 1, 31))
		f.reset_day = 'out-of-range';

	if (a.correct === true && !in_range(a.used_mb, 0, MAX_MB))
		f.used_mb = 'out-of-range';

	if (length(f))
		return [null, f];

	return [
		{ enabled: '1', limit_mb: `${a.limit_mb}`, reset_day: `${a.reset_day}`, cutoff: a.cutoff === true ? '1' : '0' },
		a.correct === true ? a.used_mb * MB : null,
	];
}

/** `status`: every uplink of the router (`ids`), with its allowance and usage when it has one. */
function view(st, cfg, ids, tz, now, synced, mono) {
	const uplinks = [];

	for (let id in ids) {
		const c = cfg[id], u = st.uplinks[id];

		if (!c) {
			push(uplinks, { interface: id, enabled: false });
			continue;
		}

		const p = u ? bounds(u.key, c.day, tz) : period(c.day, tz, now);

		push(uplinks, {
			interface: id, enabled: true, limit: c.limit, reset_day: c.day, cutoff: c.cutoff,
			used: u?.used ?? 0, start: p.start, end: p.end,
			state: u?.cut ? 'cut' : (u?.cut_at != null ? 'cutting' : (u?.lifted && c.cutoff ? 'lifted' : 'open')),
		});
	}

	return { now, clock: clock_ok(synced, mono, now), uplinks };
}

export {
	UPLINKS, CONFIG, DIR, DB, CLOCK, SCRIPT, TABLE, MB, MAX_MB, SAVE_EVERY, SAVE_MIN, CUT_DELAY, CLOCK_GIVE_UP,
	config, period, bounds, clock_ok, parse_net_dev, delta, check_state, step, correct, lift,
	snapshot, save_due, saved, cut_devices, ruleset, check_set, view
};
