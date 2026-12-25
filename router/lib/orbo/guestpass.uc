// Copyright 2026 The Orbo authors
// SPDX-License-Identifier: Apache-2.0
//
// Pure logic of `orbo.guestpass` (#359, router/ucode/orbo-guestpass.uc, router/libexec/orbo-guestpass):
// guest Wi-Fi access that ends by itself.
//
// The pass is the UCI section orbo.guest_pass, in the same change set as the guest Wi-Fi's password, so a
// rollback takes both back and the end removes it together with the password:
//   id       random; empty: no pass
//   iface    the guest access points it opened (section names, space separated)
//   seconds  how long it lasts
//   until    when it ends (Unix time), only when the clock was right when it was made
//   end      `password`: a new password at the end; `off`: that, and the guest Wi-Fi goes off
//   off      1 after a pass ended with `off`, until somebody turns the guest Wi-Fi on (stays_off)
//
// Time. After a boot the clock is wrong until ntpd reaches a server, maybe never. It is only read once ntpd
// said it is right (hotplug.d/ntp/90-orbo-clock). Meanwhile, and without NTP, what counts is the time the
// router has been running since the pass started: it cannot run faster than real time, so the pass never
// ends early, and it always advances, so it ends. It is saved to flash (STATE) at every boot's first run,
// then each time this boot's running time doubled, at most 30 minutes apart: a router that keeps
// restarting still counts at least half of the time it is on.
//
// No I/O. Installed as /usr/share/ucode/orbo/guestpass.uc.

'use strict';

import * as U from 'orbo.uciops';
import { aps_of } from 'orbo.mesh';

const SECTION = 'guest_pass';
/** Time served, on flash: { id, served, boot, mono, until }. No password. */
const STATE = '/etc/orbo/guestpass.json';
/** The id of a pass to end now, on flash so that a power cut does not lose it. */
const END = '/etc/orbo/guestpass.end';
/** Why the end waits, in RAM: { id, wait?, since?, failed? }. */
const RUN = '/var/run/orbo/guestpass.json';
/** Files that exist once ntpd set the clock since the last boot: Orbo's hook, and dnsmasq's. */
const CLOCK = ['/var/run/orbo/clock', '/var/state/dnsmasqsec'];

const LABEL_END = 'Guest access ended';

const ENDS = ['password', 'off'];
const ENC = ['sae-mixed', 'sae', 'psk2', 'none'];

const MAX_HOURS = 168;
const MAX_SECONDS = 8 * 86400;

/** Seconds the end waits for Wi-Fi changes somebody staged and did not apply. */
const STAGED_WAIT = 900;
/** Seconds before the end is tried again after a change that did not hold. */
const RETRY = [300, 1800, 3600];

/* ── password ────────────────────────────────────────────────────────── */

/** Without i, l, o, 0 and 1. */
const ALPHABET = 'abcdefghjkmnpqrstuvwxyz23456789';
const GROUPS = 3, GROUP = 4;

/** `k7mq-x3vd-9hts` (59 bits) out of random bytes (64 are plenty), or null when there are too few. */
function password(bytes) {
	const n = length(ALPHABET), top = 256 - 256 % n;
	let out = '', got = 0;

	for (let i = 0; i < length(bytes ?? '') && got < GROUPS * GROUP; i++) {
		const c = ord(bytes, i);

		// Bytes above the last whole multiple would favour the first letters.
		if (c >= top)
			continue;

		if (got && got % GROUP == 0)
			out += '-';

		out += substr(ALPHABET, c % n, 1);
		got++;
	}

	return got == GROUPS * GROUP ? out : null;
}

/* ── the guest Wi-Fi ─────────────────────────────────────────────────── */

const band_of = (cfg, ap) => U.opt(cfg.wireless?.[U.opt(ap, 'device')], 'band');
const radio_on = (cfg, ap) => U.opt(cfg.wireless?.[U.opt(ap, 'device')], 'disabled') != '1';

/** The guest Wi-Fi a pass opens: the first name that is on, else the first one, on all its bands. */
function guest_aps(cfg) {
	const all = aps_of(cfg, 'guest');
	const first = filter(all, (s) => U.opt(s, 'disabled') != '1' && radio_on(cfg, s))[0] ?? all[0];

	return filter(all, (s) => U.opt(s, 'ssid') == U.opt(first, 'ssid'));
}

/** The access points of a pass (they stay on while it runs, whatever a schedule says): those it opened, and those that share their name since (a band added). */
function pass_aps(cfg, p) {
	const all = aps_of(cfg, 'guest'), mine = U.list(p, 'iface');
	const names = map(filter(all, (s) => s['.name'] in mine), (s) => U.opt(s, 'ssid'));
	const out = filter(all, (s) => s['.name'] in mine || U.opt(s, 'ssid') in names);

	// All of them made again under other names: every guest Wi-Fi, rather than none.
	return length(out) ? out : all;
}

/** Sets the password; an open network gets WPA2/WPA3 with it (WPA3 on 6 GHz). */
function secure(b, ap, key) {
	const open = (U.opt(ap, 'encryption') ?? 'none') == 'none';

	b.set('wireless', ap['.name'], { key, ...(open ? { encryption: band_of(b.cfg, ap) == '6g' ? 'sae' : 'sae-mixed' } : {}) });
}

/* ── the pass ────────────────────────────────────────────────────────── */

/** The pass in the config: { id, seconds, until?, end, iface }, or null. Unreadable seconds: 0, it ends. */
function pass_of(cfg) {
	const s = cfg?.orbo?.[SECTION], id = U.opt(s, 'id');

	if (!id)
		return null;

	const num = (v) => type(v) == 'string' && match(v, /^[0-9]{1,10}$/) ? +v : 0;
	const seconds = num(s.seconds);

	return {
		id, iface: s.iface, end: U.opt(s, 'end') == 'off' ? 'off' : 'password',
		seconds: seconds <= MAX_SECONDS ? seconds : 0,
		...(num(s.until) ? { until: num(s.until) } : {}),
	};
}

/**
 * Whether the guest Wi-Fi is off because a pass ended with `off`: only a person turns it on again, nothing
 * automatic (Wi-Fi schedules #360) may.
 */
function stays_off(cfg) {
	return !pass_of(cfg) && U.opt(cfg?.orbo?.[SECTION], 'off') == '1' &&
		!length(filter(aps_of(cfg, 'guest'), (s) => U.opt(s, 'disabled') != '1'));
}

/** The mark of `stays_off` is out of date: somebody turned the guest Wi-Fi on. */
function mark_done(cfg) {
	return !pass_of(cfg) && U.opt(cfg?.orbo?.[SECTION], 'off') == '1' && !stays_off(cfg);
}

/**
 * Midnight after the coming Sunday (or today's, on a Sunday), in local time. `gmtoff(t)`: seconds east of
 * UTC at t.
 */
function weekend_end(now, gmtoff) {
	const l = now + gmtoff(now), day = int(l / 86400);
	const wday = (day + 4) % 7;	// 0: Sunday
	const target = (day + (7 - wday) % 7 + 1) * 86400;

	return target - gmtoff(target - gmtoff(now));
}

/** Field errors of `start`, or null. `follows`: this router copies another one's Wi-Fi (#354). */
function start_errors(cfg, args, synced, follows) {
	const e = {}, aps = guest_aps(cfg);

	if (follows)
		e.role = 'not-allowed';
	else if (!length(aps))
		e.guest = 'not-found';
	else if (length(filter(aps, (s) => !((U.opt(s, 'encryption') ?? 'none') in ENC))))
		e.guest = 'unsupported';

	if (args.weekend) {
		if (!synced)
			e.duration = 'clock';
	}
	else if (!args.hours)
		e.duration = 'required';
	else if (type(args.hours) != 'int' || args.hours < 1 || args.hours > MAX_HOURS)
		e.duration = 'out-of-range';

	if (!(args.end in ENDS))
		e.end = 'bad-value';

	return length(e) ? e : null;
}

/** Ops that open the guest Wi-Fi with the password `key`. `p`: { id, seconds, until?, end }. */
function start_ops(b, p, key) {
	const aps = guest_aps(b.cfg);

	for (let s in aps) {
		secure(b, s, key);
		b.set('wireless', s['.name'], { disabled: '' });
	}

	// None of its radios is on: they are turned on. One is: the others stay as they are.
	if (!length(filter(aps, (s) => radio_on(b.cfg, s))))
		for (let s in aps)
			b.set('wireless', U.opt(s, 'device'), { disabled: '' });

	b.ensure('orbo', SECTION, SECTION, {
		id: p.id, iface: join(' ', map(aps, (s) => s['.name'])),
		seconds: `${p.seconds}`, until: p.until ? `${p.until}` : '', end: p.end, off: '',
	});
}

/**
 * Ops that end the pass: always a new password (whoever had the old one stays out when the guest Wi-Fi is
 * turned on again), and off if chosen. The section stays, emptied: a change somebody staged on it applies.
 */
function end_ops(b, key) {
	const p = pass_of(b.cfg);

	for (let s in pass_aps(b.cfg, p)) {
		secure(b, s, key);

		if (p.end == 'off')
			b.set('wireless', s['.name'], { disabled: '1' });
	}

	b.set('orbo', SECTION, { id: '', iface: '', seconds: '', until: '', end: '', off: p.end == 'off' ? '1' : '' });
}

/* ── time ────────────────────────────────────────────────────────────── */

/**
 * The time served by pass `p` now: [state, whether to save it]. `st`: the saved state; `env`:
 * { boot: this boot's id, mono: seconds since boot, now: the clock, synced: whether it is right }.
 */
function advance(st, p, env) {
	if (st?.id != p.id || type(st.served) != 'int' || type(st.mono) != 'int')
		st = null;

	const here = st?.boot == env.boot;
	const next = {
		id: p.id, boot: env.boot, mono: env.mono,
		served: st == null ? 0 : st.served + (here ? max(0, env.mono - st.mono) : env.mono),
		until: p.until ?? st?.until,
	};

	// Made while the clock was wrong: its end is known from now on.
	if (next.until == null && env.synced)
		next.until = env.now + p.seconds - next.served;

	return [next, !here || next.until != st.until || env.mono - st.mono >= max(60, min(1800, st.mono))];
}

/** Seconds left. `st` from advance(). */
function left(p, st, env) {
	const run = p.seconds - st.served;

	return max(0, env.synced && st.until != null ? min(run, st.until - env.now) : run);
}

/* ── the end ─────────────────────────────────────────────────────────── */

/** Sessions with staged Wi-Fi changes, from the state of orbo.apply (labels per "config.section"). */
function staging(apply) {
	return filter(keys(apply?.labels ?? {}), (sid) =>
		length(filter(keys(apply.labels[sid] ?? {}), (k) => k == 'wireless' || index(k, 'wireless.') == 0)) > 0);
}

/** Whether the end may be tried at `mono`; `now`: asked by somebody, or already waited for. */
function may_try(run, mono) {
	return run?.failed == null || mono >= run.failed.until;
}

function note_failure(run, mono) {
	const n = (run.failed?.n ?? 0) + 1;

	run.failed = { n, until: mono + RETRY[min(n, length(RETRY)) - 1] };
}

/**
 * The pass as `status` shows it: { state: active | ending, ssid, section, end, left, wait? }; wait: `busy` (a
 * change waits for Keep), `staged` (Wi-Fi changes not applied yet), `failed` (undone, tried again later).
 */
function view(cfg, st, env, run, asked) {
	const p = pass_of(cfg);

	if (!p)
		return null;

	const ap = pass_aps(cfg, p)[0], s = left(p, advance(st, p, env)[0], env);
	const ending = asked == p.id || s == 0;

	return {
		state: ending ? 'ending' : 'active', ssid: U.opt(ap, 'ssid') ?? '', section: ap?.['.name'] ?? '', end: p.end,
		left: ending ? 0 : s,
		...(ending && run?.id == p.id && run.wait ? { wait: run.wait } : {}),
	};
}

export {
	SECTION, STATE, END, RUN, CLOCK, LABEL_END, STAGED_WAIT,
	password, guest_aps, pass_aps, pass_of, stays_off, mark_done, weekend_end, start_errors, start_ops, end_ops,
	advance, left, staging, may_try, note_failure, view
};
